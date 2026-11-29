FROM python:3.11-slim

WORKDIR /app

# 换国内 Debian 源加速 apt（python:3.11-slim 基于 Debian trixie）
RUN sed -i 's|deb.debian.org|mirrors.tuna.tsinghua.edu.cn|g' /etc/apt/sources.list.d/debian.sources 2>/dev/null || \
    sed -i 's|deb.debian.org|mirrors.tuna.tsinghua.edu.cn|g' /etc/apt/sources.list 2>/dev/null || true

# cups-client 提供 lp/lpstat 命令
# libreoffice-writer/calc/impress 把 doc/docx/xls/xlsx/ppt/pptx 自动转成 PDF
# fonts-noto-cjk 保证中文试卷转 PDF 不乱码（关键！）
# 首次构建需下载 LibreOffice，体积较大（约 200~400MB），用清华源已是最快
RUN DEBIAN_FRONTEND=noninteractive apt-get update && apt-get install -y --no-install-recommends \
    cups-client \
    libreoffice-writer \
    libreoffice-calc \
    libreoffice-impress \
    fonts-noto-cjk \
    && rm -rf /var/lib/apt/lists/*

COPY requirements.txt .
# pip 换清华源加速
RUN pip install --no-cache-dir -i https://pypi.tuna.tsinghua.edu.cn/simple -r requirements.txt

COPY bridge.py .

# config.json 通过 docker-compose 运行时挂载，改配置无需重建镜像
CMD ["python", "bridge.py"]
