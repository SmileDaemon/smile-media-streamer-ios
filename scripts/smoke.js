'use strict';
// Smoke test for the "Build" workflow: installs the simulator build in an iPhone simulator, starts it connected to a
// small stand-in for the PC (this script, on 127.0.0.1:8420), and checks from inside the app's web view that:
//   - the page gets window.android, with platform "ios", and the app's name in the user agent,
//   - the getters answer, calls to the app don't throw, and the end-of-page script ran,
//   - a value sent to the app (saveWake) is still there after a reload, so it went through the app and back,
//   - a download link clicked from a script (like 📦 Repositories' ⬇ Download) reaches the PC with the page's sign-in
//     cookie and the file lands in the Files app (the app's Documents folder) under the name the PC gives. GitHub's
//     simulators can't reach iOS's background transfer service, so there the file comes through the app's own
//     session (the fallback in Sources/Downloads.swift).
// It saves a screenshot, the results and (on a failure) the app's log in build/smoke/. macOS with Xcode only.
//
//   node scripts/build.js --simulator && node scripts/smoke.js [path/to/SmileMediaStreamer.app]
const fs = require('fs'), path = require('path'), http = require('http'), os = require('os');
const { execFile } = require('child_process');

const ROOT = path.join(__dirname, '..');
const APP = path.resolve(process.argv[2] || path.join(ROOT, 'build', 'sim', 'Build', 'Products', 'Debug-iphonesimulator', 'SmileMediaStreamer.app'));
const OUT = path.join(ROOT, 'build', 'smoke');
const BUNDLE = 'local.videobrowser.companion';
const PORT = 8420;
const SERVER = `http://127.0.0.1:${PORT}`;
const WAIT_MS = 180e3;
// part 3's file: the name comes only as filename*=UTF-8''… (like the PC's saved repository files), not from <a download="…">
const FILE_NAME = 'Smoke test é.apk';
const FILE_BODY = 'Smile Media Streamer smoke test download\n';

const sh = (cmd, args) => new Promise((resolve, reject) =>
  execFile(cmd, args, { encoding: 'utf8', maxBuffer: 64 << 20 }, (err, stdout, stderr) =>
    err ? reject(Object.assign(err, { message: `${cmd} ${args.join(' ')}: ${(stderr || err.message).trim()}` })) : resolve(stdout)));
const simctl = (...args) => sh('xcrun', ['simctl', ...args]);
const log = msg => console.log('• ' + msg);
const sleep = ms => new Promise(r => setTimeout(r, ms));
const numbers = s => (s.match(/\d+/g) || []).map(Number);
const newestFirst = (a, b) => { const x = numbers(a), y = numbers(b); for (let i = 0; i < 4; i++) if ((y[i] || 0) !== (x[i] || 0)) return (y[i] || 0) - (x[i] || 0); return 0; };

// ---- the page the app loads: it runs the checks and reports them back ----
const PAGE = `<!doctype html>
<html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Smoke test</title>
<style>body{margin:0;padding:24px;font:17px -apple-system,sans-serif;background:#0f1115;color:#eee}
h1{font-size:22px;color:#bf00ff}li{margin:6px 0}.ok{color:#5c5}.bad{color:#f55}</style></head>
<body><h1>Smile Media Streamer smoke test</h1><p id="phase"></p><ul id="out"><li>Running…</li></ul>
<script>
(() => {
  const A = window.android;
  const WAKE = JSON.stringify({ cards: [{ mac: '02:00:5e:00:53:01', ip: '127.0.0.1' }] });
  const phase = Number(sessionStorage.getItem('smokePhase') || 1);
  const checks = [];
  const check = (name, fn) => {
    let ok = false, detail = '';
    try { const r = fn(); ok = !!r[0]; detail = r[1] == null ? '' : String(r[1]); } catch (e) { detail = 'threw ' + e; }
    checks.push({ name, ok, detail });
  };
  const bool = v => typeof v === 'boolean';
  function first() {
    document.cookie = 'smoke=yes; path=/; max-age=3600'; // stands in for the sign-in cookie; part 3's download must carry it
    check('window.android is there', () => [typeof A === 'object' && A !== null, typeof A]);
    check('window.android is frozen', () => [!!A && Object.isFrozen(A), '']);
    check('info() says iOS and has a version', () => { const s = A.info(), i = JSON.parse(s); return [i.platform === 'ios' && !!i.version && /^(iPhone|iPad)$/.test(i.device), s]; });
    check('info() offers the phone player for cluster videos', () => { const s = A.info(); return [JSON.parse(s).nativeCluster === true, s]; });
    check('the user agent names the app',() => [/SmileVideoViewerIOS\\/\\d/.test(navigator.userAgent), navigator.userAgent]);
    check('the getters answer straight away', () => {
      const v = [A.alertsOn(), A.canWake(), A.systemDark(), A.wakeInfo(), A.alertToken()];
      return [bool(v[0]) && bool(v[1]) && bool(v[2]) && typeof v[3] === 'string' && typeof v[4] === 'string', JSON.stringify(v)];
    });
    check('nothing is saved on a new install', () => [A.wakeInfo() === '' && A.canWake() === false, A.wakeInfo()]);
    check('the end-of-page script ran', () => { const vp = document.querySelector('meta[name=viewport]'); return [/maximum-scale=1/.test(vp.content), vp.content]; });
    check('calls to the app do not throw', () => {
      A.keepScreenOn(true);
      A.setTheme('dark', '#0f1115');
      A.playerState(JSON.stringify({ state: 'paused', title: 'Smoke test', subtitle: '', position: 0, duration: 60000, hasPrev: false, hasNext: false }));
      A.playerState(JSON.stringify({ state: 'paused', kind: 'music', title: 'Smoke song', subtitle: 'Smoke artist', album: 'Smoke album',
        artwork: location.origin + '/api/music/cover/1?1', position: 0, duration: 60000, hasPrev: false, hasNext: true }));
      A.playerState(JSON.stringify({ state: 'closed' }));
      A.keepScreenOn(false);
      return [true, ''];
    });
    check('saveWake shows in the page at once', () => { A.saveWake(WAKE); return [A.canWake() === true && A.wakeInfo() === WAKE, A.wakeInfo()]; });
  }
  function second() {
    check('window.android is there after a reload', () => [typeof A === 'object' && A !== null, typeof A]);
    check('the app kept what saveWake sent', () => [A && A.wakeInfo() === WAKE && A.canWake() === true, A && A.wakeInfo()]);
  }
  window.addEventListener('load', () => setTimeout(async () => {
    phase === 1 ? first() : second();
    document.getElementById('phase').textContent = 'Part ' + phase + ' of 3';
    document.getElementById('out').innerHTML = checks.map(c =>
      '<li class="' + (c.ok ? 'ok' : 'bad') + '">' + (c.ok ? '✓ ' : '✗ ') + c.name.replace(/</g, '&lt;') + '</li>').join('');
    try { await fetch('/smoke', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ phase, checks, ua: navigator.userAgent }) }); } catch (e) {}
    if (phase === 1) { sessionStorage.setItem('smokePhase', '2'); setTimeout(() => location.reload(), 1500); return; }
    // part 3, once the screenshot is taken: a download link clicked from a script, as 📦 Repositories' ⬇ Download does
    let next = 'answered';
    try { await fetch('/smoke/next'); } catch (e) { next = 'failed: ' + e; }
    try { await fetch('/smoke/clicking?next=' + encodeURIComponent(next)); } catch (e) {} // so a failure shows the page got this far
    const a = document.createElement('a');
    a.href = '/smoke/file'; a.download = 'wrong-name.bin';
    document.body.append(a); a.click(); a.remove();
    document.getElementById('phase').textContent = 'Part 3 of 3: a download';
  }, 300));
})();
</script></body></html>`;

// ---- the stand-in for the PC ----
const reports = {};
const pageAgents = [];
const fileRequests = [];
let finished, letGo, fileAsked, clicking = null;
const done = new Promise(r => { finished = r; });
const go = new Promise(r => { letGo = r; });          // part 3 starts once the screenshot is taken
const asked = new Promise(r => { fileAsked = r; });
const server = http.createServer((req, res) => {
  const url = new URL(req.url, SERVER);
  const send = (code, type, body = '') => { res.writeHead(code, { 'Content-Type': type, 'Cache-Control': 'no-store' }); res.end(body); };
  if (req.method === 'GET' && url.pathname === '/api/status') return send(200, 'application/json', JSON.stringify({ version: '0.0.0-smoke' }));
  if (req.method === 'GET' && url.pathname === '/') { pageAgents.push(req.headers['user-agent'] || ''); return send(200, 'text/html; charset=utf-8', PAGE); }
  if (req.method === 'GET' && url.pathname === '/smoke/next') return void go.then(() => send(200, 'text/plain', 'go'));
  if (req.method === 'GET' && url.pathname === '/smoke/clicking') { clicking = url.searchParams.get('next') || '?'; return send(204, 'text/plain'); }
  if (req.method === 'GET' && url.pathname === '/smoke/file') {
    fileRequests.push({ cookie: req.headers.cookie || '', ua: req.headers['user-agent'] || '' });
    fileAsked();
    res.writeHead(200, { 'Content-Type': 'application/octet-stream', 'Content-Length': Buffer.byteLength(FILE_BODY),
      'Content-Disposition': `attachment; filename*=UTF-8''${encodeURIComponent(FILE_NAME)}`, 'Cache-Control': 'private, no-store' });
    return res.end(FILE_BODY);
  }
  if (req.method === 'POST' && url.pathname === '/smoke') {
    let body = '';
    req.setEncoding('utf8');
    req.on('data', c => { body += c; if (body.length > 1e6) req.destroy(); });
    req.on('end', () => {
      send(204, 'text/plain');
      try {
        const r = JSON.parse(body);
        reports[r.phase] = r;
        log(`Part ${r.phase} reported: ${r.checks.filter(c => c.ok).length} of ${r.checks.length} checks passed`);
        if (r.phase === 2) finished();
      } catch (e) { log('A report could not be read: ' + e.message); }
    });
    return;
  }
  send(404, 'text/plain', 'not found');
});

async function pickSimulator() {
  const { devices } = JSON.parse(await simctl('list', 'devices', 'available', '--json'));
  const runtimes = Object.keys(devices).filter(k => /SimRuntime\.iOS-/.test(k)).sort(newestFirst);
  for (const runtime of runtimes) {
    const d = devices[runtime].find(x => /^iPhone/.test(x.name) && x.isAvailable !== false);
    if (d) return { udid: d.udid, name: d.name, runtime };
  }
  // no iPhone made yet: make one on the newest iOS
  const { runtimes: rts } = JSON.parse(await simctl('list', 'runtimes', 'available', '--json'));
  const rt = rts.filter(r => /^iOS/.test(r.name)).sort((a, b) => newestFirst(a.version, b.version))[0];
  const type = rt && (rt.supportedDeviceTypes || []).filter(t => /^iPhone/.test(t.name)).pop();
  if (!rt || !type) throw new Error('No iPhone simulator or iOS runtime is installed (Xcode → Settings → Components).');
  const udid = (await simctl('create', 'Smoke test iPhone', type.identifier, rt.identifier)).trim();
  return { udid, name: type.name, runtime: rt.identifier };
}

// Part 3, checked from here: the file request reached the PC with the cookie, and the file is in the app's Documents folder.
async function checkDownload(udid) {
  const checks = [];
  const check = (name, ok, detail = '') => checks.push({ name, ok: !!ok, detail });
  const reached = await Promise.race([asked.then(() => true), sleep(90e3).then(() => false)]);
  check('a download link clicked from a script reaches the PC', reached, reached ? '' : 'no request for the file within 90 s; ' +
    (clicking ? `the page clicked the link (its wait for part 3 ${clicking})` : 'the page never said it was clicking the link'));
  if (!reached) return { phase: 3, checks };
  const cookie = fileRequests[0].cookie;
  check('the download carries the page\'s sign-in cookie', /(^|;\s*)smoke=yes(;|$)/.test(cookie), cookie || 'no cookie');
  let docs = '', names = [], file = null;
  try { docs = path.join((await simctl('get_app_container', udid, BUNDLE, 'data')).trim(), 'Documents'); } catch (e) { names = [e.message]; }
  for (let t = 0; docs && t < 90 && !file; t++) { // a background download: it lands when iOS hands it back to the app
    try { names = fs.readdirSync(docs); } catch { names = []; }
    file = names.find(n => n.normalize('NFC') === FILE_NAME.normalize('NFC'));
    if (!file) await sleep(1000);
  }
  const body = file ? fs.readFileSync(path.join(docs, file), 'utf8') : null;
  check('the file lands in the Files app under the PC\'s name', file && body === FILE_BODY,
    file ? `${file}: ${JSON.stringify(body)}` : `Documents holds ${JSON.stringify(names)} after 90 s`);
  return { phase: 3, checks };
}

// Saves the log of one process and prints its lines that match, so the workflow's own log shows them.
async function saveLog(udid, proc, file, interesting) {
  try {
    const text = await sh('xcrun', ['simctl', 'spawn', udid, 'log', 'show', '--last', '10m', '--style', 'compact', '--info',
      '--predicate', `process == "${proc}"`]);
    fs.writeFileSync(path.join(OUT, file), text);
    const lines = text.split('\n').filter(l => interesting.test(l));
    log(`${proc}'s log is in build/smoke/${file}${lines.length ? `; the lines that matter (${Math.min(lines.length, 60)} of ${lines.length}):` : ''}`);
    for (const l of lines.slice(-60)) console.log('    ' + l.slice(0, 400));
  } catch (e) { log(`Could not read ${proc}'s log: ` + e.message); }
}

async function collectLogs(udid) {
  await saveLog(udid, 'SmileMediaStreamer', 'app.log', /\[svv\]|smoke\/file|background transfer|nsurlsession|BackgroundSession|Task <[^>]+>\.<\d+> (?:resuming|finished|load failed|summary)|error/i);
  await saveLog(udid, 'nsurlsessiond', 'nsurlsessiond.log', /videobrowser|127\.0\.0\.1:8420|smoke/i);
  const crashes = path.join(os.homedir(), 'Library', 'Logs', 'DiagnosticReports');
  try {
    for (const f of fs.readdirSync(crashes).filter(f => /^SmileMediaStreamer/.test(f))) {
      fs.copyFileSync(path.join(crashes, f), path.join(OUT, f));
      log(`The app crashed: build/smoke/${f}`);
    }
  } catch {}
}

(async () => {
  if (process.platform !== 'darwin') throw new Error('The smoke test needs a Mac with Xcode (it runs in the "Build" workflow on GitHub).');
  if (!fs.existsSync(APP)) throw new Error(`${APP} is missing. Build it first: node scripts/build.js --simulator`);
  fs.rmSync(OUT, { recursive: true, force: true });
  fs.mkdirSync(OUT, { recursive: true });
  await new Promise((resolve, reject) => { server.once('error', reject); server.listen(PORT, '127.0.0.1', resolve); });
  log(`Stand-in PC on ${SERVER}`);

  const sim = await pickSimulator();
  log(`Simulator: ${sim.name} (${sim.runtime.replace(/.*SimRuntime\./, '')})`);
  await simctl('boot', sim.udid).catch(e => { if (!/current state: Booted/i.test(e.message)) throw e; });
  await simctl('bootstatus', sim.udid, '-b');
  await simctl('uninstall', sim.udid, BUNDLE).catch(() => {}); // start from a new install
  await simctl('install', sim.udid, APP);
  // "-server <address>" lands in UserDefaults (the argument domain), as if the address had been typed in on the setup screen
  await simctl('launch', sim.udid, BUNDLE, '-server', SERVER);
  log('App started; waiting for the page');

  const timedOut = await Promise.race([done.then(() => false), sleep(WAIT_MS).then(() => true)]);
  await sleep(1500); // let the page draw the results before the screenshot
  await simctl('io', sim.udid, 'screenshot', path.join(OUT, 'screen.png')).then(() => log('Screenshot: build/smoke/screen.png'), e => log('No screenshot: ' + e.message));
  if (reports[2]) {
    log('Part 3: a download');
    letGo();
    reports[3] = await checkDownload(sim.udid);
    log(`Part 3: ${reports[3].checks.filter(c => c.ok).length} of ${reports[3].checks.length} checks passed`);
    await simctl('io', sim.udid, 'screenshot', path.join(OUT, 'screen-download.png')).then(() => log('Screenshot: build/smoke/screen-download.png'), e => log('No screenshot: ' + e.message));
  }

  const problems = [];
  if (!pageAgents.length) problems.push('The app never loaded the page from the stand-in PC.');
  else if (!pageAgents.some(ua => /SmileVideoViewerIOS\//.test(ua))) problems.push(`The page request's user agent doesn't name the app: ${pageAgents[0]}`);
  for (const phase of [1, 2, 3]) {
    const r = reports[phase];
    if (!r) { problems.push(`Part ${phase} never reported${timedOut ? ` (waited ${WAIT_MS / 1000} s)` : ''}.`); continue; }
    for (const c of r.checks) console.log(`  ${c.ok ? '✓' : '✗'} ${c.name}${c.ok ? '' : `  [${c.detail}]`}`);
    for (const c of r.checks.filter(c => !c.ok)) problems.push(`${c.name}: ${c.detail || 'failed'}`);
  }
  fs.writeFileSync(path.join(OUT, 'results.json'), JSON.stringify({ simulator: sim, pageAgents, clicking, fileRequests, reports, problems }, null, 2));
  if (problems.length) {
    await collectLogs(sim.udid);
    throw new Error('Smoke test failed:\n  - ' + problems.join('\n  - '));
  }
  console.log('\nSmoke test passed.');
})().then(() => { server.close(); process.exit(0); }, e => { console.error('\n' + e.message); server.close(); process.exit(1); });
