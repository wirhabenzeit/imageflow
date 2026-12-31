// What a bundle says of itself in its Info.plist: which app it is, its version, the key of its updates, and which documents are its own. For mac/bundle.sh, after Xcode has made the
// property lists of the app and its extension: their ID and versions are build settings (mac/Config), which this holds to what they have to be. It writes what Xcode has not.
//   node mac/identity.mjs CONTENTS development|release
// A development build stays an app of its own (ch.wirhabenzeit.imageflow.native), which imports the document types and ranks behind their owner; it has the app's icon,
// so that the Dock and what macOS asks about it show which app it is. A release build is
// ImageFlow: the ID, types, icons, copyright and category of the Electron app that it replaces (scripts/mac-identity.mjs).
import { execFileSync } from 'node:child_process';
import { copyFile, mkdir, readFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { buildNumber, bundleIcons, bundleId, category, copyright, documentTypes, documentTypeDeclarations, iconFiles } from '../scripts/mac-identity.mjs';
import { updatePublicKey } from './update-key.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
export { buildNumber };
export const developmentId = bundleId + '.native';
/** Chromium's five helpers, by the ID of their app. */
export const helperSuffixes = ['', ' (GPU)', ' (Renderer)', ' (Plugin)', ' (Alerts)'];
export const helperId = (app, suffix) => app + '.helper' + suffix.replace(/[^a-zA-Z]/g, '');

/** The extension that draws the covers of books for the Finder. macOS takes one only if its ID begins with that of its app. */
export const thumbnailExtensionId = (app) => app + '.thumbnail';
export const thumbnailExtension = 'PlugIns/ImageFlowThumbnail.appex';

// Books are documents of the app.
const documents = documentTypes.map((type) => type.CFBundleTypeRole === 'Editor' ? { ...type, NSDocumentClass: 'BookDocument' } : type);
// A development build only imports the types and ranks behind their owner: else a build of a checkout could be what a book opens in from the Finder.
const importedDocuments = documents.map(({ CFBundleTypeIconFile, ...type }) => ({ ...type, LSHandlerRank: 'Alternate' }));

export function identity(configuration, version) {
  if (configuration === 'development') {
    return { CFBundleIdentifier: developmentId, CFBundleShortVersionString: version, CFBundleVersion: '1', ...bundleIcons,
      CFBundleDocumentTypes: importedDocuments, UTImportedTypeDeclarations: documentTypeDeclarations, UTExportedTypeDeclarations: undefined };
  }
  if (configuration !== 'release') throw new Error('Choose development or release, not ' + configuration);
  return {
    CFBundleIdentifier: bundleId, CFBundleShortVersionString: version, CFBundleVersion: buildNumber(version),
    NSHumanReadableCopyright: copyright, LSApplicationCategoryType: category, ...bundleIcons,
    CFBundleDocumentTypes: documents,
    UTExportedTypeDeclarations: documentTypeDeclarations,
    UTImportedTypeDeclarations: undefined,
  };
}

/** What Xcode writes from its build settings. */
export const builtKeys = ['CFBundleIdentifier', 'CFBundleShortVersionString', 'CFBundleVersion'];
/** Throws unless the property list that Xcode made has these. */
export function verifyBuilt(plist, values) {
  const built = JSON.parse(execFileSync('plutil', ['-convert', 'json', '-o', '-', plist], { encoding: 'utf8' }));
  for (const key of builtKeys) {
    if (built[key] !== values[key]) throw new Error(`${plist} has the ${key} ${built[key]}, and it has to be ${values[key]} (mac/Config; node scripts/generate-version.mjs)`);
  }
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
  const info = join(contents, 'Info.plist'), about = join(contents, thumbnailExtension, 'Contents/Info.plist');
  verifyBuilt(info, values);
  verifyBuilt(about, { ...values, CFBundleIdentifier: thumbnailExtensionId(values.CFBundleIdentifier) });
  const added = Object.fromEntries(Object.entries(values).filter(([key]) => !builtKeys.includes(key)));
  setKeys(info, { ...added, SUPublicEDKey: updatePublicKey(configuration) });
  // Xcode makes no property list for the helpers: mac/bundle.sh does, without these.
  for (const suffix of helperSuffixes) {
    setKeys(join(contents, 'Frameworks/ImageFlow Helper' + suffix + '.app/Contents/Info.plist'),
      { CFBundleIdentifier: helperId(values.CFBundleIdentifier, suffix), CFBundleShortVersionString: version, CFBundleVersion: values.CFBundleVersion });
  }
  await mkdir(join(contents, 'Resources'), { recursive: true });
  for (const file of iconFiles) await copyFile(join(root, 'resources', file), join(contents, 'Resources', file));
}
