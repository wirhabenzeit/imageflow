// The sync tests have a book of format 8, which syncs in version 3 of the format. What depends on the format runs once more with one of format 3, which syncs as ImageFlow 1.1 does it.

final class LegacyFormatEngineTests: SyncEngineTests { override var isLegacy: Bool { true } }
final class LegacyFormatMirrorTests: SyncMirrorTests { override var isLegacy: Bool { true } }
