'use strict';
// Builds Smile Media Streamer for iPhone and iPad. It needs a Mac with Xcode and XcodeGen (brew install xcodegen).
// Without a Mac, the "Build" GitHub workflow (.github/workflows/build.yml) runs this script on GitHub's Mac machines.
//
//   node scripts/build.js              an unsigned dist/SmileMediaStreamer.ipa. SideStore, AltStore or Sideloadly sign
//                                      it with your Apple ID when they install it.
//   node scripts/build.js --simulator  a Debug build for the iPhone simulator (build/sim/…), for scripts/smoke.js.
//   node scripts/build.js --project    only makes SmileMediaStreamer.xcodeproj, to open in Xcode
//                                      (choose your team under Signing & Capabilities, then Run).
//
// The version comes from the VERSION file. The build number counts up with every build, whatever the version;
// BUILD_NUMBER overrides it (the workflow passes GitHub's run number).
const fs = require('fs'), path = require('path'), os = require('os');
const { execFileSync } = require('child_process');

const ROOT = path.join(__dirname, '..');
const BUILD = path.join(ROOT, 'build');
const DEST = path.join(ROOT, 'dist');
const NAME = 'SmileMediaStreamer';
const PROJECT = path.join(ROOT, `${NAME}.xcodeproj`);

const fail = msg => { console.error('\n' + msg); process.exit(1); };
const log = msg => console.log('• ' + msg);
const tail = s => s.split('\n').slice(-80).join('\n'); // xcodebuild says a lot; the error is at the end
function run(cmd, args, opts = {}) {
  try { return execFileSync(cmd, args, { stdio: ['ignore', 'pipe', 'pipe'], encoding: 'utf8', maxBuffer: 512 * 1024 * 1024, ...opts }); }
  catch (e) { fail(`${cmd} failed:\n${tail((e.stdout || '') + (e.stderr || '')) || e.message}`); }
}
const has = cmd => { try { execFileSync('which', [cmd], { stdio: 'ignore' }); return true; } catch { return false; } };

if (process.platform !== 'darwin') fail('The iOS app can only be built on a Mac (it needs Xcode). Without one, run the "Build" workflow on GitHub: see README.md.');
if (!has('xcodebuild')) fail('Xcode is not installed (xcodebuild was not found).');
if (!has('xcodegen')) fail('XcodeGen is not installed. Install it with: brew install xcodegen');

// ---- version: VERSION, plus a build number ----
const version = fs.readFileSync(path.join(ROOT, 'VERSION'), 'utf8').trim();
if (!/^\d+\.\d+(\.\d+)?$/.test(version)) fail(`VERSION should hold a version like 0.1.1, not "${version}".`);
let build = parseInt(process.env.BUILD_NUMBER, 10) || 0;
if (!build) {
  build = 2; // the 1.0.0 release was build 2: a build number never goes back to 1
  try { const prev = JSON.parse(fs.readFileSync(path.join(DEST, 'version.json'), 'utf8')); build = Math.max(build, (prev.build || 1) + 1); } catch {}
}
log(`Smile Media Streamer for iOS ${version} (build ${build})`);

// ---- 1. the Xcode project, from project.yml ----
log('Making the Xcode project');
run('xcodegen', ['generate', '--spec', path.join(ROOT, 'project.yml'), '--project', ROOT], { cwd: ROOT });
if (process.argv.includes('--project')) {
  console.log(`\nDone: open ${NAME}.xcodeproj in Xcode, choose your team under Signing & Capabilities, then Run.`);
  process.exit(0);
}
const versionSettings = [`MARKETING_VERSION=${version}`, `CURRENT_PROJECT_VERSION=${build}`];
const unsigned = ['CODE_SIGNING_ALLOWED=NO', 'CODE_SIGNING_REQUIRED=NO', 'CODE_SIGN_IDENTITY='];

// ---- simulator build (for the smoke test) ----
if (process.argv.includes('--simulator')) {
  log('Compiling for the simulator (xcodebuild, a few minutes)');
  const sim = path.join(BUILD, 'sim');
  fs.rmSync(sim, { recursive: true, force: true });
  run('xcodebuild', ['-quiet', '-project', PROJECT, '-scheme', NAME, '-configuration', 'Debug',
    '-sdk', 'iphonesimulator', '-destination', 'generic/platform=iOS Simulator', '-derivedDataPath', sim,
    ...versionSettings, ...unsigned, 'build']);
  const app = path.join(sim, 'Build', 'Products', 'Debug-iphonesimulator', `${NAME}.app`);
  if (!fs.existsSync(app)) fail(`xcodebuild finished, but ${app} is missing.`);
  console.log(`\nDone: ${path.relative(ROOT, app)}. Test it with: node scripts/smoke.js`);
  process.exit(0);
}

// ---- 2. compile for iPhones and iPads, unsigned ----
log('Compiling (xcodebuild, a few minutes)');
const device = path.join(BUILD, 'device');
fs.rmSync(device, { recursive: true, force: true });
run('xcodebuild', ['-quiet', '-project', PROJECT, '-scheme', NAME, '-configuration', 'Release',
  '-sdk', 'iphoneos', '-destination', 'generic/platform=iOS', '-derivedDataPath', device,
  ...versionSettings, ...unsigned, 'build']);
const app = path.join(device, 'Build', 'Products', 'Release-iphoneos', `${NAME}.app`);
if (!fs.existsSync(app)) fail(`xcodebuild finished, but ${app} is missing.`);

// ---- 3. package: an .ipa is a zip with the app in Payload/ ----
log('Packaging the .ipa');
const stage = fs.mkdtempSync(path.join(os.tmpdir(), 'svv-ipa-'));
fs.mkdirSync(path.join(stage, 'Payload'));
run('ditto', [app, path.join(stage, 'Payload', `${NAME}.app`)]);
fs.mkdirSync(DEST, { recursive: true });
const ipa = path.join(DEST, `${NAME}.ipa`);
fs.rmSync(ipa, { force: true });
run('ditto', ['-c', '-k', '--sequesterRsrc', '--keepParent', path.join(stage, 'Payload'), ipa]);
fs.rmSync(stage, { recursive: true, force: true });
fs.rmSync(device, { recursive: true, force: true });

const size = fs.statSync(ipa).size;
fs.writeFileSync(path.join(DEST, 'version.json'), JSON.stringify({ version, build, file: `${NAME}.ipa`, size,
  built: new Date().toISOString() }, null, 2));
console.log(`\nDone: dist/${NAME}.ipa (${(size / 1e6).toFixed(2)} MB). Install it with SideStore, AltStore or Sideloadly (see README.md).`);
