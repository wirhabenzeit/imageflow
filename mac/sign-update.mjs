// Signs the ZIP of mac/release.mjs for updates, and writes the file beside it from which the feed is made (`NativeUpdateAsset` in src/update-feed.ts).
//   node mac/sign-update.mjs [FOLDER]    the folder with the ZIP; out/ if not given. Needs SPARKLE_ED_PRIVATE_KEY (mac/update-key.mjs), and .build/mac-release/ImageFlow.app
// A program of its own, so that the key is in no process that runs code of an npm package: it imports only Node and files of this repository that do the same, which
// tests/sign-update.test.ts holds it to. In the release job it has this key alone, after the Apple credentials are gone.
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { readFile, writeFile } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { releaseAssets } from '../scripts/release-app.mjs';
import { signUpdate, takePrivateKey } from './update-key.mjs';

/** What the feed says of the ZIP besides what GitHub does. `info`: Info.plist of the app in it. */
export const describeUpdate = (bytes, info, key) => ({ version: info.CFBundleShortVersionString, build: info.CFBundleVersion, minimumSystemVersion: info.LSMinimumSystemVersion, size: bytes.length,
  sha256: createHash('sha256').update(bytes).digest('hex'), edSignature: signUpdate(bytes, info.SUPublicEDKey, key) });

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  // Before anything is started, which would inherit it.
  const key = takePrivateKey();
  if (process.argv.length > 3) throw new Error('Usage: node mac/sign-update.mjs [FOLDER]');
  const root = fileURLToPath(new URL('../', import.meta.url)), folder = resolve(process.argv[2] ?? join(root, 'out'));
  const { version } = JSON.parse(await readFile(join(root, 'package.json'), 'utf8'));
  const info = JSON.parse(execFileSync('/usr/bin/plutil', ['-convert', 'json', '-o', '-', join(root, '.build/mac-release/ImageFlow.app/Contents/Info.plist')], { encoding: 'utf8' }));
  if (info.CFBundleShortVersionString !== version) throw new Error('The release build is ' + info.CFBundleShortVersionString + ', and package.json says ' + version + '.');
  const [zip, update] = releaseAssets(version, 'native').map((name) => join(folder, name));
  await writeFile(update, JSON.stringify(describeUpdate(await readFile(zip), info, key), null, 2) + '\n');
  console.log('Signed for updates: ' + update);
}
