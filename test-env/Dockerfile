# Local TEST copy of the static site, for the Kit's web-hygiene and DAST checks. Never a production image.
FROM nginxinc/nginx-unprivileged:1.28-alpine@sha256:7377697a821c131a924a7105fafbe7414db4e9fcc77a6f08f776f33f141ec3f8
COPY test-env/nginx.conf /etc/nginx/conf.d/default.conf
COPY index.html script.js styles.css /usr/share/nginx/html/
COPY assets/ /usr/share/nginx/html/assets/
COPY .well-known/security.txt /usr/share/nginx/html/.well-known/security.txt
