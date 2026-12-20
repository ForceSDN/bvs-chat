FROM nginx:1.28-alpine
RUN apk add --no-cache iptables ip6tables
COPY firewall/ /firewall/
COPY services/web/nginx.conf /etc/nginx/conf.d/default.conf
COPY services/web/index.html services/web/app.js services/web/style.css /usr/share/nginx/html/
EXPOSE 80
# Сначала применяем файрвол iptables, потом запускаем nginx.
CMD ["sh", "-c", "/firewall/apply.sh web && exec nginx -g 'daemon off;'"]
