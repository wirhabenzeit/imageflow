import ImageFlowSync
import ImageFlowTemplateCompiler

/// The compiled templates of this device, passed to `SyncEngine` and `BookDownload` as `SyncTemplateBundles`. Neither module knows the other.
extension PrecompiledTemplateBundles: SyncTemplateBundles {}
