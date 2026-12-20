#!/usr/bin/env bash
# Forced command for the `deploy` user's SSH key (set by install.sh in authorized_keys).
# GitHub Actions connects as `deploy` and may run ONLY these: test <tag> | promote <tag> | rollback | status
set -euo pipefail
cmd="${SSH_ORIGINAL_COMMAND:-}"
read -r -a parts <<< "$cmd"
action="${parts[0]:-}"; arg="${parts[1]:-}"
case "$action" in
  test|promote)
    [[ "$arg" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$ ]] || { echo "bad tag" >&2; exit 2; }
    exec /opt/birsmm/deploy.sh "$action" "$arg" ;;
  rollback|status)
    exec /opt/birsmm/deploy.sh "$action" ;;
  *)
    echo "not allowed: $cmd" >&2; exit 2 ;;
esac
