FROM python:3.12-slim
RUN apt-get update && apt-get install -y --no-install-recommends iptables \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY services/chat-api/requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY firewall/ /firewall/
COPY services/chat-api/app.py .
EXPOSE 8000
# Сначала свой файрвол (iptables), потом сервер.
CMD ["sh", "-c", "/firewall/apply.sh chat-api && exec uvicorn app:app --host 0.0.0.0 --port 8000"]
