import Foundation
import ImageFlowPageChannel

/// Where a drop on a sheet can land. It is kept with the picture of the sheet, as an attribute of the file, so it goes wherever the preview goes, by a link or a copy
/// of the file, and is gone with it.
extension SheetPlaces {
    private static let attribute = "ch.wirhabenzeit.imageflow.places"

    public func keep(with file: URL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        _ = data.withUnsafeBytes { setxattr(file.path, Self.attribute, $0.baseAddress, $0.count, 0, 0) }
    }
    public static func kept(with file: URL) -> SheetPlaces? {
        let size = getxattr(file.path, attribute, nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var data = Data(count: size)
        guard data.withUnsafeMutableBytes({ getxattr(file.path, attribute, $0.baseAddress, $0.count, 0, 0) }) == size else { return nil }
        return try? JSONDecoder().decode(SheetPlaces.self, from: data)
    }

    /// The one that takes a source of one of these kinds (`photo`, `markdown`) at a point, in parts of the sheet: `locate` of src/App.tsx. The one drawn last is on
    /// top, and a photo set takes what no smaller box over it does.
    public func place(at point: CGPoint, for kinds: Set<String>) -> SheetPlace? {
        let box = places.last { kinds.contains($0.kind) && $0.rect.contains(point) }
        guard kinds.contains("photo"), let set = places.last(where: { $0.kind == "set" && $0.rect.contains(point) }) else { return box }
        guard let box, box.rect.width * box.rect.height < set.rect.width * set.rect.height else { return set }
        return box
    }
}

extension SheetPlace {
    public var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}
