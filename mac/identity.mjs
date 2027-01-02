// What a bundle has to say of itself in its Info.plist: which app it is, its version, and which documents are its own. The project says it (mac/Info.plist and mac/Config); this is what
// the signing and the checks hold an app to, and tests/mac-project.test.ts the project. It writes nothing into a build.
// A development build stays an app of its own (ch.wirhabenzeit.imageflow.native), which imports the document types and ranks behind their owner. All else is as in a release, which is
// ImageFlow: the ID, types, icons, copyright and category of the Electron app that it replaces.
import { execFileSync } from 'node:child_process';

// What macOS knows ImageFlow by. The Electron app had the same, whose place a release build takes: with another
// ID or other types it would be another app, without the user's settings and documents.
export const bundleId = 'ch.wirhabenzeit.imageflow';
const category = 'public.app-category.photography';
// The copyright holder as LICENSE names it.
export const copyright = '© 2026 the ImageFlow authors';
// macOS 26 and later show the layered Icon Composer icon from Assets.car; earlier versions use ImageFlow.icns.
const bundleIcons = { CFBundleIconFile: 'ImageFlow.icns', CFBundleIconName: 'ImageFlow' };
/** The files in resources/ that these names stand for. */
export const iconFiles = ['ImageFlow.icns', 'ImageFlowBook.icns', 'ImageFlowTemplate.icns', 'Assets.car'];

const documentTypeDeclarations = [{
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
const documentTypes = [{
  CFBundleTypeName: 'ImageFlow Book', CFBundleTypeRole: 'Editor', NSDocumentClass: 'BookDocument',
  LSItemContentTypes: ['ch.wirhabenzeit.imageflow.book'], LSTypeIsPackage: true,
  CFBundleTypeIconFile: 'ImageFlowBook.icns',
}, {
  // Opening a template file imports it into the template library.
  CFBundleTypeName: 'ImageFlow Template', CFBundleTypeRole: 'Viewer',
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

/** The extensions for the Finder and Quick Look: the covers of books, and their pages. Each is the name of the target, of its program and of its module. */
export const extensions = [
  { name: 'ImageFlowThumbnail', suffix: '.thumbnail', entitlements: 'thumbnail-extension', point: 'com.apple.quicklook.thumbnail', principal: 'ThumbnailProvider' },
  { name: 'ImageFlowPreview', suffix: '.preview', entitlements: 'preview-extension', point: 'com.apple.quicklook.preview', principal: 'PreviewProvider' },
].map((one) => ({ ...one, path: `PlugIns/${one.name}.appex` }));
/** macOS takes an extension only if its ID begins with that of its app. */
export const extensionId = (app, { suffix }) => app + suffix;

export function identity(configuration, version) {
  const isRelease = configuration === 'release';
  if (!isRelease && configuration !== 'development') throw new Error('Choose development or release, not ' + configuration);
  return {
    CFBundleIdentifier: isRelease ? bundleId : developmentId, CFBundleShortVersionString: version, CFBundleVersion: isRelease ? buildNumber(version) : '1',
    NSHumanReadableCopyright: copyright, LSApplicationCategoryType: category, ...bundleIcons,
    // A development build only imports the types and ranks behind their owner: else a build of a checkout could be what a book opens in from the Finder.
    CFBundleDocumentTypes: documentTypes.map((type) => ({ ...type, LSHandlerRank: isRelease ? 'Owner' : 'Alternate' })),
    UTExportedTypeDeclarations: isRelease ? documentTypeDeclarations : undefined,
    UTImportedTypeDeclarations: isRelease ? undefined : documentTypeDeclarations,
  };
}

const readPlist = (plist) => JSON.parse(execFileSync('plutil', ['-convert', 'json', '-o', '-', plist], { encoding: 'utf8' }));
const writePlist = (plist, values) => execFileSync('plutil', ['-convert', 'xml1', '-o', plist, '-'], { input: JSON.stringify(values) });
/** Sets these keys of a property list, and removes those that are undefined. */
export const setKeys = (plist, values) => writePlist(plist, { ...readPlist(plist), ...values });
