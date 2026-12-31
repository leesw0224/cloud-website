FROM nginx:stable-alpine
COPY nginx/container.conf /etc/nginx/conf.d/default.conf
COPY site/ /usr/share/nginx/html/
EXPOSE 80 443
