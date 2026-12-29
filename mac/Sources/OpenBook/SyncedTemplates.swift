import ImageFlowSync
import ImageFlowTemplateCompiler

/// The compiled templates of this device, as the sync of a book takes them (`PicturesWithTemplates`). Neither module knows the other.
extension PrecompiledTemplateBundles: SyncTemplateBundles {}
