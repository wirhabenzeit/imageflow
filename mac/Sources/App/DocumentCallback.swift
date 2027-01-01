import AppKit

/// Answers a question that AppKit asks of a document or of the document controller: with a method of its own, `-(void)document:(id)sender may:(BOOL)result contextInfo:(void *)contextInfo`, which it
/// names by its selector. Nothing for a delegate that is nil or does not have it.
@MainActor
func answerAppKit(_ delegate: Any?, _ selector: Selector?, from sender: AnyObject, _ result: Bool, _ contextInfo: UnsafeMutableRawPointer?) {
    guard let selector, let delegate = delegate as? any NSObjectProtocol, delegate.responds(to: selector), let method = class_getMethodImplementation(object_getClass(delegate), selector) else { return }
    typealias Callback = @convention(c) (AnyObject, Selector, AnyObject, ObjCBool, UnsafeMutableRawPointer?) -> Void
    unsafeBitCast(method, to: Callback.self)(delegate, selector, sender, ObjCBool(result), contextInfo)
}
