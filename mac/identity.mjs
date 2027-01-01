// What a bundle says of itself in its Info.plist: which app it is, its version, the key of its updates, and which documents are its own. For mac/bundle.sh, after Xcode has made the
// property lists of the app and its extension: their ID and versions are build settings (mac/Config), which this holds to what they have to be. It writes what Xcode has not.
//   node mac/identity.mjs CONTENTS development|release
// A development build stays an app of its own (ch.wirhabenzeit.imageflow.native), which imports the document types and ranks behind their owner; it has the app's icon,
// so that the Dock and what macOS asks about it show which app it is. A release build is
// ImageFlow: the ID, types, icons, copyright and category of the Electron app that it replaces.
import { execFileSync } from 'node:child_process';
import { copyFile, mkdir, readFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { updatePublicKey } from './update-key.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));

// What macOS knows ImageFlow by. The Electron app had the same, whose place a release build takes: with another
// ID or other types it would be another app, without the user's settings and documents.
export const bundleId = 'ch.wirhabenzeit.imageflow';
export const category = 'public.app-category.photography';
// The copyright holder as LICENSE names it.
export const copyright = '© 2026 the ImageFlow authors';
// macOS 26 and later show the layered Icon Composer icon from Assets.car; earlier versions use ImageFlow.icns.
export const bundleIcons = { CFBundleIconFile: 'ImageFlow.icns', CFBundleIconName: 'ImageFlow' };
/** The files in resources/ that these names stand for. */
export const iconFiles = ['ImageFlow.icns', 'ImageFlowBook.icns', 'ImageFlowTemplate.icns', 'Assets.car'];

export const documentTypeDeclarations = [{
  UTTypeIdentifier: 'ch.wirhabenzeit.imageflow.book',
  UTTypeDescription: 'ImageFlow Book',
  UTTypeConformsTo: ['com.apple.package'],
  UTTypeTagSpecification: { 'public.filename-extension': ['imageflow'] },
}, {
  UTTypeIdentifier: 'ch.wirhabenzeit.imageflow.template',
  UTTypeDescription: 'ImageFlow Template',
  UTTypeConformsTo: ['public.zip-archive', 'public.data'],
  UTTypeTagSpecification: { 'public.filename-extension': ['imageflow-template'] },
}];
export const documentTypes = [{
  CFBundleTypeName: 'ImageFlow Book', CFBundleTypeRole: 'Editor', LSHandlerRank: 'Owner',
  LSItemContentTypes: ['ch.wirhabenzeit.imageflow.book'], LSTypeIsPackage: true,
  CFBundleTypeIconFile: 'ImageFlowBook.icns',
}, {
  // Opening a template file imports it into the template library.
  CFBundleTypeName: 'ImageFlow Template', CFBundleTypeRole: 'Viewer', LSHandlerRank: 'Owner',
  LSItemContentTypes: ['ch.wirhabenzeit.imageflow.template'], CFBundleTypeIconFile: 'ImageFlowTemplate.icns',
}];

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
  const built = readPlist(plist);
  for (const key of builtKeys) {
    if (built[key] !== values[key]) throw new Error(`${plist} has the ${key} ${built[key]}, and it has to be ${values[key]} (mac/Config; node scripts/generate-version.mjs)`);
  }
}

const readPlist = (plist) => JSON.parse(execFileSync('plutil', ['-convert', 'json', '-o', '-', plist], { encoding: 'utf8' }));
const writePlist = (plist, values) => execFileSync('plutil', ['-convert', 'xml1', '-o', plist, '-'], { input: JSON.stringify(values) });
/** Sets these keys of a property list, and removes those that are undefined. */
export const setKeys = (plist, values) => writePlist(plist, { ...readPlist(plist), ...values });

/** All that the app of one of Chromium's helpers says of itself. Xcode makes no property list for them: each has the one program that the project builds (mac/bundle.sh). `app`: that of the app. */
export function helperInfo(app, suffix) {
  const name = 'ImageFlow Helper' + suffix;
  return { CFBundleIdentifier: helperId(app.CFBundleIdentifier, suffix), CFBundleShortVersionString: app.CFBundleShortVersionString, CFBundleVersion: app.CFBundleVersion, CFBundleExecutable: name,
    CFBundleName: name, CFBundlePackageType: 'APPL', LSMinimumSystemVersion: app.LSMinimumSystemVersion, LSUIElement: true, NSHighResolutionCapable: true };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [contents, configuration] = process.argv.slice(2);
  const { version } = JSON.parse(await readFile(join(root, 'package.json'), 'utf8')), values = identity(configuration, version);
  const info = join(contents, 'Info.plist'), about = join(contents, thumbnailExtension, 'Contents/Info.plist');
  verifyBuilt(info, values);
  verifyBuilt(about, { ...values, CFBundleIdentifier: thumbnailExtensionId(values.CFBundleIdentifier) });
  const added = Object.fromEntries(Object.entries(values).filter(([key]) => !builtKeys.includes(key)));
  setKeys(info, { ...added, SUPublicEDKey: updatePublicKey(configuration) });
  const app = readPlist(info);
  for (const suffix of helperSuffixes) writePlist(join(contents, 'Frameworks/ImageFlow Helper' + suffix + '.app/Contents/Info.plist'), helperInfo(app, suffix));
  await mkdir(join(contents, 'Resources'), { recursive: true });
  for (const file of iconFiles) await copyFile(join(root, 'resources', file), join(contents, 'Resources', file));
}
