ARG NGINX_VERSION=1.31.7
FROM nginxinc/nginx-unprivileged:${NGINX_VERSION}-alpine

USER root

RUN apk add --no-cache openssl inotify-tools vim

WORKDIR /etc/nginx

# Templates and default config live outside /etc/nginx: GeoNode mounts a named
# volume on /etc/nginx, and Docker fills a named volume only when it is empty.
# The entrypoint copies them into /etc/nginx at every start.
ENV NGINX_SHARE_DIR=/usr/local/share/nginx

COPY nginx.conf.envsubst nginx.https.available.conf.envsubst geonode.conf.envsubst ${NGINX_SHARE_DIR}/templates/
COPY docker-autoreload.sh docker-entrypoint.sh /

RUN mkdir -p \
        /geonode-certificates/disabled \
        /geonode-certificates/staging \
        /geonode-certificates/production \
        /geonode-certificates/autoissued && \
    mv nginx.conf nginx.conf.orig && \
    mkdir -p https sites-enabled && \
    touch nginx.conf && \
    cp -a /etc/nginx ${NGINX_SHARE_DIR}/defaults && \
    # owner is the nginx user (101), group is root (0), so that the image
    # works as the default user and with any UID in group 0 (e.g. OpenShift)
    chown -R 101:0 \
        /geonode-certificates \
        nginx.conf \
        ./https/ \
        ./sites-enabled/ && \
    chmod -R g=u \
        /geonode-certificates \
        nginx.conf \
        ./https/ \
        ./sites-enabled/ && \
    chmod +x /docker-autoreload.sh /docker-entrypoint.sh

USER 101:0

ENTRYPOINT ["/docker-entrypoint.sh"]

CMD ["nginx", "-g", "daemon off;"]
