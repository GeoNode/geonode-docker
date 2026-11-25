#!/bin/sh

# Exit script in case of error
set -e

# Files created in the volumes are writable by group 0, so that the
# container can run later with another UID (rootless, group 0)
umask 0002

echo "\n\n\n"
echo "-----------------------------------------------------"
echo "STARTING NGINX ENTRYPOINT ---------------------------"
echo "-----------------------------------------------------"
date

# We make the config dir
mkdir -p "/geonode-certificates/$LETSENCRYPT_MODE"

if [ -z "${HTTPS_HOST}" ]; then
        HTTP_SCHEME="http"
        if [ $HTTP_PORT = "80" ]; then
                PUBLIC_HOST=${HTTP_HOST}
        else
                PUBLIC_HOST="$HTTP_HOST:$HTTP_PORT"
        fi

else
        HTTP_SCHEME="https"
        if [ $HTTPS_PORT = "443" ]; then
                PUBLIC_HOST=${HTTPS_HOST}
        else
                PUBLIC_HOST="$HTTPS_HOST:$HTTPS_PORT"
        fi

        echo "Creating autoissued certificates for HTTP host"
        if [ ! -f "/geonode-certificates/autoissued/privkey.pem" ] || [[ $(find /geonode-certificates/autoissued/privkey.pem -mtime +365 -print) ]]; then
                echo "Autoissued certificate does not exist or is too old, we generate one"
                # mkdir -p "/geonode-certificates/autoissued/"
                openssl req -x509 -nodes -days 1825 -newkey rsa:2048 -keyout "/geonode-certificates/autoissued/privkey.pem" -out "/geonode-certificates/autoissued/fullchain.pem" -subj "/CN=${HTTP_HOST:-HTTPS_HOST}" 
        else
                echo "Autoissued certificate already exists"
        fi

        echo "Creating symbolic link for HTTPS certificate"
        # for some reason, the ln -f flag doesn't work below...
        # TODO : not DRY (reuse same scripts as docker-autoreload.sh)
        rm -f /tmp/certificate_symlink
        if [ -f "/geonode-certificates/$LETSENCRYPT_MODE/live/$HTTPS_HOST/fullchain.pem" ] && [ -f "/geonode-certificates/$LETSENCRYPT_MODE/live/$HTTPS_HOST/privkey.pem" ]; then
                echo "Certbot certificate exists, we symlink to the live cert"
                ln -sf "/geonode-certificates/$LETSENCRYPT_MODE/live/$HTTPS_HOST" /tmp/certificate_symlink
        else
                echo "Certbot certificate does not exist, we symlink to autoissued"
                ln -sf "/geonode-certificates/autoissued" /tmp/certificate_symlink
        fi
fi

export HTTP_VERSION=${HTTP_VERSION:-2}
export HTTP2_TOGGLE=$([ "$HTTP_VERSION" = "2" ] && echo "on" || echo "off")
export HTTP_SCHEME=${HTTP_SCHEME:-http}
export GEONODE_LB_HOST_IP=${GEONODE_LB_HOST_IP:-django}
export GEONODE_LB_PORT=${GEONODE_LB_PORT:-8000}
export GEOSERVER_LB_HOST_IP=${GEOSERVER_LB_HOST_IP:-geoserver}
export GEOSERVER_LB_PORT=${GEOSERVER_LB_PORT:-8080}
export PUBLIC_HOST=${PUBLIC_HOST}

defined_envs=$(printf '${%s} ' $(env | cut -d= -f1))

# /etc/nginx can be a volume filled by an older image: add the missing
# default files (mime.types, ...) without overwriting the existing ones
echo "Preparing /etc/nginx"
for f in "${NGINX_SHARE_DIR}"/defaults/*; do
        [ -e "/etc/nginx/$(basename "$f")" ] || cp -R "$f" /etc/nginx/
done
mkdir -p /etc/nginx/https /etc/nginx/sites-enabled
# remove the generated files first: an earlier run with another UID
# (e.g. root) can leave them not writable for the current user
rm -f /etc/nginx/nginx.conf \
      /etc/nginx/https/nginx.https.available.conf \
      /etc/nginx/https/nginx.https.enabled.conf \
      /etc/nginx/sites-enabled/geonode.conf

# Use the image templates, unless a custom one is in /etc/nginx/templates/
template() {
        if [ -f "/etc/nginx/templates/$1" ]; then
                echo "Using custom template /etc/nginx/templates/$1" >&2
                echo "/etc/nginx/templates/$1"
        else
                echo "${NGINX_SHARE_DIR}/templates/$1"
        fi
}

echo "Replacing environment variables"
envsubst "$defined_envs" < "$(template nginx.conf.envsubst)" > /etc/nginx/nginx.conf
envsubst "$defined_envs" < "$(template nginx.https.available.conf.envsubst)" > /etc/nginx/https/nginx.https.available.conf
envsubst "$defined_envs" < "$(template geonode.conf.envsubst)" > /etc/nginx/sites-enabled/geonode.conf

echo "Enabling or not https configuration"
if [ -z "${HTTPS_HOST}" ]; then
        echo "" > /etc/nginx/https/nginx.https.enabled.conf
else
        ln -sf /etc/nginx/https/nginx.https.available.conf /etc/nginx/https/nginx.https.enabled.conf
fi

echo "Loading nginx autoreloader"
sh /docker-autoreload.sh &

echo "-----------------------------------------------------"
echo "FINISHED NGINX ENTRYPOINT ---------------------------"
echo "-----------------------------------------------------"

# Run the CMD 
exec "$@"
