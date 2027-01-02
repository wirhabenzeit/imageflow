#if !IMAGEFLOW_RELEASE
import Foundation
import ImageFlowBookPages
import ImageFlowOpenBook

/// What a check changes of the pages of a book (mac/checks): they come without their security policies, and with its own script for their workers, so that only the app's own filter is left to
/// refuse something.
public enum TestPages {
    /// `probe`: the file with the script.
    public static func changing(probe: String) -> PageAnswerFilter {
        { url, response in
            if url.contains("/template/probe.js?") { return HiddenPageResponse(status: 200, headers: ["content-type": "text/javascript"], file: probe) }
            guard let response else { return nil }
            let headers = response.headers.filter { $0.key != "content-security-policy" }
            switch response.body {
            case .data(let data): return HiddenPageResponse(status: response.status, headers: headers, body: data)
            case .file(let file): return HiddenPageResponse(status: response.status, headers: headers, file: file)
            }
        }
    }
}
#endif
