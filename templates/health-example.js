// Minimal health endpoint the app must expose (Express example).
// GET /health -> 200 {"ok":true,"color":"green","sha":"abc1234"}
// Return non-200 only when the app really cannot serve traffic (e.g. DB unreachable at boot).
export function registerHealth(app) {
  app.get('/health', (req, res) => {
    res.json({ ok: true, color: process.env.DEPLOY_COLOR || 'local', sha: process.env.GIT_SHA || 'dev', uptime: Math.round(process.uptime()) });
  });
}
