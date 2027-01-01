// The rules of both formats for a book that is a `Record`, as it is everywhere but in the parse, a command and a merge, which change it in place.

extension BookSchema {
    static func isLegacy(_ project: Record) -> Bool { !(project.number("schemaVersion").map { $0 > Double(LegacySchema.newestFormat) } ?? false) }
    static func isFormat(_ version: Value?, newerThan newest: Int) -> Bool { isFormat(version?.json, newerThan: newest) }
    static func readRecord(_ bytes: [UInt8], _ file: String) throws -> Record {
        guard let record = Value(try readFile(bytes, file)).record else { throw DocumentError("Invalid input: expected object") }
        return record
    }
    static func parseProject(_ project: Record) throws -> Record { Record(try parseProject(.object(project.object))) }
    static func parsePhotos(_ photos: Record) throws -> Record { Record(try parsePhotos(.object(photos.object))) }
}

extension LegacySchema {
    static func parseProject(_ project: Record) throws -> Record { Record(try parseProject(.object(project.object))) }
    /// Of a `photos.json`.
    public static func parsePhotos(_ bytes: [UInt8]) throws -> Record { Record(try parsePhotos(BookSchema.readFile(bytes, "photos.json"))) }
    static func parsePhotos(_ photos: Record) throws -> Record { Record(try parsePhotos(.object(photos.object))) }
    static func format(of project: Record, photos: Record? = nil) -> Int { format(of: project.object, photos: photos?.object) }
    static func withFormat(_ project: Record, _ photos: Record) -> Record { Record(withFormat(project.object, photos.object)) }
}

extension SourceLocator {
    init?(_ entry: JObject) { self.init(Record(entry)) }
    func relocating(_ entry: JObject) -> JObject { relocating(Record(entry)).object }
}
extension LegacyLocator {
    init?(_ entry: JObject) { self.init(Record(entry)) }
    func relocating(_ entry: JObject) -> JObject { relocating(Record(entry)).object }
}
