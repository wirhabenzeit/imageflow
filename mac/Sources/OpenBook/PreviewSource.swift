/// Where the pages that draw previews get what they load.
@MainActor
public protocol PreviewSource: AnyObject {
    /// Where they are opened.
    var pages: HiddenPageHost { get }
    /// The page is about to show the render at `url`: its address there, and the sites it may reach.
    func prepare(_ page: String, _ url: String) async throws -> (url: String, network: [String])
    func load(_ page: String, _ url: String, _ upload: HiddenPageUpload?) async throws -> HiddenPageResponse
    /// What answers in place of `load`, where that needs nothing of the main thread.
    var answer: HiddenPageAnswer? { get }
}
