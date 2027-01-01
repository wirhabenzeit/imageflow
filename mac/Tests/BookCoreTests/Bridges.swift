@testable import ImageFlowBookCore

// The tests read their fixtures as `JSON`, whose parts they then change; what the module takes and gives is `Record`.

extension BookVersion {
    init(project: JObject, photos: JObject, content: JObject) { self.init(project: Record(project), photos: Record(photos), content: Record(content)) }
}
extension PhotoTable {
    convenience init(_ photos: JObject) { self.init(Record(photos)) }
}
extension CanonicalJSON {
    static func bytes(_ value: JSON) throws -> [UInt8] { try bytes(Value(value)) }
}
