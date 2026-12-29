// activation lift|plain : what a frame with `sandbox="allow-scripts"` may do after the app has run an empty script in it (WebEditorPage.lively), told by the frame's own script.
import AppKit
import WebKit

final class Host: NSObject, WKScriptMessageHandler, WKUIDelegate {
    var web: WKWebView!
    let lift: Bool
    init(lift: Bool) { self.lift = lift }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "frame" {
            if lift, !message.frameInfo.isMainFrame { web.evaluateJavaScript("0", in: message.frameInfo, in: .defaultClient) { _ in } }
        } else if let text = message.body as? String {
            print(text)
            if text.hasPrefix("END") { web.evaluateJavaScript("location.href") { href, _ in print("top is at", href ?? "?"); exit(0) } }
        }
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        print("ASKED the app for a new window"); return nil
    }
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        print("ASKED the app for the file panel"); completionHandler(nil)
    }
}

let inner = """
<script>
let n = 0;
const say = (t) => webkit.messageHandlers.log.postMessage(t);
const report = () => {
  const a = navigator.userActivation;
  let opened; try { opened = String(window.open('about:blank')); } catch (e) { opened = e.name; }
  let picker; try { const i = document.createElement('input'); i.type = 'file'; i.showPicker(); picker = 'no error'; } catch (e) { picker = e.name; }
  let top; try { window.top.location = 'about:blank#moved'; top = 'no error'; } catch (e) { top = e.name; }
  const at = n;
  try { document.documentElement.requestFullscreen().then(() => say(at + ' fullscreen: entered'), (e) => say(at + ' fullscreen: ' + e.name)); } catch (e) { say(at + ' fullscreen: ' + e.name); }
  try { navigator.share({ text: 'x' }).then(() => say(at + ' share: done'), (e) => say(at + ' share: ' + e.name)); } catch (e) { say(at + ' share: ' + e.name); }
  say(`${at} active=${a && a.isActive} hasBeenActive=${a && a.hasBeenActive} window.open=${opened} file showPicker=${picker} top.location=${top}`);
  if (++n < 5) setTimeout(report, n === 1 ? 100 : 1500); else setTimeout(() => say('END'), 500);
};
setTimeout(report, 300);
</script>
"""

let host = Host(lift: CommandLine.arguments.dropFirst().first == "lift")
let configuration = WKWebViewConfiguration()
let content = configuration.userContentController
content.addUserScript(WKUserScript(source: "if (parent !== window) webkit.messageHandlers.frame.postMessage(null);", injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
content.add(host, contentWorld: .defaultClient, name: "frame")
content.add(host, name: "log")
let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
host.web = web
web.uiDelegate = host
let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
window.contentView = web
window.orderFront(nil)
let escaped = inner.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
web.loadHTMLString("<!doctype html><iframe sandbox=\"allow-scripts\" srcdoc=\"\(escaped)\"></iframe>", baseURL: URL(string: "https://example.invalid/"))
DispatchQueue.main.asyncAfter(deadline: .now() + 40) { print("TIMEOUT"); exit(1) }
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.run()
