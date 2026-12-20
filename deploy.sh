#!/usr/bin/env bash
# birsmm.az blue/green deploy tool.
#
#   deploy.sh test <tag>       pull <tag> and restart the TEST container (test.birsmm.az)
#   deploy.sh promote <tag>    pull <tag> into the INACTIVE colour, health-check it, switch birsmm.az to it
#   deploy.sh rollback         switch birsmm.az back to the previous colour (must still be running & healthy)
#   deploy.sh switch <colour>  force birsmm.az to green|blue (health-checked)
#   deploy.sh status           what is live, which tags, container health
#   deploy.sh logs <target>    follow logs: green|blue|test|router|cloudflared
#   deploy.sh up               (re)create everything from .env (first start / after editing compose)
#
# State: .env (GREEN_TAG/BLUE_TAG/TEST_TAG), state/ACTIVE, state/router/*.caddy, state/history.log
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$HERE"
STATE="$HERE/state"
mkdir -p "$STATE/router"
ENV_FILE="$HERE/.env"
[[ -f "$ENV_FILE" ]] || { echo "ERROR: $ENV_FILE yoxdur. .env.example-dan kopyalayın." >&2; exit 1; }
# shellcheck disable=SC1090
set -a; source "$ENV_FILE"; set +a
APP_PORT="${APP_PORT:-3000}"; HEALTH_PATH="${HEALTH_PATH:-/health}"; HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-90}"; KEEP_PREVIOUS="${KEEP_PREVIOUS:-1}"
DOMAIN="${DOMAIN:-birsmm.az}"

compose() { docker compose --project-name birsmm -f "$HERE/docker-compose.yml" "$@"; }
# the db profile needs a real password; without the profile the variable is irrelevant
if [[ "${COMPOSE_PROFILES:-}" == *db* && -z "${DB_PASSWORD:-}" ]]; then echo "ERROR: COMPOSE_PROFILES=db tələb edir ki, .env-də DB_PASSWORD dolu olsun" >&2; exit 1; fi
log() { printf '%s  %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "$STATE/history.log" >&2; }
die() { log "FAILED: $*"; exit 1; }

active() { cat "$STATE/ACTIVE" 2>/dev/null || echo green; }
other() { [[ "$1" == green ]] && echo blue || echo green; }
valid_colour() { [[ "$1" == green || "$1" == blue ]] || die "colour must be green or blue"; }
valid_tag() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$ ]] || die "invalid image tag: $1"; }

set_env() { # set_env KEY VALUE  (in .env)
  local key="$1" val="$2"
  if grep -q "^${key}=" "$ENV_FILE"; then sed -i "s|^${key}=.*|${key}=${val}|" "$ENV_FILE"; else echo "${key}=${val}" >> "$ENV_FILE"; fi
}

write_router() { # write_router <colour>  -> dynamic Caddy snippets
  cat > "$STATE/router/upstream.caddy" <<EOF
reverse_proxy app-$1:${APP_PORT} {
	header_up X-Forwarded-Proto https
	health_uri ${HEALTH_PATH}
	health_interval 10s
	fail_duration 15s
}
EOF
  printf 'respond "%s" 200\n' "$1" > "$STATE/router/active.caddy"
}

ghcr_login() {
  # one-shot credentials passed over SSH by GitHub Actions (GITHUB_TOKEN) win over the permanent ones in .env
  local user="${GHCR_ONESHOT_USER:-${GHCR_USER:-}}" token="${GHCR_ONESHOT_TOKEN:-${GHCR_TOKEN:-}}"
  if [[ -n "$token" && -n "$user" ]]; then
    printf '%s' "$token" | docker login ghcr.io -u "$user" --password-stdin >/dev/null 2>&1 || log "warning: ghcr login failed"
  fi
}
ghcr_logout() { [[ -n "${GHCR_ONESHOT_TOKEN:-}" ]] && docker logout ghcr.io >/dev/null 2>&1 || true; }
trap ghcr_logout EXIT

wait_healthy() { # wait_healthy <service> : poll the app from inside the network until $HEALTH_PATH answers 200
  local svc="$1" deadline=$(( $(date +%s) + HEALTH_TIMEOUT ))
  log "waiting for $svc to answer ${HEALTH_PATH} (timeout ${HEALTH_TIMEOUT}s)…"
  while (( $(date +%s) < deadline )); do
    if compose exec -T router wget -qO- --timeout=3 "http://${svc}:${APP_PORT}${HEALTH_PATH}" >/dev/null 2>&1; then
      log "$svc is healthy"; return 0
    fi
    sleep 3
  done
  log "--- last logs of $svc ---"; compose logs --tail 40 "$svc" >&2 || true
  return 1
}

reload_router() {
  compose exec -T router caddy reload --config /etc/caddy/Caddyfile 2>/dev/null || compose up -d router
  local got; got="$(compose exec -T router wget -qO- --timeout=3 http://localhost/__active 2>/dev/null || true)"
  [[ "$got" == "$1" ]] || die "router did not switch (reports '$got', wanted '$1')"
}

ensure_router_state() {
  [[ -f "$STATE/ACTIVE" ]] || echo green > "$STATE/ACTIVE"
  [[ -f "$STATE/router/upstream.caddy" ]] || write_router "$(active)"
}

cmd_up() {
  ensure_router_state; ghcr_login
  for f in env/production.env env/test.env; do [[ -f "$f" ]] || { cp "$f.example" "$f"; log "created $f from example — fill it in"; }; done
  # infrastructure first: router + tunnel (+ db/redis when their profile is on)
  local infra=(router cloudflared)
  [[ "${COMPOSE_PROFILES:-}" == *db* ]] && infra+=(db db-test)
  [[ "${COMPOSE_PROFILES:-}" == *redis* ]] && infra+=(redis)
  compose up -d --remove-orphans "${infra[@]}"
  # app containers only when their image can be pulled (the first app build may not exist yet)
  for svc in app-green app-blue app-test; do
    if compose pull -q "$svc" >/dev/null 2>&1; then
      compose up -d --no-deps "$svc" && log "$svc started"
    else
      log "$svc skipped: image not available yet (will start on first test/promote)"
    fi
  done
  cmd_status
}

cmd_test() {
  local tag="${1:-}"; [[ -n "$tag" ]] || die "usage: deploy.sh test <tag>"; valid_tag "$tag"
  ensure_router_state; ghcr_login
  log "TEST  <- ${IMAGE}:${tag}"
  set_env TEST_TAG "$tag"; export TEST_TAG="$tag"
  compose pull app-test
  compose up -d --no-deps app-test
  wait_healthy app-test || die "test container unhealthy; previous test image replaced anyway (check logs)"
  log "test.${DOMAIN} is now ${tag}"
}

cmd_promote() {
  local tag="${1:-}"; [[ -n "$tag" ]] || die "usage: deploy.sh promote <tag>"; valid_tag "$tag"
  ensure_router_state; ghcr_login
  local cur; cur="$(active)"; local next; next="$(other "$cur")"
  log "PROMOTE ${IMAGE}:${tag} -> ${next} (currently live: ${cur})"
  set_env "$(tr '[:lower:]' '[:upper:]' <<< "$next")_TAG" "$tag"
  if [[ "$next" == green ]]; then export GREEN_TAG="$tag"; else export BLUE_TAG="$tag"; fi
  compose pull "app-$next"
  compose up -d --no-deps "app-$next"
  if ! wait_healthy "app-$next"; then
    log "new ${next} is NOT healthy — ${cur} stays live, nothing switched"; exit 1
  fi
  write_router "$next"; reload_router "$next"
  echo "$cur" > "$STATE/PREVIOUS"; echo "$next" > "$STATE/ACTIVE"
  log "SWITCHED ${DOMAIN}: ${cur} -> ${next} (${tag})"
  if [[ "$KEEP_PREVIOUS" != "1" ]]; then compose stop "app-$cur" >/dev/null && log "stopped previous ${cur}"; fi
}

cmd_switch() {
  local target="${1:-}"; valid_colour "$target"; ensure_router_state
  local cur; cur="$(active)"
  [[ "$target" != "$cur" ]] || { log "${target} is already live"; return 0; }
  compose up -d --no-deps "app-$target" >/dev/null
  wait_healthy "app-$target" || die "${target} is not healthy; staying on ${cur}"
  write_router "$target"; reload_router "$target"
  echo "$cur" > "$STATE/PREVIOUS"; echo "$target" > "$STATE/ACTIVE"
  log "SWITCHED ${DOMAIN}: ${cur} -> ${target}"
}

cmd_rollback() {
  local prev; prev="$(cat "$STATE/PREVIOUS" 2>/dev/null || other "$(active)")"
  log "ROLLBACK -> ${prev}"
  cmd_switch "$prev"
}

cmd_status() {
  ensure_router_state
  local cur; cur="$(active)"
  echo "live (${DOMAIN}):  ${cur}   image ${IMAGE}:$([[ $cur == green ]] && echo "${GREEN_TAG:-?}" || echo "${BLUE_TAG:-?}")"
  echo "standby:           $(other "$cur")   image ${IMAGE}:$([[ $cur == green ]] && echo "${BLUE_TAG:-?}" || echo "${GREEN_TAG:-?}")"
  echo "test (${TEST_DOMAIN:-test.$DOMAIN}): image ${IMAGE}:${TEST_TAG:-?}"
  echo "router says:       $(compose exec -T router wget -qO- --timeout=3 http://localhost/__active 2>/dev/null || echo 'router not running')"
  echo
  compose ps --format 'table {{.Name}}\t{{.Status}}\t{{.Image}}' 2>/dev/null || compose ps
  echo
  echo "last deploys:"; tail -n 8 "$STATE/history.log" 2>/dev/null || echo "  (none yet)"
}

cmd_logs() {
  case "${1:-}" in
    green|blue|test) compose logs -f --tail 200 "app-$1" ;;
    router|cloudflared|db|db-test|redis) compose logs -f --tail 200 "$1" ;;
    *) die "usage: deploy.sh logs green|blue|test|router|cloudflared|db|db-test|redis" ;;
  esac
}

# one deploy at a time
exec 9>"$STATE/.lock"
if ! flock -n 9; then echo "another deploy is running, waiting…" >&2; flock 9; fi

case "${1:-}" in
  up)       cmd_up ;;
  test)     cmd_test "${2:-}" ;;
  promote)  cmd_promote "${2:-}" ;;
  rollback) cmd_rollback ;;
  switch)   cmd_switch "${2:-}" ;;
  status)   cmd_status ;;
  logs)     cmd_logs "${2:-}" ;;
  *) sed -n '2,12p' "$0"; exit 1 ;;
esac
