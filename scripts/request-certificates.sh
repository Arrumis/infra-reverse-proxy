#!/usr/bin/env bash
set -euo pipefail

ENV_FILE="${ENV_FILE:-.env.local}"
if [[ -f "${ENV_FILE}" ]]; then
  set -a
  # shellcheck disable=SC1090
  source "${ENV_FILE}"
  set +a
fi

if ! command -v curl >/dev/null 2>&1; then
  echo "curl is required" >&2
  exit 1
fi

DOMAIN="${DOMAIN:-example.local}"
LAN_BIND_ADDRESS="${LAN_BIND_ADDRESS:-127.0.0.1}"
ROOT_HOST="${ROOT_HOST:-${DOMAIN}}"
TTRSS_HOST="${TTRSS_HOST:-ttrss.${DOMAIN}}"
MUNIN_HOST="${MUNIN_HOST:-munin.${DOMAIN}}"
TATEGAKI_HOST="${TATEGAKI_HOST:-tategaki.${DOMAIN}}"
SYNCTHING_HOST="${SYNCTHING_HOST:-syncthing.${DOMAIN}}"
OPENVPN_HOST="${OPENVPN_HOST:-openvpn.${DOMAIN}}"
TRAEFIK_HOST="${TRAEFIK_HOST:-traefik.${DOMAIN}}"
MIRAKURUN_HOST="${MIRAKURUN_HOST:-mirakurun.${DOMAIN}}"
EPGREC_HOST="${EPGREC_HOST:-epgrec.${DOMAIN}}"
EPGSTATION_HOST="${EPGSTATION_HOST:-${EPGREC_HOST}}"

TANABAN_HOST="${TANABAN_HOST:-}"
checks=()
read -r -a services <<<"${CERTIFICATE_SERVICES:-infra-reverse-proxy app-wordpress app-ttrss infra-munin app-tategaki app-syncthing app-openvpn app-mirakurun-epgstation}"
for service in "${services[@]}"; do
  case "${service}" in
    infra-reverse-proxy) checks+=("${TRAEFIK_HOST}|/dashboard/") ;;
    app-wordpress) checks+=("${ROOT_HOST}|/") ;;
    app-ttrss) checks+=("${TTRSS_HOST}|/tt-rss/") ;;
    infra-munin) checks+=("${MUNIN_HOST}|/") ;;
    app-tategaki) checks+=("${TATEGAKI_HOST}|/") ;;
    app-syncthing) checks+=("${SYNCTHING_HOST}|/") ;;
    app-openvpn) checks+=("${OPENVPN_HOST}|/admin") ;;
    app-mirakurun-epgstation)
      checks+=("${MIRAKURUN_HOST}|/" "${EPGREC_HOST}|/")
      if [[ "${EPGSTATION_HOST}" != "${EPGREC_HOST}" ]]; then
        checks+=("${EPGSTATION_HOST}|/")
      fi
      ;;
    app-tanaban)
      if [[ -n "${TANABAN_HOST}" ]]; then
        checks+=("${TANABAN_HOST}|/")
      fi
      ;;
  esac
done

./scripts/render-configs.sh
docker compose --env-file "${ENV_FILE}" up -d

sleep 3

failures=()
soft_failures=()

trigger_host() {
  local host="$1"
  local path="$2"
  local attempt

  for attempt in 1 2 3 4 5; do
    if curl -kfsSI --resolve "${host}:443:${LAN_BIND_ADDRESS}" "https://${host}${path}" >/dev/null 2>&1; then
      return 0
    fi
    sleep 5
  done

  return 1
}

for item in "${checks[@]}"; do
  host="${item%%|*}"
  path="${item#*|}"
  if ! trigger_host "${host}" "${path}"; then
    if [[ "${host}" == "${TRAEFIK_HOST}" ]]; then
      soft_failures+=("${host}")
    else
      failures+=("${host}")
    fi
  fi
done

if [[ "${#failures[@]}" -gt 0 ]]; then
  printf '証明書の取得確認に失敗しました:%s\n' " ${failures[*]}" >&2
  exit 1
fi

if [[ "${#soft_failures[@]}" -gt 0 ]]; then
  printf '証明書の取得確認で警告がありました:%s\n' " ${soft_failures[*]}" >&2
fi

echo "Traefikの証明書取得確認が完了しました。"
