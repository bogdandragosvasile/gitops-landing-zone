ARG NGINX_TAG=1.30-alpine
FROM docker.io/library/nginx:${NGINX_TAG}
COPY index.html federation.html manual.html /usr/share/nginx/html/
EXPOSE 80
