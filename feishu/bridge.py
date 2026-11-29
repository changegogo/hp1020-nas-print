# -*- coding: utf-8 -*-
"""
飞书机器人 -> HP 1020 Plus 远程打印桥接
运行于 NAS 容器中（与 CUPS 同为 host 网络）。

链路：飞书消息(文件/图片) -> WebSocket 长连接 -> 本程序下载
      -> Office 文件自动转 PDF -> lp 提交 CUPS -> 出纸

要点：
- 长连接无需公网 IP / 内网穿透
- 事件 3 秒内必须返回，下载+转换+打印放线程池异步执行
- 飞书超时会重推，用 message_id 去重避免重复打印
- 文件/图片下载、消息发送用 REST API；长连接用官方 SDK
- 通过 CUPS_SERVER 环境变量连接 CUPS（host 网络下为 localhost:631）
- Office 文件（doc/docx/xls/xlsx/ppt/pptx）用 LibreOffice headless 自动转 PDF
"""
import os
import json
import time
import uuid
import threading
from concurrent.futures import ThreadPoolExecutor

import requests
import lark_oapi as lark
from lark_oapi.api.im.v1 import P2ImMessageReceiveV1

BASE = "https://open.feishu.cn/open-apis"

# ---------------- 配置 ----------------
CONFIG_PATH = os.path.join(os.path.dirname(__file__), "config.json")
with open(CONFIG_PATH, "r", encoding="utf-8") as f:
    CFG = json.load(f)

APP_ID = CFG["app_id"]
APP_SECRET = CFG["app_secret"]
PRINTER = CFG.get("printer_name", "HP1020")
ALLOWED_EXT = [e.lower() for e in CFG.get("allowed_ext", [".pdf", ".png", ".jpg", ".jpeg", ".txt"])]
# Office 文件由 LibreOffice 自动转 PDF 后打印，无需用户手动另存为 PDF。
# 这里硬编码，即使你 NAS 上旧 config.json 的 allowed_ext 没更新也能生效。
OFFICE_EXT = {".doc", ".docx", ".xls", ".xlsx", ".ppt", ".pptx"}
AUTO_PRINT = CFG.get("auto_print", True)
REPLY_ON_PRINT = CFG.get("reply_on_print", True)
# CUPS 地址：host 网络下桥接容器用 localhost 即可连到 CUPS 容器
CUPS_SERVER = os.environ.get("CUPS_SERVER", "localhost:631")

DOWNLOAD_DIR = "/tmp/feishu-print"
os.makedirs(DOWNLOAD_DIR, exist_ok=True)

# ---------------- 全局状态 ----------------
_token = {"value": None, "expire_at": 0}
_token_lock = threading.Lock()
_seen = {}                      # message_id -> timestamp
_seen_lock = threading.Lock()
executor = ThreadPoolExecutor(max_workers=2)


def log(msg):
    print(f"[{time.strftime('%H:%M:%S')}] {msg}", flush=True)


# ---------------- 飞书 REST API ----------------
def get_token():
    """获取并缓存 tenant_access_token"""
    with _token_lock:
        if _token["value"] and time.time() < _token["expire_at"] - 60:
            return _token["value"]
        r = requests.post(
            f"{BASE}/auth/v3/tenant_access_token/internal",
            json={"app_id": APP_ID, "app_secret": APP_SECRET},
            timeout=10,
        )
        data = r.json()
        if data.get("code") != 0:
            raise RuntimeError(f"获取 token 失败: {data}")
        _token["value"] = data["tenant_access_token"]
        _token["expire_at"] = time.time() + int(data.get("expire", 7200))
        return _token["value"]


def _save_stream(url, params, save_path):
    token = get_token()
    with requests.get(
        url,
        params=params,
        headers={"Authorization": f"Bearer {token}"},
        stream=True,
        timeout=60,
    ) as r:
        if r.status_code != 200:
            raise RuntimeError(f"下载失败 HTTP {r.status_code}: {r.text[:200]}")
        with open(save_path, "wb") as f:
            for chunk in r.iter_content(chunk_size=8192):
                if chunk:
                    f.write(chunk)
    return save_path


def download_file(message_id, file_key, save_path):
    """下载消息中的文件资源（二进制流）"""
    url = f"{BASE}/im/v1/messages/{message_id}/resources/{file_key}"
    return _save_stream(url, {"type": "file"}, save_path)


def download_image(message_id, image_key, save_path):
    """下载用户发来的图片资源。
    注意：/im/v1/images/{key} 只能下载机器人自己上传的图片，用户发来的图片
    必须走消息资源接口 messages/{message_id}/resources/{image_key}?type=image，
    否则报 234001 Invalid request param。"""
    url = f"{BASE}/im/v1/messages/{message_id}/resources/{image_key}"
    return _save_stream(url, {"type": "image"}, save_path)


def send_text(chat_id, text):
    """以机器人身份发送文本消息"""
    try:
        token = get_token()
        r = requests.post(
            f"{BASE}/im/v1/messages",
            params={"receive_id_type": "chat_id"},
            headers={"Authorization": f"Bearer {token}"},
            json={
                "receive_id": chat_id,
                "msg_type": "text",
                "content": json.dumps({"text": text}, ensure_ascii=False),
                "uuid": str(uuid.uuid4()),
            },
            timeout=10,
        )
        if r.status_code != 200 or r.json().get("code") != 0:
            log(f"发送消息失败: {r.text[:200]}")
    except Exception as e:
        log(f"发送消息异常: {e}")


# ---------------- 打印 ----------------
def convert_to_pdf(path):
    """用 LibreOffice headless 把 Office 文件转成 PDF，返回生成的 PDF 路径。
    每次转换用独立 user profile，避免并发时互相冲突。"""
    import subprocess
    outdir = os.path.dirname(path)
    profile = f"file:///tmp/lo_{uuid.uuid4().hex}"
    cmd = [
        "libreoffice", f"-env:UserInstallation={profile}",
        "--headless", "--norestore", "--convert-to", "pdf",
        "--outdir", outdir, path,
    ]
    result = subprocess.run(cmd, capture_output=True, text=True, timeout=180)
    pdf = os.path.splitext(path)[0] + ".pdf"
    if not os.path.exists(pdf):
        detail = (result.stdout or result.stderr or "").strip()[:200]
        raise RuntimeError(f"Office 转 PDF 失败: {detail}")
    return pdf


def submit_print(path):
    """调用 lp 提交打印任务到 CUPS"""
    import subprocess
    result = subprocess.run(
        ["lp", "-h", CUPS_SERVER, "-d", PRINTER, path],
        capture_output=True, text=True, timeout=30,
    )
    if result.returncode != 0:
        raise RuntimeError(f"lp 提交失败: {result.stderr.strip()}")
    return result.stdout.strip()


def is_duplicate(message_id):
    """message_id 去重，并清理 10 分钟前的记录"""
    now = time.time()
    with _seen_lock:
        for k in [k for k, v in _seen.items() if now - v > 600]:
            _seen.pop(k, None)
        if message_id in _seen:
            return True
        _seen[message_id] = now
        return False


def process_file(message_id, chat_id, file_key, file_name, is_image=False):
    """异步处理：下载 -> (Office 转 PDF) -> 校验 -> 打印 -> 回执"""
    if is_duplicate(message_id):
        log(f"跳过重复消息 {message_id}")
        return

    ext = os.path.splitext(file_name)[1].lower()
    if not is_image and ext not in ALLOWED_EXT and ext not in OFFICE_EXT:
        tip = (f"文件 {file_name} 类型不支持。"
               "支持 PDF / 图片 / TXT / Word / Excel / PPT。")
        log(tip)
        if REPLY_ON_PRINT:
            send_text(chat_id, tip)
        return

    if not AUTO_PRINT:
        log("auto_print=false，仅接收不打印")
        return

    safe_name = f"{message_id}_{os.path.basename(file_name)}"
    save_path = os.path.join(DOWNLOAD_DIR, safe_name)
    try:
        log(f"下载 {'图片' if is_image else '文件'} {file_name} -> {save_path}")
        if is_image:
            download_image(message_id, file_key, save_path)
        else:
            download_file(message_id, file_key, save_path)
        size = os.path.getsize(save_path)
        log(f"下载完成，大小 {size} 字节")

        print_path = save_path
        if not is_image and ext in OFFICE_EXT:
            log(f"Office 文件，正在自动转换为 PDF（首次转换可能十几秒）...")
            print_path = convert_to_pdf(save_path)
            log(f"转换完成：{print_path}")

        log("提交打印...")
        job = submit_print(print_path)
        converted = "（已自动转 PDF）" if print_path != save_path else ""
        ok = f"已提交打印：{file_name}{converted}\n任务：{job}\n打印机：{PRINTER}"
        log(ok)
        if REPLY_ON_PRINT:
            send_text(chat_id, ok)
    except Exception as e:
        err = f"打印失败：{e}"
        log(err)
        if REPLY_ON_PRINT:
            send_text(chat_id, err)


# ---------------- 事件回调 ----------------
def do_p2_im_message_receive_v1(data: P2ImMessageReceiveV1) -> None:
    """收到消息事件：必须 3 秒内返回，重活丢线程池"""
    try:
        message = data.event.message
        msg_type = message.message_type
        message_id = message.message_id
        chat_id = message.chat_id
        content = json.loads(message.content or "{}")

        if msg_type == "file":
            file_key = content.get("file_key")
            file_name = content.get("file_name", "unnamed")
            if not file_key:
                return
            log(f"收到文件消息 {message_id}: {file_name}")
            executor.submit(process_file, message_id, chat_id, file_key, file_name, False)
        elif msg_type == "image":
            image_key = content.get("image_key")
            if not image_key:
                return
            file_name = image_key + ".jpg"
            log(f"收到图片消息 {message_id}: {image_key}")
            executor.submit(process_file, message_id, chat_id, image_key, file_name, True)
        else:
            return  # 文本等其他消息忽略
    except Exception as e:
        log(f"事件处理异常: {e}")
    # 立即返回，避免飞书 3 秒超时重推


def main():
    log(f"启动飞书打印桥接，打印机={PRINTER}，CUPS={CUPS_SERVER}，允许类型={ALLOWED_EXT}+Office")
    event_handler = (
        lark.EventDispatcherHandler.builder("", "")
        .register_p2_im_message_receive_v1(do_p2_im_message_receive_v1)
        .build()
    )
    client = lark.ws.Client(
        APP_ID,
        APP_SECRET,
        event_handler=event_handler,
        log_level=lark.LogLevel.INFO,
    )
    log("长连接启动，等待飞书消息...")
    client.start()


if __name__ == "__main__":
    main()
