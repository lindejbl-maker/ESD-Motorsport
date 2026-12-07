# Production image for the static ESD Motorsport site, run on Google Cloud Run (listens on 8080, non-root).
# Same base and header set as the scanned test image in test-env/, minus the test-only identity header, plus HSTS.
# Pinned by digest for reproducible builds; bump it on purpose to pick up patches.
FROM nginxinc/nginx-unprivileged:1.28-alpine@sha256:7377697a821c131a924a7105fafbe7414db4e9fcc77a6f08f776f33f141ec3f8
COPY deploy/nginx.conf /etc/nginx/conf.d/default.conf
COPY index.html script.js styles.css /usr/share/nginx/html/
COPY assets/ /usr/share/nginx/html/assets/
COPY .well-known/security.txt /usr/share/nginx/html/.well-known/security.txt
