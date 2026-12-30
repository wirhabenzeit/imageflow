// The tests of the engine once more with a book of format 8, which syncs in version 3 of the format. As they are written they have one of format 3, which syncs as ImageFlow 1.1 does it.

final class NewestFormatEngineTests: SyncEngineTests { override var isLegacy: Bool { false } }
final class NewestFormatForkTests: SyncForkTests { override var isLegacy: Bool { false } }
final class NewestFormatCrashTests: SyncEngineCrashTests { override var isLegacy: Bool { false } }
final class NewestFormatMirrorTests: SyncMirrorTests { override var isLegacy: Bool { false } }
final class NewestFormatCopiedBookTests: SyncCopiedBookTests { override var isLegacy: Bool { false } }
final class NewestFormatOriginalsTests: SyncOriginalsTests { override var isLegacy: Bool { false } }
final class NewestFormatLibraryPhotosTests: SyncLibraryPhotosTests { override var isLegacy: Bool { false } }
final class NewestFormatDownloadTests: BookDownloadTests { override var isLegacy: Bool { false } }
