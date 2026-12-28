import Foundation

/// The addresses at which a sheet is drawn.
public enum RenderURL {
    /// The drawing that a sheet's address names.
    public static func revision(_ string: String) -> String? {
        guard let url = URL(string: string), let range = url.path.range(of: "/render/") else { return nil }
        return url.path[range.upperBound...].split(separator: "/").first.map(String.init)
    }
    public static func spread(_ string: String) -> String? {
        URLComponents(string: string)?.queryItems?.first { $0.name == "spread" }?.value
    }
}
