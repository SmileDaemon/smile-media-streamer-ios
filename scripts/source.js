'use strict';
// Writes what a GitHub release of the app needs, next to the .ipa:
//   source.json        a SideStore / AltStore source. People add
//                      https://raw.githubusercontent.com/<repo>/store/source.json once and get every update there
//                      (scripts/publish-source.js puts it on that branch after the release is out).
//   release-notes.md   the release's text: the version's section of CHANGES.md and how to install.
//
//   BUILD_NUMBER=<the .ipa's build number> node scripts/source.js dist/SmileMediaStreamer.ipa dist
//
// AltStore refuses an app whose permissions differ from its source, so the privacy texts are read from Info.plist.
// The app has no entitlements of its own (the signing tool adds the team's).
const fs = require('fs'), path = require('path'), crypto = require('crypto');

const ROOT = path.join(__dirname, '..');
const [ipa, outDir] = process.argv.slice(2);
const fail = msg => { console.error(msg); process.exit(1); };
if (!ipa || !outDir) fail('Usage: BUILD_NUMBER=<n> node scripts/source.js <the .ipa> <folder for source.json>');
if (!fs.existsSync(ipa)) fail(`${ipa} is missing.`);
const build = String(parseInt(process.env.BUILD_NUMBER, 10) || '');
if (!build) fail('BUILD_NUMBER must be the build number the .ipa was made with.');

const repo = process.env.GITHUB_REPOSITORY || 'SmileDaemon/smile-media-streamer-ios';
const version = fs.readFileSync(path.join(ROOT, 'VERSION'), 'utf8').trim();
const tag = `v${version}`;
const site = `https://github.com/${repo}`;
const raw = `https://raw.githubusercontent.com/${repo}/main`;
const sourceURL = `https://raw.githubusercontent.com/${repo}/store/source.json`; // not releases/latest: versions below 1.0 are pre-releases
const downloadURL = `${site}/releases/download/${tag}/SmileMediaStreamer.ipa`;
const data = fs.readFileSync(ipa);
const size = data.length;
const sha256 = crypto.createHash('sha256').update(data).digest('hex');
const date = new Date().toISOString().slice(0, 10);

// ---- the privacy texts the app shows (NS…UsageDescription in Info.plist) ----
const plist = fs.readFileSync(path.join(ROOT, 'Info.plist'), 'utf8');
const unxml = s => s.replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&apos;/g, "'").replace(/&amp;/g, '&');
const privacy = {};
for (const m of plist.matchAll(/<key>(NS\w+UsageDescription)<\/key>\s*<string>([\s\S]*?)<\/string>/g)) privacy[m[1]] = unxml(m[2]);
if (!Object.keys(privacy).length) fail('No NS…UsageDescription keys found in Info.plist.');
const minOS = (fs.readFileSync(path.join(ROOT, 'project.yml'), 'utf8').match(/iOS:\s*"?([\d.]+)"?/) || [])[1] || '16.0';

// ---- what's new: this version's section of CHANGES.md ----
const changes = fs.readFileSync(path.join(ROOT, 'CHANGES.md'), 'utf8');
const section = changes.split(/^## /m).find(s => s.split('\n')[0].trim() === version);
if (!section) fail(`CHANGES.md has no "## ${version}" section. Add one before releasing.`);
const whatsNew = section.split('\n').slice(1).join('\n').trim();

const description = 'Watch the video library on your PC from your iPhone or iPad. Smile Media Streamer runs on the PC; '
  + 'this app connects to it at home or, through Tailscale, from anywhere. It adds what a phone needs: swipe back, '
  + 'lock-screen and headphone controls, AirPlay, picture-in-picture, downloads to the Files app, new-episode alerts '
  + 'and waking the PC from its sleep.\n\nYou need Smile Media Streamer on a PC: https://github.com/SmileDaemon/smile-media-streamer';

const versionEntry = { version, buildVersion: build, date, localizedDescription: whatsNew, downloadURL, size, sha256, minOSVersion: minOS };
const source = {
  name: 'Smile Media Streamer',
  identifier: 'local.videobrowser.companion.source',
  subtitle: 'Your PC\'s video library on iPhone and iPad.',
  description,
  iconURL: `${raw}/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png`,
  website: site,
  tintColor: '#BF00FF',
  apps: [{
    name: 'Smile Media Streamer',
    bundleIdentifier: 'local.videobrowser.companion',
    developerName: 'SmileDaemon',
    subtitle: 'Your PC\'s video library, on your phone.',
    localizedDescription: description,
    iconURL: `${raw}/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png`,
    tintColor: '#BF00FF',
    category: 'entertainment',
    screenshots: [],
    versions: [versionEntry],
    appPermissions: { entitlements: [], privacy },
    // the older form of the same thing, for SideStore and AltStore versions that don't read "versions" yet
    version, versionDate: date, versionDescription: whatsNew, downloadURL, size,
  }],
  news: [],
};

const notes = `## What's new

${whatsNew}

## Installing

- **SideStore or AltStore:** add this source once, then install Smile Media Streamer from it. New versions show up there.
  \`${sourceURL}\`

  Added the old address, ending in releases/latest/download/source.json? It stopped working: remove that source, then add this one. The app stays installed.
- **Sideloadly, or "+" in SideStore or AltStore:** download \`SmileMediaStreamer.ipa\` below.

It needs iOS ${minOS} or newer and a PC running [Smile Media Streamer](https://github.com/SmileDaemon/smile-media-streamer). On iOS 16 and newer, turn on Settings → Privacy & Security → Developer Mode once. More in the [README](${site}#installing-it).
`;

fs.mkdirSync(outDir, { recursive: true });
fs.writeFileSync(path.join(outDir, 'source.json'), JSON.stringify(source, null, 2) + '\n');
fs.writeFileSync(path.join(outDir, 'release-notes.md'), notes);
console.log(`source.json and release-notes.md for ${tag} (build ${build}, ${(size / 1e6).toFixed(2)} MB) are in ${outDir}`);
