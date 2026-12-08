#!/usr/bin/env bash
set -euo pipefail

ENV_FILE="${ENV_FILE:-.env.local}"
if [[ -f "${ENV_FILE}" ]]; then
  set -a
  # shellcheck disable=SC1090
  source "${ENV_FILE}"
  set +a
fi

DOMAIN="${DOMAIN:-example.local}"
ROOT_HOST="${ROOT_HOST:-${DOMAIN}}"
WWW_HOST="${WWW_HOST:-www.${DOMAIN}}"
WWW_HOST_REGEX="${WWW_HOST//./\\\\.}"
TTRSS_HOST="${TTRSS_HOST:-ttrss.${DOMAIN}}"
MUNIN_HOST="${MUNIN_HOST:-munin.${DOMAIN}}"
TATEGAKI_HOST="${TATEGAKI_HOST:-tategaki.${DOMAIN}}"
TANABAN_HOST="${TANABAN_HOST:-}"
TANABAN_GATEWAY_UPSTREAM="${TANABAN_GATEWAY_UPSTREAM:-}"
SYNCTHING_HOST="${SYNCTHING_HOST:-syncthing.${DOMAIN}}"
OPENVPN_HOST="${OPENVPN_HOST:-openvpn.${DOMAIN}}"
TRAEFIK_HOST="${TRAEFIK_HOST:-traefik.${DOMAIN}}"
EPGREC_HOST="${EPGREC_HOST:-epgrec.${DOMAIN}}"
EPGSTATION_HOST="${EPGSTATION_HOST:-${EPGREC_HOST}}"
MIRAKURUN_HOST="${MIRAKURUN_HOST:-mirakurun.${DOMAIN}}"
WORDPRESS_UPSTREAM="${WORDPRESS_UPSTREAM:-127.0.0.1:8080}"
TTRSS_UPSTREAM="${TTRSS_UPSTREAM:-127.0.0.1:8280}"
MUNIN_UPSTREAM="${MUNIN_UPSTREAM:-127.0.0.1:8081}"
TATEGAKI_UPSTREAM="${TATEGAKI_UPSTREAM:-127.0.0.1:3000}"
SYNCTHING_UPSTREAM="${SYNCTHING_UPSTREAM:-127.0.0.1:8384}"
OPENVPN_ADMIN_UPSTREAM="${OPENVPN_ADMIN_UPSTREAM:-127.0.0.1:943}"
OPENVPN_CLIENT_UPSTREAM="${OPENVPN_CLIENT_UPSTREAM:-127.0.0.1:9443}"
MIRAKURUN_UPSTREAM="${MIRAKURUN_UPSTREAM:-127.0.0.1:40772}"
EPGSTATION_UPSTREAM="${EPGSTATION_UPSTREAM:-127.0.0.1:8888}"
LETSENCRYPT_EMAIL="${LETSENCRYPT_EMAIL:-admin@${DOMAIN}}"
LAN_BIND_ADDRESS="${LAN_BIND_ADDRESS:-127.0.0.1}"
HTTP_PORT="${HTTP_PORT:-80}"
HTTPS_PORT="${HTTPS_PORT:-443}"
TRAEFIK_INTERNAL_PORT="${TRAEFIK_INTERNAL_PORT:-8088}"
TUNNEL_INTERNAL_PORT="${TUNNEL_INTERNAL_PORT:-8089}"
TRAEFIK_LOG_LEVEL="${TRAEFIK_LOG_LEVEL:-INFO}"
BASIC_AUTH_EXEMPT_SOURCE_RANGES="${BASIC_AUTH_EXEMPT_SOURCE_RANGES-127.0.0.1/32,::1/128,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,100.64.0.0/10,fd7a:115c:a1e0::/48}"

mkdir -p data/traefik/dynamic data/letsencrypt data/log

static_target="data/traefik/traefik.yml"
dynamic_target="data/traefik/dynamic/routes.yml"
static_config="$(mktemp data/traefik/.traefik.XXXXXX)"
dynamic_config="$(mktemp data/traefik/dynamic/.routes.XXXXXX)"
middlewares_tmp="$(mktemp)"
routers_tmp="$(mktemp)"
services_tmp="$(mktemp)"
trap 'rm -f "${middlewares_tmp}" "${routers_tmp}" "${services_tmp}" "${static_config}" "${dynamic_config}"' EXIT

emit_redirect_router() {
  local name="$1"
  local rule="$2"
  local service="$3"
  local priority="${4:-100}"

  cat >>"${routers_tmp}" <<EOF
    ${name}-http:
      entryPoints:
        - web
      rule: "${rule}"
      middlewares:
        - https-redirect
      priority: ${priority}
      service: ${service}
EOF
}

emit_tls_router() {
  local name="$1"
  local rule="$2"
  local service="$3"
  local priority="${4:-100}"
  local middlewares="${5:-}"

  cat >>"${routers_tmp}" <<EOF
    ${name}-https:
      entryPoints:
        - websecure
      rule: "${rule}"
      priority: ${priority}
EOF
  if [[ -n "${middlewares}" ]]; then
    cat >>"${routers_tmp}" <<EOF
      middlewares:
${middlewares}
EOF
  fi
  cat >>"${routers_tmp}" <<EOF
      service: ${service}
      tls:
        certResolver: letsencrypt
EOF
}

emit_tunnel_router() {
  local name="$1"
  local rule="$2"
  local service="$3"
  local priority="${4:-200}"
  local middlewares="${5:-}"

  cat >>"${routers_tmp}" <<EOF
    ${name}-tunnel:
      entryPoints:
        - tunnel
      rule: "${rule}"
EOF
  if [[ -n "${middlewares}" ]]; then
    cat >>"${routers_tmp}" <<EOF
      middlewares:
${middlewares}
EOF
  fi
  cat >>"${routers_tmp}" <<EOF
      priority: ${priority}
      service: ${service}
EOF
}

build_client_ip_rule() {
  local range
  local rule=""
  local old_ifs="${IFS}"

  # カンマ区切り・空白区切りのどちらでも書けるようにする。
  IFS=', '
  for range in ${BASIC_AUTH_EXEMPT_SOURCE_RANGES}; do
    [[ -n "${range}" ]] || continue
    if [[ -z "${rule}" ]]; then
      rule="ClientIP(\`${range}\`)"
    else
      rule="${rule} || ClientIP(\`${range}\`)"
    fi
  done
  IFS="${old_ifs}"

  printf '%s' "${rule}"
}

emit_service_url() {
  local name="$1"
  local url="$2"
  local transport="${3:-}"

  cat >>"${services_tmp}" <<EOF
    ${name}:
      loadBalancer:
EOF
  if [[ -n "${transport}" ]]; then
    cat >>"${services_tmp}" <<EOF
        serversTransport: ${transport}
EOF
  fi
  cat >>"${services_tmp}" <<EOF
        servers:
          - url: "${url}"
EOF
}

emit_standard_host() {
  local name="$1"
  local host="$2"
  local url="$3"
  local transport="${4:-}"
  local middlewares="${5:-}"

  emit_redirect_router "${name}" "Host(\`${host}\`)" "${name}" 100
  emit_tls_router "${name}" "Host(\`${host}\`)" "${name}" 100 "${middlewares}"
  emit_service_url "${name}" "${url}" "${transport}"
}

emit_basic_auth_exempt_host() {
  local name="$1"
  local host="$2"
  local service="$3"
  local middlewares="${4:-}"
  local client_ip_rule

  client_ip_rule="$(build_client_ip_rule)"
  [[ -n "${client_ip_rule}" ]] || return 0

  emit_tls_router \
    "${name}-basic-auth-exempt" \
    "Host(\`${host}\`) && (${client_ip_rule})" \
    "${service}" \
    300 \
    "${middlewares}"
}

emit_protected_standard_host() {
  local name="$1"
  local host="$2"
  local url="$3"
  local transport="${4:-}"

  emit_standard_host "${name}" "${host}" "${url}" "${transport}" $'        - protected-basic-auth'
  emit_basic_auth_exempt_host "${name}" "${host}" "${name}"
}

emit_tunnel_router "wordpress" "Host(\`${ROOT_HOST}\`)" "wordpress"
emit_tunnel_router "tategaki" "Host(\`${TATEGAKI_HOST}\`)" "tategaki"
emit_tunnel_router \
  "wordpress-www" \
  "Host(\`${WWW_HOST}\`)" \
  "wordpress" \
  200 \
  $'        - www-to-apex'
emit_tunnel_router \
  "munin" \
  "Host(\`${MUNIN_HOST}\`)" \
  "munin" \
  200 \
  $'        - protected-basic-auth\n        - munin-prefix'

if [[ -n "${TANABAN_HOST}" && -n "${TANABAN_GATEWAY_UPSTREAM}" ]]; then
  if [[ ! "${TANABAN_GATEWAY_UPSTREAM}" =~ ^127\.0\.0\.1:[0-9]{1,5}$ ]]; then
    echo 'TANABAN_GATEWAY_UPSTREAM には棚番帳Caddyのループバックアドレスとポートを指定してください。' >&2
    exit 1
  fi
  emit_tunnel_router "tanaban" "Host(\`${TANABAN_HOST}\`)" "tanaban"
  emit_standard_host "tanaban" "${TANABAN_HOST}" "http://${TANABAN_GATEWAY_UPSTREAM}"
elif [[ -n "${TANABAN_HOST}" ]]; then
  tanaban_proxy_secret="$(<secrets/tanaban_proxy_key)"
  if [[ ! "${tanaban_proxy_secret}" =~ ^[0-9a-f]{64}$ ]] || [[ ! -s data/traefik/dynamic/.tanaban.htpasswd ]]; then
    echo "棚番帳の認証設定が不足しています。" >&2
    exit 1
  fi

  emit_tunnel_router "tanaban" "Host(\`${TANABAN_HOST}\`)" "tanaban" 200 \
    $'        - https-redirect\n        - tanaban-security-headers\n        - tanaban-login-limit\n        - tanaban-login'
  emit_redirect_router "tanaban" "Host(\`${TANABAN_HOST}\`)" "tanaban"
  emit_tls_router "tanaban" "Host(\`${TANABAN_HOST}\`)" "tanaban" 100 \
    $'        - tanaban-security-headers\n        - tanaban-lan-login-limit\n        - tanaban-login'
  emit_service_url "tanaban" "http://127.0.0.1:3001"
  cat >>"${middlewares_tmp}" <<EOF
    tanaban-security-headers:
      headers:
        customRequestHeaders:
          X-Tanaban-Proxy-Key: "${tanaban_proxy_secret}"
        customResponseHeaders:
          Cache-Control: "private, no-store"
          X-Robots-Tag: "noindex, nofollow"
    tanaban-login-limit:
      rateLimit:
        average: 12
        burst: 40
        sourceCriterion:
          requestHeaderName: CF-Connecting-IP
    tanaban-lan-login-limit:
      rateLimit:
        average: 12
        burst: 40
    tanaban-login:
      basicAuth:
        realm: "Tanaban"
        usersFile: /etc/traefik/dynamic/.tanaban.htpasswd
        headerField: X-Tanaban-User
        removeHeader: true
EOF
fi

emit_standard_host "wordpress" "${ROOT_HOST}" "http://${WORDPRESS_UPSTREAM}"
emit_standard_host "ttrss" "${TTRSS_HOST}" "http://${TTRSS_UPSTREAM}"
emit_standard_host "tategaki" "${TATEGAKI_HOST}" "http://${TATEGAKI_UPSTREAM}"
emit_standard_host "syncthing" "${SYNCTHING_HOST}" "http://${SYNCTHING_UPSTREAM}"
emit_protected_standard_host "mirakurun" "${MIRAKURUN_HOST}" "http://${MIRAKURUN_UPSTREAM}"
emit_protected_standard_host "epgrec" "${EPGREC_HOST}" "http://${EPGSTATION_UPSTREAM}"

if [[ "${EPGSTATION_HOST}" != "${EPGREC_HOST}" ]]; then
  emit_protected_standard_host "epgstation" "${EPGSTATION_HOST}" "http://${EPGSTATION_UPSTREAM}"
fi

emit_redirect_router "openvpn-admin" "Host(\`${OPENVPN_HOST}\`) && PathPrefix(\`/admin\`)" "openvpn-admin" 200
emit_tls_router "openvpn-admin" "Host(\`${OPENVPN_HOST}\`) && PathPrefix(\`/admin\`)" "openvpn-admin" 200
emit_service_url "openvpn-admin" "https://${OPENVPN_ADMIN_UPSTREAM}" "insecure-skip-verify"

emit_redirect_router "openvpn-client" "Host(\`${OPENVPN_HOST}\`)" "openvpn-admin" 100
emit_tls_router "openvpn-client" "Host(\`${OPENVPN_HOST}\`)" "openvpn-admin" 100

emit_redirect_router "traefik" "Host(\`${TRAEFIK_HOST}\`)" "api@internal" 100
emit_redirect_router "munin" "Host(\`${MUNIN_HOST}\`)" "munin" 100
cat >>"${routers_tmp}" <<EOF
    munin-https:
      entryPoints:
        - websecure
      rule: "Host(\`${MUNIN_HOST}\`)"
      priority: 100
      middlewares:
        - protected-basic-auth
        - munin-prefix
      service: munin
      tls:
        certResolver: letsencrypt
EOF
emit_service_url "munin" "http://${MUNIN_UPSTREAM}"
emit_basic_auth_exempt_host "munin" "${MUNIN_HOST}" "munin" $'        - munin-prefix'
cat >>"${routers_tmp}" <<EOF
    traefik-root-https:
      entryPoints:
        - websecure
      rule: "Host(\`${TRAEFIK_HOST}\`) && Path(\`/\`)"
      middlewares:
        - protected-basic-auth
        - traefik-dashboard-root
      priority: 200
      service: api@internal
      tls:
        certResolver: letsencrypt
    traefik-dashboard-https:
      entryPoints:
        - websecure
      rule: "Host(\`${TRAEFIK_HOST}\`) && (PathPrefix(\`/api\`) || PathPrefix(\`/dashboard\`))"
      priority: 100
      middlewares:
        - protected-basic-auth
      service: api@internal
      tls:
        certResolver: letsencrypt
EOF

traefik_client_ip_rule="$(build_client_ip_rule)"
if [[ -n "${traefik_client_ip_rule}" ]]; then
  cat >>"${routers_tmp}" <<EOF
    traefik-root-basic-auth-exempt-https:
      entryPoints:
        - websecure
      rule: "Host(\`${TRAEFIK_HOST}\`) && Path(\`/\`) && (${traefik_client_ip_rule})"
      middlewares:
        - traefik-dashboard-root
      priority: 300
      service: api@internal
      tls:
        certResolver: letsencrypt
    traefik-dashboard-basic-auth-exempt-https:
      entryPoints:
        - websecure
      rule: "Host(\`${TRAEFIK_HOST}\`) && (PathPrefix(\`/api\`) || PathPrefix(\`/dashboard\`)) && (${traefik_client_ip_rule})"
      priority: 300
      service: api@internal
      tls:
        certResolver: letsencrypt
EOF
fi

cat >"${static_config}" <<EOF
api:
  dashboard: true

log:
  level: ${TRAEFIK_LOG_LEVEL}

accessLog:
  filePath: /var/log/traefik/access.log

entryPoints:
  web:
    address: ${LAN_BIND_ADDRESS}:${HTTP_PORT}
  websecure:
    address: ${LAN_BIND_ADDRESS}:${HTTPS_PORT}
  tunnel:
    address: 127.0.0.1:${TUNNEL_INTERNAL_PORT}
    forwardedHeaders:
      trustedIPs:
        - 127.0.0.1/32
        - ::1/128
  traefik:
    address: 127.0.0.1:${TRAEFIK_INTERNAL_PORT}

providers:
  file:
    filename: /etc/traefik/dynamic/routes.yml
    watch: true

certificatesResolvers:
  letsencrypt:
    acme:
      email: ${LETSENCRYPT_EMAIL}
      storage: /letsencrypt/acme.json
      dnsChallenge:
        provider: cloudflare
        resolvers:
          - 1.1.1.1:53
          - 1.0.0.1:53

ping: {}
EOF

cat >"${dynamic_config}" <<EOF
http:
  middlewares:
    https-redirect:
      redirectScheme:
        scheme: https
        permanent: true
    protected-basic-auth:
      basicAuth:
        usersFile: /etc/traefik/.htpasswd
    traefik-dashboard-root:
      redirectRegex:
        regex: "^https?://([^/]+)/?$"
        replacement: "https://\${1}/dashboard/"
        permanent: true
    www-to-apex:
      redirectRegex:
        regex: "^https?://${WWW_HOST_REGEX}/(.*)"
        replacement: "https://${ROOT_HOST}/\${1}"
        permanent: true
    munin-prefix:
      addPrefix:
        prefix: /munin
EOF
cat "${middlewares_tmp}" >>"${dynamic_config}"
cat >>"${dynamic_config}" <<EOF

  serversTransports:
    insecure-skip-verify:
      insecureSkipVerify: true

  routers:
EOF
cat "${routers_tmp}" >>"${dynamic_config}"
cat >>"${dynamic_config}" <<EOF

  services:
EOF
cat "${services_tmp}" >>"${dynamic_config}"

# 読み込み途中の不完全な設定が反映されないよう、完成してから置き換える。
chmod 600 "${static_config}" "${dynamic_config}"
mv -f "${static_config}" "${static_target}"
mv -f "${dynamic_config}" "${dynamic_target}"
echo "Traefik設定を生成しました。"
