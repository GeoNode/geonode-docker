#!/bin/bash
# Migrates an existing GeoServer 2 data dir to GeoServer 3.
# Runs at every boot: each step only acts on GeoServer 2 leftovers, and keeps the original as *.pre-gs3
set -e

log() { echo "[GS3 migration] $*"; }
trap 'log "FAILED at line ${LINENO}"' ERR

# GeoServer 3 removed the GeoFence authentication provider, move older config out of security/auth
GEOFENCE_AUTH_DIR="${GEOSERVER_DATA_DIR}/security/auth/geofence"
if [ -d "${GEOFENCE_AUTH_DIR}" ]; then
    log "Moving GeoFence auth provider config to security/geofence-auth.pre-gs3"
    mv "${GEOFENCE_AUTH_DIR}" "${GEOSERVER_DATA_DIR}/security/geofence-auth.pre-gs3"
fi

# use geonode-oidc instead of the removed geonode-oauth2 filter in existing filter chains,
# drop the old geonode-oauth2 login/logout paths and the removed GeoFence auth provider
SECURITY_CONFIG="${GEOSERVER_DATA_DIR}/security/config.xml"
if grep -qE "<filter>geonode-oauth2</filter>|<string>geofence</string>" "${SECURITY_CONFIG}"; then
    log "Updating ${SECURITY_CONFIG} for GeoServer 3 (backup: config.xml.pre-gs3)"
    cp -n "${SECURITY_CONFIG}" "${SECURITY_CONFIG}.pre-gs3"
    sed -i -e 's#<filter>geonode-oauth2</filter>#<filter>geonode-oidc</filter>#g' \
           -e 's#,/j_spring_oauth2_geonode_[a-z]*/\?##g' \
           -e '/<authProviderNames>/,/<\/authProviderNames>/{/<string>geofence<\/string>/d}' \
           "${SECURITY_CONFIG}"
fi

# GeoServer 3 removed the geonode-oauth2 plugin, move the old filter config out of security/filter
GEONODE_OAUTH2_FILTER_DIR="${GEOSERVER_DATA_DIR}/security/filter/geonode-oauth2"
if [ -d "${GEONODE_OAUTH2_FILTER_DIR}" ]; then
    log "Moving geonode-oauth2 filter config to security/geonode-oauth2-filter.pre-gs3"
    mv "${GEONODE_OAUTH2_FILTER_DIR}" "${GEOSERVER_DATA_DIR}/security/geonode-oauth2-filter.pre-gs3"
fi

# GeoServer 3 reads geofence/geofence.properties, move the old geofence-server.properties over it
GEOFENCE_DIR="${GEOSERVER_DATA_DIR}/geofence"
if [ -f "${GEOFENCE_DIR}/geofence-server.properties" ]; then
    log "Moving geofence-server.properties to geofence.properties for GeoServer 3 (backups: *.pre-gs3)"
    cp "${GEOFENCE_DIR}/geofence-server.properties" "${GEOFENCE_DIR}/geofence-server.properties.pre-gs3"
    cp "${GEOFENCE_DIR}/geofence.properties" "${GEOFENCE_DIR}/geofence.properties.pre-gs3" 2>/dev/null || true
    mv "${GEOFENCE_DIR}/geofence-server.properties" "${GEOFENCE_DIR}/geofence.properties"
fi

# GeoServer 3 dropped the H2 disk quota store: without a valid store the tile cache quota is not enforced
GWC_QUOTA_CONFIG="${GEOSERVER_DATA_DIR}/gwc/geowebcache-diskquota.xml"
if grep -qs "<quotaStore>H2</quotaStore>" "${GWC_QUOTA_CONFIG}"; then
    log "Switching the GWC disk quota store from H2 to HSQL (backup: geowebcache-diskquota.xml.pre-gs3)"
    cp -n "${GWC_QUOTA_CONFIG}" "${GWC_QUOTA_CONFIG}.pre-gs3"
    sed -i -e 's#<quotaStore>H2</quotaStore>#<quotaStore>HSQL</quotaStore>#' "${GWC_QUOTA_CONFIG}"
fi

# roles come from the geonode-oidc userinfo claims and GeoNode no longer serves the REST role service endpoints,
# move it out of security/role unless some other config still references it
REST_ROLE_SERVICE="geonode REST role service"
REST_ROLE_SERVICE_DIR="${GEOSERVER_DATA_DIR}/security/role/${REST_ROLE_SERVICE}"
REST_ROLE_SERVICE_REF="<roleServiceName>${REST_ROLE_SERVICE}</roleServiceName>"
if [ -d "${REST_ROLE_SERVICE_DIR}" ]; then
    # geonode-oidc is regenerated from its template after this script
    REST_ROLE_SERVICE_USERS=$(grep -lF "${REST_ROLE_SERVICE_REF}" "${GEOSERVER_DATA_DIR}"/security/*/*/config.xml 2>/dev/null \
        | grep -vF -e "/security/role/${REST_ROLE_SERVICE}/" -e "/security/filter/geonode-oidc/" || true)
    if [ -n "${REST_ROLE_SERVICE_USERS}" ]; then
        log "WARNING: keeping the ${REST_ROLE_SERVICE}, still referenced by: ${REST_ROLE_SERVICE_USERS//$'\n'/, }"
    elif [ ! -f "${GEOSERVER_DATA_DIR}/security/role/default/config.xml" ]; then
        log "WARNING: keeping the ${REST_ROLE_SERVICE}, the default role service is missing"
    else
        if grep -qF "${REST_ROLE_SERVICE_REF}" "${SECURITY_CONFIG}"; then
            log "Switching the active role service to default (backup: config.xml.pre-gs3)"
            cp -n "${SECURITY_CONFIG}" "${SECURITY_CONFIG}.pre-gs3"
            sed -i -e "s#${REST_ROLE_SERVICE_REF}#<roleServiceName>default</roleServiceName>#" "${SECURITY_CONFIG}"
        fi
        REST_ROLE_SERVICE_BACKUP="${GEOSERVER_DATA_DIR}/security/geonode-rest-role-service.pre-gs3"
        if [ -e "${REST_ROLE_SERVICE_BACKUP}" ]; then
            REST_ROLE_SERVICE_BACKUP="${REST_ROLE_SERVICE_BACKUP}.$(date +%Y%m%d%H%M%S)"
        fi
        log "Moving the ${REST_ROLE_SERVICE} config to ${REST_ROLE_SERVICE_BACKUP#"${GEOSERVER_DATA_DIR}/"}"
        mv "${REST_ROLE_SERVICE_DIR}" "${REST_ROLE_SERVICE_BACKUP}"
    fi
fi

# GeoFence only stores this value, drop it once the service is gone
GEOFENCE_CONFIG="${GEOFENCE_DIR}/geofence.properties"
GEOFENCE_REST_ROLE_SERVICE="^org.geoserver.rest.DefaultUserGroupServiceName=${REST_ROLE_SERVICE}$"
if [ ! -d "${REST_ROLE_SERVICE_DIR}" ] && grep -qs "${GEOFENCE_REST_ROLE_SERVICE}" "${GEOFENCE_CONFIG}"; then
    log "Removing the ${REST_ROLE_SERVICE} from geofence.properties (backup: geofence.properties.pre-gs3)"
    cp -n "${GEOFENCE_CONFIG}" "${GEOFENCE_CONFIG}.pre-gs3"
    sed -i -e "/${GEOFENCE_REST_ROLE_SERVICE}/d" "${GEOFENCE_CONFIG}"
fi
