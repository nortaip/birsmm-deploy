# birsmm-deploy

`birsmm.az` üçün serverdəki quraşdırma: **blue/green production**, **test mühiti**, daxili router və
Cloudflare Tunnel. Tətbiq kodu başqa repodadır; bu repo yalnız hazır Docker imicini işə salır və
onu təhlükəsiz şəkildə dəyişdirir.

```
                          ┌──────────────┐     birsmm.az        ┌────────────┐   aktiv rəng   ┌───────────┐
 internet ──Cloudflare──▶ │  cloudflared │ ───────────────────▶ │   router   │ ─────────────▶ │ app-green │  ◀─ production A
                          │   (tunel)    │     test.birsmm.az   │  (Caddy)   │        ╲       └───────────┘
                          └──────────────┘ ───────────────────▶ │            │         ╲      ┌───────────┐
                                                                └─────┬──────┘          ╰───▶ │ app-blue  │  ◀─ production B
                                                                      │                       └───────────┘
                                                                      ▼
                                                                ┌───────────┐
                                                                │ app-test  │  ◀─ staging (main-ə hər push)
                                                                └───────────┘
```

- `birsmm.az` → router → **aktiv rəng** (`green` və ya `blue`). Yeni versiya həmişə **qeyri-aktiv** rəngə
  qurulur, sağlamlıq yoxlamasından keçəndən sonra router 1 saniyəyə ona çevrilir (kəsinti yoxdur). Köhnə rəng
  işlək qalır, bir əmrlə geri qayıtmaq olur.
- `test.birsmm.az` → `app-test`: `main` branch-ına hər push-da avtomatik yenilənir. Ayrı baza.
- Heç bir port internetə açılmır; hər şey Cloudflare Tunnel üzərindən gəlir.
- Hər üç tətbiq konteyneri eyni imicdən, fərqli tag-larla işləyir. İmici tətbiq reposunun GitHub Actions-ı qurub
  GHCR-ə göndərir; server yalnız çəkir.

## Serverdə quraşdırma (bir dəfə)

```bash
git clone https://github.com/nortaip/birsmm-deploy /opt/birsmm && sudo bash /opt/birsmm/install.sh
```

Skript: Docker (yoxdursa), `deploy` istifadəçisi (yalnız deploy əmrlərini işlədə bilən SSH açarı ilə),
`.env` və `env/*.env` nümunələrdən, və ekrana **GitHub Secrets üçün dəyərləri** çıxarır (DEPLOY_HOST,
DEPLOY_USER, DEPLOY_SSH_KEY). Həmin üç dəyəri tətbiq reposunun sahibinə verin; private açar bir dəfə göstərilir.

Sonra:

1. `nano /opt/birsmm/.env`: `IMAGE=ghcr.io/<repo-sahibi>/<repo>` (kiçik hərflərlə), `CLOUDFLARE_TUNNEL_TOKEN`,
   imic private qalacaqsa `GHCR_USER`/`GHCR_TOKEN` (repo sahibindən `read:packages` icazəli PAT), baza lazımsa
   `COMPOSE_PROFILES=db` və `DB_PASSWORD`.
2. `nano /opt/birsmm/env/production.env` və `env/test.env`: tətbiqin öz dəyişənləri (DATABASE_URL və s.).
3. Cloudflare → Zero Trust → Tunnels → `birsmm` → **Routes**: `birsmm.az` → `HTTP` → `router:80`,
   `test.birsmm.az` → `HTTP` → `router:80`. (Router host adına görə ayırır.)
4. İlk start: `su - deploy -c '/opt/birsmm/deploy.sh up'`. İmic hələ GHCR-də yoxdursa tətbiq konteynerləri ilk
   `main` push-dan sonra qalxacaq; router və tunel dərhal işləyir.

## Tətbiq reposunun sahibinə lazım olanlar

1. `templates/app-deploy.yml` → repoda `.github/workflows/deploy.yml`.
2. `Dockerfile` (nümunə: `templates/Dockerfile.node`). Şərt: tətbiq `$PORT`-da dinləyir, `GET /health` 200 qaytarır
   (nümunə: `templates/health-example.js`), diskə yalnız `/app/uploads`-a yazır.
3. Repo → Settings → Secrets and variables → Actions: `DEPLOY_HOST`, `DEPLOY_USER`, `DEPLOY_SSH_KEY`.
4. (İstəyə görə) Settings → Environments: `production` mühitinə "Required reviewers" qoyulsa, tag vurulanda
   production-a çıxış sizin təsdiqinizi gözləyəcək.
5. İmic **private qala bilər**: workflow hər deploy-da öz müvəqqəti `GITHUB_TOKEN`-ini SSH ilə serverə ötürür,
   server onunla imici çəkir və dərhal çıxış edir; heç yerdə daimi token saxlanmır. (İstəsəniz paketi public
   etmək və ya serverə `GHCR_USER`/`GHCR_TOKEN` yazmaq da olar; əl ilə `deploy.sh test …` işlətmək üçün bunlardan
   biri lazımdır, çünki müvəqqəti token yalnız Actions-dan gəlir.)

## Gündəlik axın

| Hadisə | Nə olur |
|---|---|
| `main`-ə push | Actions imici qurur (`sha-abc1234`, `test`), serverdə `deploy.sh test sha-abc1234` → `test.birsmm.az` yenilənir |
| `v1.2.3` tag-ı push | Actions imici qurur (`v1.2.3`, `latest`), serverdə `deploy.sh promote v1.2.3` → qeyri-aktiv rəngə qurulur, sağlamsa `birsmm.az` ona keçir |
| Actions → Run workflow → `rollback` | router əvvəlki rəngə qayıdır (o hələ işləyir) |
| Actions → Run workflow → `promote` + tag | istənilən köhnə/yeni tag-ı production-a çıxarmaq |

Serverdə əl ilə (istifadəçi `deploy` və ya root):

```bash
/opt/birsmm/deploy.sh status            # kim aktivdir, hansı tag-lar, konteynerlərin vəziyyəti, son deploy-lar
/opt/birsmm/deploy.sh promote v1.2.3    # blue/green çıxış
/opt/birsmm/deploy.sh rollback          # geri
/opt/birsmm/deploy.sh switch green      # məcburi rəng seçimi (sağlamlıq yoxlanılır)
/opt/birsmm/deploy.sh test sha-abc1234  # test mühitini konkret imicə keçir
/opt/birsmm/deploy.sh logs green        # green|blue|test|router|cloudflared|db
```

## Necə işləyir (detallar)

- **Router** (`router/Caddyfile`): `test.birsmm.az` → `app-test`; qalan hər şey → `state/router/upstream.caddy`
  faylındakı `reverse_proxy app-<rəng>`. `deploy.sh` bu faylı yazıb `caddy reload` edir; bağlantılar kəsilmir.
  `GET /__active` hazırda hansı rəngin canlı olduğunu qaytarır (deploy skripti keçidi bununla təsdiqləyir).
- **Sağlamlıq**: yeni konteyner `HEALTH_TIMEOUT` (90 s) ərzində `GET /health` 200 verməsə, keçid olmur, köhnə rəng
  canlı qalır, skript xəta ilə bitir (Actions qırmızı olur).
- **Vəziyyət**: `.env` (tag-lar), `state/ACTIVE`, `state/PREVIOUS`, `state/history.log`. Hamısı git-dən kənardadır.
- **Baza miqrasiyaları**: green və blue eyni production bazasını paylaşır, ona görə miqrasiyalar **geriyə uyğun**
  olmalıdır (sütun silməzdən əvvəl kodu ondan azad edin, sonra silin). Miqrasiyanı konteyner startında
  (`npm run migrate && node server.js`) və ya ayrıca addımda işlədin.
- **Təhlükəsizlik**: `deploy` istifadəçisinin SSH açarı forced-command ilə yalnız `test/promote/rollback/status`
  işlədə bilir, shell yoxdur. Root açarı heç kimə verilmir. Secrets yalnız tətbiq reposundadır.
- **Resurs**: green və blue eyni anda işləyir (ani rollback üçün). RAM azdırsa `.env`-də `KEEP_PREVIOUS=0`:
  keçiddən sonra köhnə rəng dayandırılır (rollback onda 20-30 saniyə çəkir).

## Fayllar

```
docker-compose.yml          router, app-green, app-blue, app-test, cloudflared, (db, db-test, redis — profil ilə)
router/Caddyfile            host-a görə ayırma + dinamik aktiv rəng
deploy.sh                   up | test | promote | rollback | switch | status | logs
install.sh                  serverin bir dəfəlik hazırlanması, deploy istifadəçisi və SSH açarı
ssh-command.sh              deploy açarının icazə verdiyi yeganə əmrlər
templates/app-deploy.yml    tətbiq reposuna qoyulacaq GitHub Actions workflow
templates/Dockerfile.node   tətbiq üçün nümunə Dockerfile
templates/health-example.js /health nümunəsi
env/*.env.example           production və test mühit dəyişənləri (realları git-də deyil)
```
