'use strict';
// Puts a release's source.json on the "store" branch, where SideStore and AltStore read it:
//   https://raw.githubusercontent.com/<repo>/store/source.json
// That address stays the same from one release to the next. It doesn't follow GitHub's Latest release, which
// skips pre-releases, and every version below 1.0 is one. The branch holds only source.json: each release adds a
// commit on top, through GitHub's API, so no git checkout is involved and nothing else in the repository changes.
//
//   GH_TOKEN=<a token that can write to the repository> node scripts/publish-source.js dist/source.json
//
// It refuses a source for an older version than the one already there, so a stray run can't take people back.
const fs = require('fs');

const BRANCH = 'store';
const [file] = process.argv.slice(2);
const fail = msg => { console.error(msg); process.exit(1); };
if (!file || !fs.existsSync(file)) fail('Usage: GH_TOKEN=<token> node scripts/publish-source.js <source.json>');
const token = process.env.GH_TOKEN;
if (!token) fail('GH_TOKEN is missing.');
const repo = process.env.GITHUB_REPOSITORY || 'SmileDaemon/smile-media-streamer-ios';
const api = (process.env.GITHUB_API_URL || 'https://api.github.com').replace(/\/+$/, '');

const text = fs.readFileSync(file, 'utf8');
const versionOf = t => { try { const a = JSON.parse(t).apps[0]; return /^\d+\.\d+(\.\d+)?$/.test(a.version) && String(a.downloadURL).startsWith(`https://github.com/${repo}/releases/download/`) ? a.version : ''; } catch { return ''; } }; // only this repository's own releases
const version = versionOf(text);
if (!version) fail(`${file} doesn't look like the app's SideStore / AltStore source.`);
const older = (a, b) => { const x = a.split('.').map(Number), y = b.split('.').map(Number); for (let i = 0; i < 3; i++) if ((x[i] || 0) !== (y[i] || 0)) return (x[i] || 0) < (y[i] || 0); return false; };

async function gh(method, route, body, missingIsNull) {
  const r = await fetch(`${api}/repos/${repo}/${route}`, {
    method,
    headers: { Authorization: `Bearer ${token}`, Accept: 'application/vnd.github+json', 'X-GitHub-Api-Version': '2022-11-28', 'User-Agent': 'smile-media-streamer-ios-release', ...(body ? { 'Content-Type': 'application/json' } : {}) },
    body: body ? JSON.stringify(body) : undefined,
  });
  if (missingIsNull && r.status === 404) return null;
  const j = await r.json().catch(() => ({}));
  if (!r.ok) fail(`GitHub answered ${r.status} to ${method} ${route}: ${j.message || 'no message'}`);
  return j;
}

(async () => {
  const ref = await gh('GET', `git/ref/heads/${BRANCH}`, null, true);
  const parent = ref ? ref.object.sha : null;
  if (parent) {
    const now = await gh('GET', `contents/source.json?ref=${BRANCH}`, null, true);
    const was = now && now.content ? versionOf(Buffer.from(now.content, 'base64').toString('utf8')) : '';
    if (was && older(version, was)) fail(`The ${BRANCH} branch already has ${was}; this source is for ${version}, an older version. Nothing changed.`);
  }
  const blob = await gh('POST', 'git/blobs', { content: Buffer.from(text).toString('base64'), encoding: 'base64' });
  const tree = await gh('POST', 'git/trees', { tree: [{ path: 'source.json', mode: '100644', type: 'blob', sha: blob.sha }] });
  const commit = await gh('POST', 'git/commits', { message: `SideStore / AltStore source for ${version}`, tree: tree.sha, parents: parent ? [parent] : [] });
  // not forced: if the branch moved while this ran, GitHub refuses, and nothing is lost
  if (parent) await gh('PATCH', `git/refs/heads/${BRANCH}`, { sha: commit.sha, force: false });
  else await gh('POST', 'git/refs', { ref: `refs/heads/${BRANCH}`, sha: commit.sha });
  console.log(`The source for ${version} is on the ${BRANCH} branch: https://raw.githubusercontent.com/${repo}/${BRANCH}/source.json`);
})().catch(e => fail(`Couldn't reach GitHub: ${e && e.message || e}`));
