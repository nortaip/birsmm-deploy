#!/usr/bin/env bash
# One-time server setup for birsmm.az (run as root on the server):
#   git clone https://github.com/nortaip/birsmm-deploy /opt/birsmm && bash /opt/birsmm/install.sh
#
# - installs Docker if missing
# - creates the `deploy` user (docker group) that GitHub Actions uses over SSH (forced command, no shell access)
# - creates .env and env/*.env from the examples
# - prints the public key fingerprint info and the values the app-repo owner must put into GitHub Secrets
set -euo pipefail
TARGET="/opt/birsmm"
[[ $EUID -eq 0 ]] || { echo "root ilə işlədin: sudo bash install.sh" >&2; exit 1; }
[[ -f "$TARGET/deploy.sh" ]] || { echo "Bu skript $TARGET altında olmalıdır: git clone … $TARGET" >&2; exit 1; }
cd "$TARGET"

if ! command -v docker >/dev/null 2>&1; then
  echo "==> Docker quraşdırılır"; curl -fsSL https://get.docker.com | sh
fi
docker compose version >/dev/null 2>&1 || { echo "docker compose plugin yoxdur" >&2; exit 1; }

echo "==> deploy istifadəçisi"
id -u deploy >/dev/null 2>&1 || useradd --create-home --shell /bin/bash deploy
usermod -aG docker deploy
install -d -m 700 -o deploy -g deploy /home/deploy/.ssh
touch /home/deploy/.ssh/authorized_keys; chown deploy:deploy /home/deploy/.ssh/authorized_keys; chmod 600 /home/deploy/.ssh/authorized_keys

echo "==> fayllar"
chmod +x deploy.sh ssh-command.sh
mkdir -p state/router env
[[ -f .env ]] || { cp .env.example .env; echo "   .env yaradıldı — IMAGE, CLOUDFLARE_TUNNEL_TOKEN, (GHCR_*), DB_PASSWORD doldurun"; }
[[ -f env/production.env ]] || cp env/production.env.example env/production.env
[[ -f env/test.env ]] || cp env/test.env.example env/test.env
chown -R deploy:deploy "$TARGET"
chmod 600 .env env/*.env

# SSH key for GitHub Actions: generated here, private part printed ONCE for the Secrets, never stored elsewhere
if ! grep -q 'ssh-command.sh' /home/deploy/.ssh/authorized_keys; then
  echo "==> GitHub Actions üçün SSH açarı"
  KEYTMP="$(mktemp -d)"
  ssh-keygen -t ed25519 -N "" -C "github-actions-birsmm" -f "$KEYTMP/key" >/dev/null
  printf 'command="%s/ssh-command.sh",no-port-forwarding,no-agent-forwarding,no-X11-forwarding,no-pty %s\n' "$TARGET" "$(cat "$KEYTMP/key.pub")" >> /home/deploy/.ssh/authorized_keys
  echo
  echo "################################################################################"
  echo "#  Tətbiq reposunun sahibinə göndərin (GitHub repo -> Settings -> Secrets -> Actions):"
  echo "#    DEPLOY_HOST     = $(curl -4 -s --max-time 5 ifconfig.me || hostname -I | awk '{print $1}')"
  echo "#    DEPLOY_USER     = deploy"
  echo "#    DEPLOY_SSH_KEY  = (aşağıdakı PRIVATE açar, bütün sətirlər daxil)"
  echo "################################################################################"
  cat "$KEYTMP/key"
  echo "################################################################################"
  echo "#  Bu açar bir daha göstərilməyəcək. Yalnız deploy.sh test/promote/rollback/status işlədə bilir."
  echo "################################################################################"
  rm -rf "$KEYTMP"
fi

echo
echo "Növbəti addımlar:"
echo "  1) nano $TARGET/.env             -> IMAGE, CLOUDFLARE_TUNNEL_TOKEN, GHCR_USER/GHCR_TOKEN (private imic üçün), DB_PASSWORD"
echo "  2) nano $TARGET/env/production.env və env/test.env"
echo "  3) Cloudflare Tunnel 'birsmm' -> Routes: birsmm.az -> http://router:80 ; test.birsmm.az -> http://router:80"
echo "  4) su - deploy -c '$TARGET/deploy.sh up'    (ilk start; imic hələ yoxdursa test/promote ilk push-dan sonra gələcək)"
echo "  5) Tətbiq reposuna templates/app-deploy.yml -> .github/workflows/deploy.yml  (+ Dockerfile, /health)"
