// What macOS knows ImageFlow by, for the Electron app (package-mac.mjs) and for a release build of the native one (mac/identity.mjs), which takes its place: with another
// ID or other types it would be another app, without the user's settings and documents.
export const bundleId = 'ch.wirhabenzeit.imageflow';
export const category = 'public.app-category.photography';
// The copyright holder as LICENSE names it; the About panel (desktop/main.ts) shows the same line.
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
