// What a bundle says of itself in its Info.plist: which app it is, its version, the key of its updates, and which documents are its own. For mac/bundle.sh, after which nothing of it is Xcode's.
//   node mac/identity.mjs CONTENTS development|release
// A development build stays an app of its own (ch.wirhabenzeit.imageflow.native), which imports the document types and ranks behind their owner. A release build is
// ImageFlow: the ID, types, icons, copyright and category of the Electron app that it replaces (scripts/mac-identity.mjs).
import { execFileSync } from 'node:child_process';
import { copyFile, mkdir, readFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { bundleIcons, bundleId, category, copyright, documentTypes, documentTypeDeclarations, iconFiles } from '../scripts/mac-identity.mjs';
import { updatePublicKey } from './update-key.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
export const developmentId = bundleId + '.native';
/** Chromium's five helpers, by the ID of their app. */
export const helperSuffixes = ['', ' (GPU)', ' (Renderer)', ' (Plugin)', ' (Alerts)'];
export const helperId = (app, suffix) => app + '.helper' + suffix.replace(/[^a-zA-Z]/g, '');

/**
 * CFBundleVersion of a release, from its version alone, so it is the same wherever it is built: `major.minor.(patch × 1000 + n)`, where n is N of `-beta.N`, 999 of a final
 * version and 0 of any other prerelease, which is never published. It grows with every published version, and is above what the Electron releases have (their version).
 */
export function buildNumber(version) {
  const [, major, minor, patch, pre] = /^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?$/.exec(version) ?? [];
  if (major === undefined) throw new Error('No version of a release: ' + version);
  const beta = /^beta\.(\d+)$/.exec(pre ?? '')?.[1];
  if (Number(beta) >= 999) throw new Error('The build number has no room for ' + version);
  return [major, minor, Number(patch) * 1000 + (pre === undefined ? 999 : Number(beta ?? 0))].join('.');
}

export function identity(configuration, version) {
  if (configuration === 'development') return { CFBundleIdentifier: developmentId, CFBundleShortVersionString: version, CFBundleVersion: '1' };
  if (configuration !== 'release') throw new Error('Choose development or release, not ' + configuration);
  return {
    CFBundleIdentifier: bundleId, CFBundleShortVersionString: version, CFBundleVersion: buildNumber(version),
    NSHumanReadableCopyright: copyright, LSApplicationCategoryType: category, ...bundleIcons,
    CFBundleDocumentTypes: documentTypes.map((type) => type.CFBundleTypeRole === 'Editor' ? { ...type, NSDocumentClass: 'BookDocument' } : type),
    UTExportedTypeDeclarations: documentTypeDeclarations,
    UTImportedTypeDeclarations: undefined,
  };
}

/** Sets these keys of a property list, and removes those that are undefined. */
export function setKeys(plist, values) {
  const now = JSON.parse(execFileSync('plutil', ['-convert', 'json', '-o', '-', plist], { encoding: 'utf8' }));
  const next = JSON.stringify({ ...now, ...values });
  execFileSync('plutil', ['-convert', 'xml1', '-o', plist, '-'], { input: next });
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [contents, configuration] = process.argv.slice(2);
  const { version } = JSON.parse(await readFile(join(root, 'package.json'), 'utf8')), values = identity(configuration, version);
  setKeys(join(contents, 'Info.plist'), { ...values, SUPublicEDKey: updatePublicKey(configuration) });
  for (const suffix of helperSuffixes) {
    setKeys(join(contents, 'Frameworks/ImageFlow Helper' + suffix + '.app/Contents/Info.plist'),
      { CFBundleIdentifier: helperId(values.CFBundleIdentifier, suffix), CFBundleShortVersionString: version, CFBundleVersion: values.CFBundleVersion });
  }
  if (configuration === 'release') {
    await mkdir(join(contents, 'Resources'), { recursive: true });
    for (const file of iconFiles) await copyFile(join(root, 'resources', file), join(contents, 'Resources', file));
  }
}
