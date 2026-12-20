FROM python:3.12-slim
RUN apt-get update && apt-get install -y --no-install-recommends iptables ca-certificates \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY services/worker/requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY firewall/ /firewall/
COPY services/worker/worker.py .
CMD ["sh", "-c", "/firewall/apply.sh worker && exec python -u worker.py"]
