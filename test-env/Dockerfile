# Local TEST copy of the static site, for the Kit's web-hygiene and DAST checks. Never a production image.
FROM nginxinc/nginx-unprivileged:1.28-alpine
COPY test-env/nginx.conf /etc/nginx/conf.d/default.conf
COPY index.html script.js styles.css /usr/share/nginx/html/
COPY assets/ /usr/share/nginx/html/assets/
