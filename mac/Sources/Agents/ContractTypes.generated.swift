// Generated from the schemas in ToolSchemas.swift and ResultSchemas.swift. Do not edit: change them and run
// `npm run generate:agent-contract`.

/// The tools agents call, by the names they are listed with.
public enum AgentTool: String, CaseIterable, Sendable {
    case listBooks = "list_books"
    case getAuthoringContext = "get_authoring_context"
    case inspectBook = "inspect_book"
    case checkBook = "check_book"
    case applyBookChanges = "apply_book_changes"
    case listBookCheckpoints = "list_book_checkpoints"
    case rebuildDependencies = "rebuild_dependencies"
    case listLibraryTemplates = "list_library_templates"
    case readLibraryTemplate = "read_library_template"
    case saveTemplateToLibrary = "save_template_to_library"
    case importSources = "import_sources"
    case renameSource = "rename_source"
    case resolveSyncConflicts = "resolve_sync_conflicts"
}

/// A call whose arguments were checked.
public enum AgentCall: Equatable, Sendable {
    case listBooks(ListBooksArguments)
    case getAuthoringContext(GetAuthoringContextArguments)
    case inspectBook(InspectBookArguments)
    case checkBook(CheckBookArguments)
    case applyBookChanges(ApplyBookChangesArguments)
    case listBookCheckpoints(ListBookCheckpointsArguments)
    case rebuildDependencies(RebuildDependenciesArguments)
    case listLibraryTemplates(ListLibraryTemplatesArguments)
    case readLibraryTemplate(ReadLibraryTemplateArguments)
    case saveTemplateToLibrary(SaveTemplateToLibraryArguments)
    case importSources(ImportSourcesArguments)
    case renameSource(RenameSourceArguments)
    case resolveSyncConflicts(ResolveSyncConflictsArguments)

    init(_ tool: AgentTool, _ arguments: AgentValue) throws {
        switch tool {
        case .listBooks: self = .listBooks(try arguments.decoded(as: ListBooksArguments.self))
        case .getAuthoringContext: self = .getAuthoringContext(try arguments.decoded(as: GetAuthoringContextArguments.self))
        case .inspectBook: self = .inspectBook(try arguments.decoded(as: InspectBookArguments.self))
        case .checkBook: self = .checkBook(try arguments.decoded(as: CheckBookArguments.self))
        case .applyBookChanges: self = .applyBookChanges(try arguments.decoded(as: ApplyBookChangesArguments.self))
        case .listBookCheckpoints: self = .listBookCheckpoints(try arguments.decoded(as: ListBookCheckpointsArguments.self))
        case .rebuildDependencies: self = .rebuildDependencies(try arguments.decoded(as: RebuildDependenciesArguments.self))
        case .listLibraryTemplates: self = .listLibraryTemplates(try arguments.decoded(as: ListLibraryTemplatesArguments.self))
        case .readLibraryTemplate: self = .readLibraryTemplate(try arguments.decoded(as: ReadLibraryTemplateArguments.self))
        case .saveTemplateToLibrary: self = .saveTemplateToLibrary(try arguments.decoded(as: SaveTemplateToLibraryArguments.self))
        case .importSources: self = .importSources(try arguments.decoded(as: ImportSourcesArguments.self))
        case .renameSource: self = .renameSource(try arguments.decoded(as: RenameSourceArguments.self))
        case .resolveSyncConflicts: self = .resolveSyncConflicts(try arguments.decoded(as: ResolveSyncConflictsArguments.self))
        }
    }
    public var tool: AgentTool {
        switch self {
        case .listBooks: return .listBooks
        case .getAuthoringContext: return .getAuthoringContext
        case .inspectBook: return .inspectBook
        case .checkBook: return .checkBook
        case .applyBookChanges: return .applyBookChanges
        case .listBookCheckpoints: return .listBookCheckpoints
        case .rebuildDependencies: return .rebuildDependencies
        case .listLibraryTemplates: return .listLibraryTemplates
        case .readLibraryTemplate: return .readLibraryTemplate
        case .saveTemplateToLibrary: return .saveTemplateToLibrary
        case .importSources: return .importSources
        case .renameSource: return .renameSource
        case .resolveSyncConflicts: return .resolveSyncConflicts
        }
    }
}

public enum AgentPageSide: String, Codable, CaseIterable, Sendable { case left, right }

public enum AgentImageFormat: String, Codable, CaseIterable, Sendable { case png, jpeg }

public enum AgentPreviewBounds: String, Codable, CaseIterable, Sendable { case trim, bleed }

public enum AgentFixtureCase: String, Codable, CaseIterable, Sendable { case typical, longText = "long-text", empty, portraitPhotos = "portrait-photos", malformedFiles = "malformed-files", alternateFiles = "alternate-files" }

public enum AgentConvert: String, Codable, CaseIterable, Sendable { case inPlace = "in-place", keepCopy = "keep-copy" }

public enum AgentSourceKind: String, Codable, CaseIterable, Sendable { case photo, markdown, file }

public enum AgentSyncSide: String, Codable, CaseIterable, Sendable { case local, remote }

public struct AgentHistory: Codable, Equatable, Sendable {
    public var undo: String?
    public var redo: String?
    /// What a later version adds, or docs/mcp.md alone describes.
    public var more: AgentMap<AgentValue>
    public init(undo: String? = nil, redo: String? = nil, more: AgentMap<AgentValue> = [:]) {
        self.undo = undo
        self.redo = redo
        self.more = more
    }
    static let form = AgentForm(required: [], known: ["undo", "redo"], isOpen: true)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.undo = try fields.optional("undo")
        self.redo = try fields.optional("redo")
        more = try fields.rest()
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.optional("undo", undo)
        try fields.optional("redo", redo)
        try fields.rest(more)
    }
}

public struct AgentDiagnostic: Codable, Equatable, Sendable {
    public enum Stage: String, Codable, CaseIterable, Sendable { case project, template, render, preview }
    public enum Severity: String, Codable, CaseIterable, Sendable { case error, warning }
    public struct Location: Codable, Equatable, Sendable {
        public var path: String?
        public var line: Double?
        public var column: Double?
        public var spread: String?
        public var cover: Bool
        public var page: AgentPageSide?
        public var box: String?
        public var element: String?
        public var source: String?
        public var parameter: String?
        public var `where`: String?
        public var declaration: String?
        /// What a later version adds, or docs/mcp.md alone describes.
        public var more: AgentMap<AgentValue>
        public init(path: String? = nil, line: Double? = nil, column: Double? = nil, spread: String? = nil, page: AgentPageSide? = nil, box: String? = nil, element: String? = nil, source: String? = nil, parameter: String? = nil, where: String? = nil, declaration: String? = nil, cover: Bool = false, more: AgentMap<AgentValue> = [:]) {
            self.path = path
            self.line = line
            self.column = column
            self.spread = spread
            self.cover = cover
            self.page = page
            self.box = box
            self.element = element
            self.source = source
            self.parameter = parameter
            self.where = `where`
            self.declaration = declaration
            self.more = more
        }
        static let form = AgentForm(required: [], known: ["path", "line", "column", "spread", "cover", "page", "box", "element", "source", "parameter", "where", "declaration"], isOpen: true)
        public init(from decoder: Decoder) throws {
            let fields = try AgentReader(decoder, Self.form)
            self.path = try fields.optional("path")
            self.line = try fields.optional("line")
            self.column = try fields.optional("column")
            self.spread = try fields.optional("spread")
            self.cover = try fields.flag("cover")
            self.page = try fields.optional("page")
            self.box = try fields.optional("box")
            self.element = try fields.optional("element")
            self.source = try fields.optional("source")
            self.parameter = try fields.optional("parameter")
            self.where = try fields.optional("where")
            self.declaration = try fields.optional("declaration")
            more = try fields.rest()
        }
        public func encode(to encoder: Encoder) throws {
            var fields = AgentWriter(encoder)
            try fields.optional("path", path)
            try fields.optional("line", line)
            try fields.optional("column", column)
            try fields.optional("spread", spread)
            try fields.flag("cover", cover)
            try fields.optional("page", page)
            try fields.optional("box", box)
            try fields.optional("element", element)
            try fields.optional("source", source)
            try fields.optional("parameter", parameter)
            try fields.optional("where", `where`)
            try fields.optional("declaration", declaration)
            try fields.rest(more)
        }
    }
    public var code: String
    public var stage: Stage
    public var severity: Severity
    public var message: String
    public var location: Location?
    public var details: AgentMap<AgentValue>?
    public var suggestion: String?
    /// What a later version adds, or docs/mcp.md alone describes.
    public var more: AgentMap<AgentValue>
    public init(code: String, stage: Stage, severity: Severity, message: String, location: Location? = nil, details: AgentMap<AgentValue>? = nil, suggestion: String? = nil, more: AgentMap<AgentValue> = [:]) {
        self.code = code
        self.stage = stage
        self.severity = severity
        self.message = message
        self.location = location
        self.details = details
        self.suggestion = suggestion
        self.more = more
    }
    static let form = AgentForm(required: ["code", "stage", "severity", "message"], known: ["code", "stage", "severity", "message", "location", "details", "suggestion"], isOpen: true)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.code = try fields.required("code")
        self.stage = try fields.required("stage")
        self.severity = try fields.required("severity")
        self.message = try fields.required("message")
        self.location = try fields.optional("location")
        self.details = try fields.optional("details")
        self.suggestion = try fields.optional("suggestion")
        more = try fields.rest()
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("code", code)
        try fields.required("stage", stage)
        try fields.required("severity", severity)
        try fields.required("message", message)
        try fields.optional("location", location)
        try fields.optional("details", details)
        try fields.optional("suggestion", suggestion)
        try fields.rest(more)
    }
}

public struct AgentChecks: Codable, Equatable, Sendable {
    public enum Print: String, Codable, CaseIterable, Sendable { case notRun = "not-run" }
    public var bundle: AgentCheckOutcome
    public var declarations: AgentCheckOutcome
    public var layout: AgentRenderOutcome
    public var typescript: AgentCheckOutcome
    public var fixtures: AgentRenderOutcome
    public var print: Print
    /// What a later version adds, or docs/mcp.md alone describes.
    public var more: AgentMap<AgentValue>
    public init(bundle: AgentCheckOutcome, declarations: AgentCheckOutcome, layout: AgentRenderOutcome, typescript: AgentCheckOutcome, fixtures: AgentRenderOutcome, print: Print, more: AgentMap<AgentValue> = [:]) {
        self.bundle = bundle
        self.declarations = declarations
        self.layout = layout
        self.typescript = typescript
        self.fixtures = fixtures
        self.print = print
        self.more = more
    }
    static let form = AgentForm(required: ["bundle", "declarations", "layout", "typescript", "fixtures", "print"], known: ["bundle", "declarations", "layout", "typescript", "fixtures", "print"], isOpen: true)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.bundle = try fields.required("bundle")
        self.declarations = try fields.required("declarations")
        self.layout = try fields.required("layout")
        self.typescript = try fields.required("typescript")
        self.fixtures = try fields.required("fixtures")
        self.print = try fields.required("print")
        more = try fields.rest()
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("bundle", bundle)
        try fields.required("declarations", declarations)
        try fields.required("layout", layout)
        try fields.required("typescript", typescript)
        try fields.required("fixtures", fixtures)
        try fields.required("print", print)
        try fields.rest(more)
    }
}

public enum AgentCheckOutcome: String, Codable, CaseIterable, Sendable { case passed, failed, notRun = "not-run" }

public enum AgentRenderOutcome: String, Codable, CaseIterable, Sendable { case completed, failed, notRun = "not-run" }

public struct AgentTemplateIdentity: Codable, Equatable, Sendable {
    public struct Saved: Codable, Equatable, Sendable {
        public var id: String
        public var version: String
        public var hash: String?
        /// What a later version adds, or docs/mcp.md alone describes.
        public var more: AgentMap<AgentValue>
        public init(id: String, version: String, hash: String? = nil, more: AgentMap<AgentValue> = [:]) {
            self.id = id
            self.version = version
            self.hash = hash
            self.more = more
        }
        static let form = AgentForm(required: ["id", "version"], known: ["id", "version", "hash"], isOpen: true)
        public init(from decoder: Decoder) throws {
            let fields = try AgentReader(decoder, Self.form)
            self.id = try fields.required("id")
            self.version = try fields.required("version")
            self.hash = try fields.optional("hash")
            more = try fields.rest()
        }
        public func encode(to encoder: Encoder) throws {
            var fields = AgentWriter(encoder)
            try fields.required("id", id)
            try fields.required("version", version)
            try fields.optional("hash", hash)
            try fields.rest(more)
        }
    }
    public struct Current: Codable, Equatable, Sendable {
        public struct BasedOn: Codable, Equatable, Sendable {
            public var id: String
            public var version: String
            /// What a later version adds, or docs/mcp.md alone describes.
            public var more: AgentMap<AgentValue>
            public init(id: String, version: String, more: AgentMap<AgentValue> = [:]) {
                self.id = id
                self.version = version
                self.more = more
            }
            static let form = AgentForm(required: ["id", "version"], known: ["id", "version"], isOpen: true)
            public init(from decoder: Decoder) throws {
                let fields = try AgentReader(decoder, Self.form)
                self.id = try fields.required("id")
                self.version = try fields.required("version")
                more = try fields.rest()
            }
            public func encode(to encoder: Encoder) throws {
                var fields = AgentWriter(encoder)
                try fields.required("id", id)
                try fields.required("version", version)
                try fields.rest(more)
            }
        }
        public var id: String?
        public var version: String?
        public var hash: String?
        public var basedOn: BasedOn?
        /// What a later version adds, or docs/mcp.md alone describes.
        public var more: AgentMap<AgentValue>
        public init(id: String?, version: String?, hash: String?, basedOn: BasedOn? = nil, more: AgentMap<AgentValue> = [:]) {
            self.id = id
            self.version = version
            self.hash = hash
            self.basedOn = basedOn
            self.more = more
        }
        static let form = AgentForm(required: ["id", "version", "hash"], known: ["id", "version", "hash", "basedOn"], isOpen: true)
        public init(from decoder: Decoder) throws {
            let fields = try AgentReader(decoder, Self.form)
            self.id = try fields.required("id")
            self.version = try fields.required("version")
            self.hash = try fields.required("hash")
            self.basedOn = try fields.optional("basedOn")
            more = try fields.rest()
        }
        public func encode(to encoder: Encoder) throws {
            var fields = AgentWriter(encoder)
            try fields.required("id", id)
            try fields.required("version", version)
            try fields.required("hash", hash)
            try fields.optional("basedOn", basedOn)
            try fields.rest(more)
        }
    }
    public var saved: Saved?
    public var current: Current
    public var matchesSavedHash: Bool?
    public var notice: String?
    /// What a later version adds, or docs/mcp.md alone describes.
    public var more: AgentMap<AgentValue>
    public init(saved: Saved?, current: Current, matchesSavedHash: Bool?, notice: String? = nil, more: AgentMap<AgentValue> = [:]) {
        self.saved = saved
        self.current = current
        self.matchesSavedHash = matchesSavedHash
        self.notice = notice
        self.more = more
    }
    static let form = AgentForm(required: ["saved", "current", "matchesSavedHash"], known: ["saved", "current", "matchesSavedHash", "notice"], isOpen: true)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.saved = try fields.required("saved")
        self.current = try fields.required("current")
        self.matchesSavedHash = try fields.required("matchesSavedHash")
        self.notice = try fields.optional("notice")
        more = try fields.rest()
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("saved", saved)
        try fields.required("current", current)
        try fields.required("matchesSavedHash", matchesSavedHash)
        try fields.optional("notice", notice)
        try fields.rest(more)
    }
}

public struct AgentSuperseded: Codable, Equatable, Sendable {
    public var revision: String
    /// What a later version adds, or docs/mcp.md alone describes.
    public var more: AgentMap<AgentValue>
    public init(revision: String, more: AgentMap<AgentValue> = [:]) {
        self.revision = revision
        self.more = more
    }
    static let form = AgentForm(required: ["revision"], known: ["revision"], isOpen: true)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.revision = try fields.required("revision")
        more = try fields.rest()
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("revision", revision)
        try fields.rest(more)
    }
}

public enum AgentMimeType: String, Codable, CaseIterable, Sendable { case imagePng = "image/png", imageJpeg = "image/jpeg" }

public enum AgentState: String, Codable, CaseIterable, Sendable { case ready, error }

public enum AgentPrintSide: String, Codable, CaseIterable, Sendable { case left, right, spread, page }

public struct AgentPageNumbers: Codable, Equatable, Sendable {
    public var left: Double?
    public var right: Double?
    public var number: Double?
    /// What a later version adds, or docs/mcp.md alone describes.
    public var more: AgentMap<AgentValue>
    public init(left: Double? = nil, right: Double? = nil, number: Double? = nil, more: AgentMap<AgentValue> = [:]) {
        self.left = left
        self.right = right
        self.number = number
        self.more = more
    }
    static let form = AgentForm(required: [], known: ["left", "right", "number"], isOpen: true)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.left = try fields.optional("left")
        self.right = try fields.optional("right")
        self.number = try fields.optional("number")
        more = try fields.rest()
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.optional("left", left)
        try fields.optional("right", right)
        try fields.optional("number", number)
        try fields.rest(more)
    }
}

public struct AgentDetail: Codable, Equatable, Sendable {
    public var box: String?
    public var element: String?
    public var xMm: Double
    public var yMm: Double
    /// What a later version adds, or docs/mcp.md alone describes.
    public var more: AgentMap<AgentValue>
    public init(xMm: Double, yMm: Double, box: String? = nil, element: String? = nil, more: AgentMap<AgentValue> = [:]) {
        self.box = box
        self.element = element
        self.xMm = xMm
        self.yMm = yMm
        self.more = more
    }
    static let form = AgentForm(required: ["xMm", "yMm"], known: ["box", "element", "xMm", "yMm"], isOpen: true)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.box = try fields.optional("box")
        self.element = try fields.optional("element")
        self.xMm = try fields.required("xMm")
        self.yMm = try fields.required("yMm")
        more = try fields.rest()
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.optional("box", box)
        try fields.optional("element", element)
        try fields.required("xMm", xMm)
        try fields.required("yMm", yMm)
        try fields.rest(more)
    }
}

public struct AgentRevisionMoved: Codable, Equatable, Sendable {
    public var expectedRevision: String
    public var revision: String
    /// What a later version adds, or docs/mcp.md alone describes.
    public var more: AgentMap<AgentValue>
    public init(expectedRevision: String, revision: String, more: AgentMap<AgentValue> = [:]) {
        self.expectedRevision = expectedRevision
        self.revision = revision
        self.more = more
    }
    static let form = AgentForm(required: ["expectedRevision", "revision"], known: ["expectedRevision", "revision"], isOpen: true)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.expectedRevision = try fields.required("expectedRevision")
        self.revision = try fields.required("revision")
        more = try fields.rest()
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("expectedRevision", expectedRevision)
        try fields.required("revision", revision)
        try fields.rest(more)
    }
}

public enum AgentCommitted: Codable, Equatable, Sendable {
    case bool(Bool)
    case pending
    public init(from decoder: Decoder) throws {
        let value = try AgentValue(from: decoder).value
        if case .bool = value { self = .bool(try Bool(from: decoder)); return }
        if value == .text("pending") { self = .pending; return }
        throw AgentShapeError("committed")
    }
    public func encode(to encoder: Encoder) throws {
        switch self {
        case .bool(let value): try value.encode(to: encoder)
        case .pending: try "pending".encode(to: encoder)
        }
    }
}

public enum AgentTemplateSource: String, Codable, CaseIterable, Sendable { case builtIn = "built-in", imported }

public struct AgentTemplateVersion: Codable, Equatable, Sendable {
    public var id: String
    public var version: String
    public var hash: String
    public var source: AgentTemplateSource
    /// What a later version adds, or docs/mcp.md alone describes.
    public var more: AgentMap<AgentValue>
    public init(id: String, version: String, hash: String, source: AgentTemplateSource, more: AgentMap<AgentValue> = [:]) {
        self.id = id
        self.version = version
        self.hash = hash
        self.source = source
        self.more = more
    }
    static let form = AgentForm(required: ["id", "version", "hash", "source"], known: ["id", "version", "hash", "source"], isOpen: true)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.id = try fields.required("id")
        self.version = try fields.required("version")
        self.hash = try fields.required("hash")
        self.source = try fields.required("source")
        more = try fields.rest()
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("id", id)
        try fields.required("version", version)
        try fields.required("hash", hash)
        try fields.required("source", source)
        try fields.rest(more)
    }
}

public struct ListBooksArguments: Codable, Equatable, Sendable {
    public init() {
    }
    static let form = AgentForm(required: [], known: [], isOpen: false)
    public init(from decoder: Decoder) throws {
        _ = try AgentReader(decoder, Self.form)
    }
    public func encode(to encoder: Encoder) throws {
        let fields = AgentWriter(encoder)
        _ = fields
    }
}

public struct ListBooksResult: AgentResult {
    public struct Project: Codable, Equatable, Sendable {
        public var project: String
        public var title: String
        public var folder: String
        public var writable: Bool
        public var revision: String?
        public var history: AgentHistory
        /// What a later version adds, or docs/mcp.md alone describes.
        public var more: AgentMap<AgentValue>
        public init(project: String, title: String, folder: String, writable: Bool, revision: String?, history: AgentHistory, more: AgentMap<AgentValue> = [:]) {
            self.project = project
            self.title = title
            self.folder = folder
            self.writable = writable
            self.revision = revision
            self.history = history
            self.more = more
        }
        static let form = AgentForm(required: ["project", "title", "folder", "writable", "revision", "history"], known: ["project", "title", "folder", "writable", "revision", "history"], isOpen: true)
        public init(from decoder: Decoder) throws {
            let fields = try AgentReader(decoder, Self.form)
            self.project = try fields.required("project")
            self.title = try fields.required("title")
            self.folder = try fields.required("folder")
            self.writable = try fields.required("writable")
            self.revision = try fields.required("revision")
            self.history = try fields.required("history")
            more = try fields.rest()
        }
        public func encode(to encoder: Encoder) throws {
            var fields = AgentWriter(encoder)
            try fields.required("project", project)
            try fields.required("title", title)
            try fields.required("folder", folder)
            try fields.required("writable", writable)
            try fields.required("revision", revision)
            try fields.required("history", history)
            try fields.rest(more)
        }
    }
    public var projects: [Project]
    public var scope: String?
    public var notice: String?
    /// What a later version adds, or docs/mcp.md alone describes.
    public var more: AgentMap<AgentValue>
    public init(projects: [Project], scope: String? = nil, notice: String? = nil, more: AgentMap<AgentValue> = [:]) {
        self.projects = projects
        self.scope = scope
        self.notice = notice
        self.more = more
    }
    static let form = AgentForm(required: ["projects"], known: ["projects", "scope", "notice"], isOpen: true)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.projects = try fields.required("projects")
        self.scope = try fields.optional("scope")
        self.notice = try fields.optional("notice")
        more = try fields.rest()
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("projects", projects)
        try fields.optional("scope", scope)
        try fields.optional("notice", notice)
        try fields.rest(more)
    }
}

public struct GetAuthoringContextArguments: Codable, Equatable, Sendable {
    public enum Doc: String, Codable, CaseIterable, Sendable { case authoringWorkflow = "authoring-workflow", projectCommands = "project-commands", package, declaration, pageLayouts = "page-layouts", parameters, listParameters = "list-parameters", boxesAndElements = "boxes-and-elements", printFormats = "print-formats", templateLibrary = "template-library", switchingLayouts = "switching-layouts", layoutFamilies = "layout-families", dependencies, renderFunction = "render-function", renderedImages = "rendered-images", svgMaps = "svg-maps", clickToEdit = "click-to-edit", anchorsAndIndex = "anchors-and-index", editingUi = "editing-ui", elementEditors = "element-editors", documentEditors = "document-editors", editingOnThePage = "editing-on-the-page", fileParameters = "file-parameters", templateFindings = "template-findings", geometry, platformComponents = "platform-components", cssContract = "css-contract", validation, storedData = "stored-data", compatibility, inlineText = "inline-text", formattedText = "formatted-text" }
    public enum IncludeExamples: Codable, Equatable, Sendable {
        case bool(Bool)
        case list([String])
        public init(from decoder: Decoder) throws {
            let value = try AgentValue(from: decoder).value
            if case .bool = value { self = .bool(try Bool(from: decoder)); return }
            if case .list = value { self = .list(try [String](from: decoder)); return }
            throw AgentShapeError("includeExamples")
        }
        public func encode(to encoder: Encoder) throws {
            switch self {
            case .bool(let value): try value.encode(to: encoder)
            case .list(let value): try value.encode(to: encoder)
            }
        }
    }
    public var project: String
    public var docs: [Doc]?
    public var includeExamples: IncludeExamples?
    public var includeSource: [String]?
    public var includeTemplate: Bool?
    public init(project: String, docs: [Doc]? = nil, includeExamples: IncludeExamples? = nil, includeSource: [String]? = nil, includeTemplate: Bool? = nil) {
        self.project = project
        self.docs = docs
        self.includeExamples = includeExamples
        self.includeSource = includeSource
        self.includeTemplate = includeTemplate
    }
    static let form = AgentForm(required: ["project"], known: ["project", "docs", "includeExamples", "includeSource", "includeTemplate"], isOpen: false)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.project = try fields.required("project")
        self.docs = try fields.optional("docs")
        self.includeExamples = try fields.optional("includeExamples")
        self.includeSource = try fields.optional("includeSource")
        self.includeTemplate = try fields.optional("includeTemplate")
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("project", project)
        try fields.optional("docs", docs)
        try fields.optional("includeExamples", includeExamples)
        try fields.optional("includeSource", includeSource)
        try fields.optional("includeTemplate", includeTemplate)
    }
}

public struct GetAuthoringContextResult: AgentResult {
    public struct Source: Codable, Equatable, Sendable {
        public var text: String
        public var sha256: String
        public var truncated: Bool
        /// What a later version adds, or docs/mcp.md alone describes.
        public var more: AgentMap<AgentValue>
        public init(text: String, sha256: String, truncated: Bool, more: AgentMap<AgentValue> = [:]) {
            self.text = text
            self.sha256 = sha256
            self.truncated = truncated
            self.more = more
        }
        static let form = AgentForm(required: ["text", "sha256", "truncated"], known: ["text", "sha256", "truncated"], isOpen: true)
        public init(from decoder: Decoder) throws {
            let fields = try AgentReader(decoder, Self.form)
            self.text = try fields.required("text")
            self.sha256 = try fields.required("sha256")
            self.truncated = try fields.required("truncated")
            more = try fields.rest()
        }
        public func encode(to encoder: Encoder) throws {
            var fields = AgentWriter(encoder)
            try fields.required("text", text)
            try fields.required("sha256", sha256)
            try fields.required("truncated", truncated)
            try fields.rest(more)
        }
    }
    public struct Topic: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var summary: String
        public var bytes: Double
        /// What a later version adds, or docs/mcp.md alone describes.
        public var more: AgentMap<AgentValue>
        public init(id: String, title: String, summary: String, bytes: Double, more: AgentMap<AgentValue> = [:]) {
            self.id = id
            self.title = title
            self.summary = summary
            self.bytes = bytes
            self.more = more
        }
        static let form = AgentForm(required: ["id", "title", "summary", "bytes"], known: ["id", "title", "summary", "bytes"], isOpen: true)
        public init(from decoder: Decoder) throws {
            let fields = try AgentReader(decoder, Self.form)
            self.id = try fields.required("id")
            self.title = try fields.required("title")
            self.summary = try fields.required("summary")
            self.bytes = try fields.required("bytes")
            more = try fields.rest()
        }
        public func encode(to encoder: Encoder) throws {
            var fields = AgentWriter(encoder)
            try fields.required("id", id)
            try fields.required("title", title)
            try fields.required("summary", summary)
            try fields.required("bytes", bytes)
            try fields.rest(more)
        }
    }
    public struct Example: Codable, Equatable, Sendable {
        public var name: String
        public var description: String
        public var source: String?
        /// What a later version adds, or docs/mcp.md alone describes.
        public var more: AgentMap<AgentValue>
        public init(name: String, description: String, source: String? = nil, more: AgentMap<AgentValue> = [:]) {
            self.name = name
            self.description = description
            self.source = source
            self.more = more
        }
        static let form = AgentForm(required: ["name", "description"], known: ["name", "description", "source"], isOpen: true)
        public init(from decoder: Decoder) throws {
            let fields = try AgentReader(decoder, Self.form)
            self.name = try fields.required("name")
            self.description = try fields.required("description")
            self.source = try fields.optional("source")
            more = try fields.rest()
        }
        public func encode(to encoder: Encoder) throws {
            var fields = AgentWriter(encoder)
            try fields.required("name", name)
            try fields.required("description", description)
            try fields.optional("source", source)
            try fields.rest(more)
        }
    }
    public var project: String
    public var root: String
    public var guide: String
    public var revision: AgentNullable<String>?
    public var diagnostics: [AgentDiagnostic]?
    public var checks: AgentChecks?
    public var checkedRevision: String?
    public var template: AgentMap<AgentValue>?
    public var templateIdentity: AgentTemplateIdentity?
    public var notice: String?
    public var sources: AgentMap<Source>?
    public var templateFiles: [String]?
    public var topics: [Topic]?
    public var docs: AgentMap<String>?
    public var examples: [Example]
    public var capabilities: AgentMap<AgentValue>?
    /// What a later version adds, or docs/mcp.md alone describes.
    public var more: AgentMap<AgentValue>
    public init(project: String, root: String, guide: String, examples: [Example], revision: AgentNullable<String>? = nil, diagnostics: [AgentDiagnostic]? = nil, checks: AgentChecks? = nil, checkedRevision: String? = nil, template: AgentMap<AgentValue>? = nil, templateIdentity: AgentTemplateIdentity? = nil, notice: String? = nil, sources: AgentMap<Source>? = nil, templateFiles: [String]? = nil, topics: [Topic]? = nil, docs: AgentMap<String>? = nil, capabilities: AgentMap<AgentValue>? = nil, more: AgentMap<AgentValue> = [:]) {
        self.project = project
        self.root = root
        self.guide = guide
        self.revision = revision
        self.diagnostics = diagnostics
        self.checks = checks
        self.checkedRevision = checkedRevision
        self.template = template
        self.templateIdentity = templateIdentity
        self.notice = notice
        self.sources = sources
        self.templateFiles = templateFiles
        self.topics = topics
        self.docs = docs
        self.examples = examples
        self.capabilities = capabilities
        self.more = more
    }
    static let form = AgentForm(required: ["project", "root", "guide", "examples"], known: ["project", "root", "guide", "revision", "diagnostics", "checks", "checkedRevision", "template", "templateIdentity", "notice", "sources", "templateFiles", "topics", "docs", "examples", "capabilities"], isOpen: true)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.project = try fields.required("project")
        self.root = try fields.required("root")
        self.guide = try fields.required("guide")
        self.revision = try fields.optional("revision")
        self.diagnostics = try fields.optional("diagnostics")
        self.checks = try fields.optional("checks")
        self.checkedRevision = try fields.optional("checkedRevision")
        self.template = try fields.optional("template")
        self.templateIdentity = try fields.optional("templateIdentity")
        self.notice = try fields.optional("notice")
        self.sources = try fields.optional("sources")
        self.templateFiles = try fields.optional("templateFiles")
        self.topics = try fields.optional("topics")
        self.docs = try fields.optional("docs")
        self.examples = try fields.required("examples")
        self.capabilities = try fields.optional("capabilities")
        more = try fields.rest()
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("project", project)
        try fields.required("root", root)
        try fields.required("guide", guide)
        try fields.optional("revision", revision)
        try fields.optional("diagnostics", diagnostics)
        try fields.optional("checks", checks)
        try fields.optional("checkedRevision", checkedRevision)
        try fields.optional("template", template)
        try fields.optional("templateIdentity", templateIdentity)
        try fields.optional("notice", notice)
        try fields.optional("sources", sources)
        try fields.optional("templateFiles", templateFiles)
        try fields.optional("topics", topics)
        try fields.optional("docs", docs)
        try fields.required("examples", examples)
        try fields.optional("capabilities", capabilities)
        try fields.rest(more)
    }
}

public struct InspectBookArguments: Codable, Equatable, Sendable {
    public enum View: String, Codable, CaseIterable, Sendable { case summary, spreads, cover, sources, parameters, elements }
    public enum Kind: String, Codable, CaseIterable, Sendable { case photo, text, file }
    public struct Captured: Codable, Equatable, Sendable {
        public var from: String?
        public var to: String?
        public init(from: String? = nil, to: String? = nil) {
            self.from = from
            self.to = to
        }
        static let form = AgentForm(required: [], known: ["from", "to"], isOpen: false)
        public init(from decoder: Decoder) throws {
            let fields = try AgentReader(decoder, Self.form)
            self.from = try fields.optional("from")
            self.to = try fields.optional("to")
        }
        public func encode(to encoder: Encoder) throws {
            var fields = AgentWriter(encoder)
            try fields.optional("from", from)
            try fields.optional("to", to)
        }
    }
    public struct Sheet: Codable, Equatable, Sendable {
        public var columns: Int
        public var maxEdge: Int
        public var format: AgentImageFormat
        public init(columns: Int, maxEdge: Int, format: AgentImageFormat) {
            self.columns = columns
            self.maxEdge = maxEdge
            self.format = format
        }
        static let form = AgentForm(required: ["columns", "maxEdge", "format"], known: ["columns", "maxEdge", "format"], isOpen: false)
        public init(from decoder: Decoder) throws {
            let fields = try AgentReader(decoder, Self.form)
            self.columns = try fields.required("columns")
            self.maxEdge = try fields.required("maxEdge")
            self.format = try fields.required("format")
        }
        public func encode(to encoder: Encoder) throws {
            var fields = AgentWriter(encoder)
            try fields.required("columns", columns)
            try fields.required("maxEdge", maxEdge)
            try fields.required("format", format)
        }
    }
    public var project: String
    public var view: View
    public var offset: Int
    public var limit: Int?
    public var spread: String?
    public var cover: Bool
    public var page: AgentPageSide?
    public var box: String?
    public var element: String?
    public var kind: Kind?
    public var photos: [String]?
    public var unplaced: Bool
    public var captured: Captured?
    public var sheet: Sheet?
    public init(project: String, view: View, offset: Int, limit: Int? = nil, spread: String? = nil, page: AgentPageSide? = nil, box: String? = nil, element: String? = nil, kind: Kind? = nil, photos: [String]? = nil, captured: Captured? = nil, sheet: Sheet? = nil, cover: Bool = false, unplaced: Bool = false) {
        self.project = project
        self.view = view
        self.offset = offset
        self.limit = limit
        self.spread = spread
        self.cover = cover
        self.page = page
        self.box = box
        self.element = element
        self.kind = kind
        self.photos = photos
        self.unplaced = unplaced
        self.captured = captured
        self.sheet = sheet
    }
    static let form = AgentForm(required: ["project", "view", "offset"], known: ["project", "view", "offset", "limit", "spread", "cover", "page", "box", "element", "kind", "photos", "unplaced", "captured", "sheet"], isOpen: false)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.project = try fields.required("project")
        self.view = try fields.required("view")
        self.offset = try fields.required("offset")
        self.limit = try fields.optional("limit")
        self.spread = try fields.optional("spread")
        self.cover = try fields.flag("cover")
        self.page = try fields.optional("page")
        self.box = try fields.optional("box")
        self.element = try fields.optional("element")
        self.kind = try fields.optional("kind")
        self.photos = try fields.optional("photos")
        self.unplaced = try fields.flag("unplaced")
        self.captured = try fields.optional("captured")
        self.sheet = try fields.optional("sheet")
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("project", project)
        try fields.required("view", view)
        try fields.required("offset", offset)
        try fields.optional("limit", limit)
        try fields.optional("spread", spread)
        try fields.flag("cover", cover)
        try fields.optional("page", page)
        try fields.optional("box", box)
        try fields.optional("element", element)
        try fields.optional("kind", kind)
        try fields.optional("photos", photos)
        try fields.flag("unplaced", unplaced)
        try fields.optional("captured", captured)
        try fields.optional("sheet", sheet)
    }
}

public struct InspectBookResult: AgentResult {
    public struct ActiveEditor: Codable, Equatable, Sendable {
        public var label: String
        public var spread: String?
        public var page: AgentPageSide?
        public var field: String?
        public init(label: String, spread: String? = nil, page: AgentPageSide? = nil, field: String? = nil) {
            self.label = label
            self.spread = spread
            self.page = page
            self.field = field
        }
        static let form = AgentForm(required: ["label"], known: ["label", "spread", "page", "field"], isOpen: false)
        public init(from decoder: Decoder) throws {
            let fields = try AgentReader(decoder, Self.form)
            self.label = try fields.required("label")
            self.spread = try fields.optional("spread")
            self.page = try fields.optional("page")
            self.field = try fields.optional("field")
        }
        public func encode(to encoder: Encoder) throws {
            var fields = AgentWriter(encoder)
            try fields.required("label", label)
            try fields.optional("spread", spread)
            try fields.optional("page", page)
            try fields.optional("field", field)
        }
    }
    public struct Image: Codable, Equatable, Sendable {
        public struct Cell: Codable, Equatable, Sendable {
            public var photo: String
            public var missing: String?
            /// What a later version adds, or docs/mcp.md alone describes.
            public var more: AgentMap<AgentValue>
            public init(photo: String, missing: String? = nil, more: AgentMap<AgentValue> = [:]) {
                self.photo = photo
                self.missing = missing
                self.more = more
            }
            static let form = AgentForm(required: ["photo"], known: ["photo", "missing"], isOpen: true)
            public init(from decoder: Decoder) throws {
                let fields = try AgentReader(decoder, Self.form)
                self.photo = try fields.required("photo")
                self.missing = try fields.optional("missing")
                more = try fields.rest()
            }
            public func encode(to encoder: Encoder) throws {
                var fields = AgentWriter(encoder)
                try fields.required("photo", photo)
                try fields.optional("missing", missing)
                try fields.rest(more)
            }
        }
        public var width: Double
        public var height: Double
        public var mimeType: AgentMimeType
        public var cells: [Cell]
        /// What a later version adds, or docs/mcp.md alone describes.
        public var more: AgentMap<AgentValue>
        public init(width: Double, height: Double, mimeType: AgentMimeType, cells: [Cell], more: AgentMap<AgentValue> = [:]) {
            self.width = width
            self.height = height
            self.mimeType = mimeType
            self.cells = cells
            self.more = more
        }
        static let form = AgentForm(required: ["kind", "width", "height", "mimeType", "cells"], known: ["kind", "width", "height", "mimeType", "cells"], isOpen: true, constants: ["kind": .text("photo-sheet")])
        public init(from decoder: Decoder) throws {
            let fields = try AgentReader(decoder, Self.form)
            self.width = try fields.required("width")
            self.height = try fields.required("height")
            self.mimeType = try fields.required("mimeType")
            self.cells = try fields.required("cells")
            more = try fields.rest()
        }
        public func encode(to encoder: Encoder) throws {
            var fields = AgentWriter(encoder)
            try fields.required("kind", "photo-sheet")
            try fields.required("width", width)
            try fields.required("height", height)
            try fields.required("mimeType", mimeType)
            try fields.required("cells", cells)
            try fields.rest(more)
        }
    }
    public var project: String
    public var revision: String?
    public var diagnostics: [AgentDiagnostic]
    public var checks: AgentChecks
    public var superseded: AgentSuperseded?
    public var checkedRevision: String?
    public var activeEditor: ActiveEditor?
    public var templateIdentity: AgentTemplateIdentity?
    public var cover: AgentMap<AgentValue>?
    public var items: [AgentMap<AgentValue>]?
    public var total: Double?
    public var nextOffset: AgentNullable<Double>?
    public var image: Image?
    /// What a later version adds, or docs/mcp.md alone describes.
    public var more: AgentMap<AgentValue>
    public init(project: String, revision: String?, diagnostics: [AgentDiagnostic], checks: AgentChecks, superseded: AgentSuperseded? = nil, checkedRevision: String? = nil, activeEditor: ActiveEditor? = nil, templateIdentity: AgentTemplateIdentity? = nil, cover: AgentMap<AgentValue>? = nil, items: [AgentMap<AgentValue>]? = nil, total: Double? = nil, nextOffset: AgentNullable<Double>? = nil, image: Image? = nil, more: AgentMap<AgentValue> = [:]) {
        self.project = project
        self.revision = revision
        self.diagnostics = diagnostics
        self.checks = checks
        self.superseded = superseded
        self.checkedRevision = checkedRevision
        self.activeEditor = activeEditor
        self.templateIdentity = templateIdentity
        self.cover = cover
        self.items = items
        self.total = total
        self.nextOffset = nextOffset
        self.image = image
        self.more = more
    }
    static let form = AgentForm(required: ["project", "revision", "diagnostics", "checks"], known: ["project", "revision", "diagnostics", "checks", "superseded", "checkedRevision", "activeEditor", "templateIdentity", "cover", "items", "total", "nextOffset", "image"], isOpen: true)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.project = try fields.required("project")
        self.revision = try fields.required("revision")
        self.diagnostics = try fields.required("diagnostics")
        self.checks = try fields.required("checks")
        self.superseded = try fields.optional("superseded")
        self.checkedRevision = try fields.optional("checkedRevision")
        self.activeEditor = try fields.optional("activeEditor")
        self.templateIdentity = try fields.optional("templateIdentity")
        self.cover = try fields.optional("cover")
        self.items = try fields.optional("items")
        self.total = try fields.optional("total")
        self.nextOffset = try fields.optional("nextOffset")
        self.image = try fields.optional("image")
        more = try fields.rest()
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("project", project)
        try fields.required("revision", revision)
        try fields.required("diagnostics", diagnostics)
        try fields.required("checks", checks)
        try fields.optional("superseded", superseded)
        try fields.optional("checkedRevision", checkedRevision)
        try fields.optional("activeEditor", activeEditor)
        try fields.optional("templateIdentity", templateIdentity)
        try fields.optional("cover", cover)
        try fields.optional("items", items)
        try fields.optional("total", total)
        try fields.optional("nextOffset", nextOffset)
        try fields.optional("image", image)
        try fields.rest(more)
    }
}

public struct CheckBookArguments: Codable, Equatable, Sendable {
    public enum Include: String, Codable, CaseIterable, Sendable { case units, flow, anchors, occurrences }
    public struct Preview: Codable, Equatable, Sendable {
        public enum Target: Codable, Equatable, Sendable {
            public struct Spread: Codable, Equatable, Sendable {
                public enum Side: String, Codable, CaseIterable, Sendable { case left, right, page }
                public var spread: String
                public var side: Side?
                public var page: AgentPageSide?
                public init(spread: String, side: Side? = nil, page: AgentPageSide? = nil) {
                    self.spread = spread
                    self.side = side
                    self.page = page
                }
                static let form = AgentForm(required: ["spread"], known: ["spread", "side", "page"], isOpen: false)
                public init(from decoder: Decoder) throws {
                    let fields = try AgentReader(decoder, Self.form)
                    self.spread = try fields.required("spread")
                    self.side = try fields.optional("side")
                    self.page = try fields.optional("page")
                }
                public func encode(to encoder: Encoder) throws {
                    var fields = AgentWriter(encoder)
                    try fields.required("spread", spread)
                    try fields.optional("side", side)
                    try fields.optional("page", page)
                }
            }
            public struct Page: Codable, Equatable, Sendable {
                public var page: Int
                public init(page: Int) {
                    self.page = page
                }
                static let form = AgentForm(required: ["page"], known: ["page"], isOpen: false)
                public init(from decoder: Decoder) throws {
                    let fields = try AgentReader(decoder, Self.form)
                    self.page = try fields.required("page")
                }
                public func encode(to encoder: Encoder) throws {
                    var fields = AgentWriter(encoder)
                    try fields.required("page", page)
                }
            }
            public struct Cover: Codable, Equatable, Sendable {
                public var box: String?
                public var element: String?
                public var paddingMm: Double
                public init(paddingMm: Double, box: String? = nil, element: String? = nil) {
                    self.box = box
                    self.element = element
                    self.paddingMm = paddingMm
                }
                static let form = AgentForm(required: ["cover", "paddingMm"], known: ["cover", "box", "element", "paddingMm"], isOpen: false, constants: ["cover": .bool(true)])
                public init(from decoder: Decoder) throws {
                    let fields = try AgentReader(decoder, Self.form)
                    self.box = try fields.optional("box")
                    self.element = try fields.optional("element")
                    self.paddingMm = try fields.required("paddingMm")
                }
                public func encode(to encoder: Encoder) throws {
                    var fields = AgentWriter(encoder)
                    try fields.required("cover", true)
                    try fields.optional("box", box)
                    try fields.optional("element", element)
                    try fields.required("paddingMm", paddingMm)
                }
            }
            public struct Box: Codable, Equatable, Sendable {
                public var spread: String
                public var page: AgentPageSide?
                public var box: String
                public var paddingMm: Double
                public init(spread: String, box: String, paddingMm: Double, page: AgentPageSide? = nil) {
                    self.spread = spread
                    self.page = page
                    self.box = box
                    self.paddingMm = paddingMm
                }
                static let form = AgentForm(required: ["spread", "box", "paddingMm"], known: ["spread", "page", "box", "paddingMm"], isOpen: false)
                public init(from decoder: Decoder) throws {
                    let fields = try AgentReader(decoder, Self.form)
                    self.spread = try fields.required("spread")
                    self.page = try fields.optional("page")
                    self.box = try fields.required("box")
                    self.paddingMm = try fields.required("paddingMm")
                }
                public func encode(to encoder: Encoder) throws {
                    var fields = AgentWriter(encoder)
                    try fields.required("spread", spread)
                    try fields.optional("page", page)
                    try fields.required("box", box)
                    try fields.required("paddingMm", paddingMm)
                }
            }
            public struct Element: Codable, Equatable, Sendable {
                public var spread: String
                public var page: AgentPageSide?
                public var element: String
                public var paddingMm: Double
                public init(spread: String, element: String, paddingMm: Double, page: AgentPageSide? = nil) {
                    self.spread = spread
                    self.page = page
                    self.element = element
                    self.paddingMm = paddingMm
                }
                static let form = AgentForm(required: ["spread", "element", "paddingMm"], known: ["spread", "page", "element", "paddingMm"], isOpen: false)
                public init(from decoder: Decoder) throws {
                    let fields = try AgentReader(decoder, Self.form)
                    self.spread = try fields.required("spread")
                    self.page = try fields.optional("page")
                    self.element = try fields.required("element")
                    self.paddingMm = try fields.required("paddingMm")
                }
                public func encode(to encoder: Encoder) throws {
                    var fields = AgentWriter(encoder)
                    try fields.required("spread", spread)
                    try fields.optional("page", page)
                    try fields.required("element", element)
                    try fields.required("paddingMm", paddingMm)
                }
            }
            public struct Picker: Codable, Equatable, Sendable {
                public var spread: String
                public var page: AgentPageSide?
                public var family: String?
                public var current: String?
                public var choose: String?
                public init(spread: String, page: AgentPageSide? = nil, family: String? = nil, current: String? = nil, choose: String? = nil) {
                    self.spread = spread
                    self.page = page
                    self.family = family
                    self.current = current
                    self.choose = choose
                }
                static let form = AgentForm(required: ["spread", "picker"], known: ["spread", "page", "picker", "family", "current", "choose"], isOpen: false, constants: ["picker": .bool(true)])
                public init(from decoder: Decoder) throws {
                    let fields = try AgentReader(decoder, Self.form)
                    self.spread = try fields.required("spread")
                    self.page = try fields.optional("page")
                    self.family = try fields.optional("family")
                    self.current = try fields.optional("current")
                    self.choose = try fields.optional("choose")
                }
                public func encode(to encoder: Encoder) throws {
                    var fields = AgentWriter(encoder)
                    try fields.required("spread", spread)
                    try fields.optional("page", page)
                    try fields.required("picker", true)
                    try fields.optional("family", family)
                    try fields.optional("current", current)
                    try fields.optional("choose", choose)
                }
            }
            public struct ContactSheet: Codable, Equatable, Sendable {
                public var spreads: [String]
                public var columns: Int
                public init(spreads: [String], columns: Int) {
                    self.spreads = spreads
                    self.columns = columns
                }
                static let form = AgentForm(required: ["spreads", "columns"], known: ["spreads", "columns"], isOpen: false)
                public init(from decoder: Decoder) throws {
                    let fields = try AgentReader(decoder, Self.form)
                    self.spreads = try fields.required("spreads")
                    self.columns = try fields.required("columns")
                }
                public func encode(to encoder: Encoder) throws {
                    var fields = AgentWriter(encoder)
                    try fields.required("spreads", spreads)
                    try fields.required("columns", columns)
                }
            }
            case spread(Spread)
            case page(Page)
            case cover(Cover)
            case box(Box)
            case element(Element)
            case picker(Picker)
            case contactSheet(ContactSheet)
            public init(from decoder: Decoder) throws {
                let value = try AgentValue(from: decoder).value
                if Spread.form.fits(value) { self = .spread(try Spread(from: decoder)); return }
                if Page.form.fits(value) { self = .page(try Page(from: decoder)); return }
                if Cover.form.fits(value) { self = .cover(try Cover(from: decoder)); return }
                if Box.form.fits(value) { self = .box(try Box(from: decoder)); return }
                if Element.form.fits(value) { self = .element(try Element(from: decoder)); return }
                if Picker.form.fits(value) { self = .picker(try Picker(from: decoder)); return }
                if ContactSheet.form.fits(value) { self = .contactSheet(try ContactSheet(from: decoder)); return }
                throw AgentShapeError("target")
            }
            public func encode(to encoder: Encoder) throws {
                switch self {
                case .spread(let value): try value.encode(to: encoder)
                case .page(let value): try value.encode(to: encoder)
                case .cover(let value): try value.encode(to: encoder)
                case .box(let value): try value.encode(to: encoder)
                case .element(let value): try value.encode(to: encoder)
                case .picker(let value): try value.encode(to: encoder)
                case .contactSheet(let value): try value.encode(to: encoder)
                }
            }
        }
        public var target: Target
        public var bounds: AgentPreviewBounds
        public var maxEdge: Int
        public var format: AgentImageFormat
        public var guides: Bool
        public var labels: Bool
        public init(target: Target, bounds: AgentPreviewBounds, maxEdge: Int, format: AgentImageFormat, guides: Bool, labels: Bool) {
            self.target = target
            self.bounds = bounds
            self.maxEdge = maxEdge
            self.format = format
            self.guides = guides
            self.labels = labels
        }
        static let form = AgentForm(required: ["target", "bounds", "maxEdge", "format", "guides", "labels"], known: ["target", "bounds", "maxEdge", "format", "guides", "labels"], isOpen: false)
        public init(from decoder: Decoder) throws {
            let fields = try AgentReader(decoder, Self.form)
            self.target = try fields.required("target")
            self.bounds = try fields.required("bounds")
            self.maxEdge = try fields.required("maxEdge")
            self.format = try fields.required("format")
            self.guides = try fields.required("guides")
            self.labels = try fields.required("labels")
        }
        public func encode(to encoder: Encoder) throws {
            var fields = AgentWriter(encoder)
            try fields.required("target", target)
            try fields.required("bounds", bounds)
            try fields.required("maxEdge", maxEdge)
            try fields.required("format", format)
            try fields.required("guides", guides)
            try fields.required("labels", labels)
        }
    }
    public struct Inspect: Codable, Equatable, Sendable {
        public var spread: String?
        public var cover: Bool
        public var page: AgentPageSide?
        public var box: String?
        public var element: String?
        public var offset: Int
        public var limit: Int
        public init(offset: Int, limit: Int, spread: String? = nil, page: AgentPageSide? = nil, box: String? = nil, element: String? = nil, cover: Bool = false) {
            self.spread = spread
            self.cover = cover
            self.page = page
            self.box = box
            self.element = element
            self.offset = offset
            self.limit = limit
        }
        static let form = AgentForm(required: ["offset", "limit"], known: ["spread", "cover", "page", "box", "element", "offset", "limit"], isOpen: false)
        public init(from decoder: Decoder) throws {
            let fields = try AgentReader(decoder, Self.form)
            self.spread = try fields.optional("spread")
            self.cover = try fields.flag("cover")
            self.page = try fields.optional("page")
            self.box = try fields.optional("box")
            self.element = try fields.optional("element")
            self.offset = try fields.required("offset")
            self.limit = try fields.required("limit")
        }
        public func encode(to encoder: Encoder) throws {
            var fields = AgentWriter(encoder)
            try fields.optional("spread", spread)
            try fields.flag("cover", cover)
            try fields.optional("page", page)
            try fields.optional("box", box)
            try fields.optional("element", element)
            try fields.required("offset", offset)
            try fields.required("limit", limit)
        }
    }
    public struct Draft: Codable, Equatable, Sendable {
        public var operations: [AgentValue]?
        public var template: String?
        public init(operations: [AgentValue]? = nil, template: String? = nil) {
            self.operations = operations
            self.template = template
        }
        static let form = AgentForm(required: [], known: ["operations", "template"], isOpen: false)
        public init(from decoder: Decoder) throws {
            let fields = try AgentReader(decoder, Self.form)
            self.operations = try fields.optional("operations")
            self.template = try fields.optional("template")
        }
        public func encode(to encoder: Encoder) throws {
            var fields = AgentWriter(encoder)
            try fields.optional("operations", operations)
            try fields.optional("template", template)
        }
    }
    public struct Fixtures: Codable, Equatable, Sendable {
        public enum Formats: Codable, Equatable, Sendable {
            case all
            case list([String])
            public init(from decoder: Decoder) throws {
                let value = try AgentValue(from: decoder).value
                if value == .text("all") { self = .all; return }
                if case .list = value { self = .list(try [String](from: decoder)); return }
                throw AgentShapeError("formats")
            }
            public func encode(to encoder: Encoder) throws {
                switch self {
                case .all: try "all".encode(to: encoder)
                case .list(let value): try value.encode(to: encoder)
                }
            }
        }
        public struct Cover: Codable, Equatable, Sendable {
            public var layout: String
            public var pages: Int
            public var format: String?
            public init(layout: String, pages: Int, format: String? = nil) {
                self.layout = layout
                self.pages = pages
                self.format = format
            }
            static let form = AgentForm(required: ["layout", "pages"], known: ["layout", "pages", "format"], isOpen: false)
            public init(from decoder: Decoder) throws {
                let fields = try AgentReader(decoder, Self.form)
                self.layout = try fields.required("layout")
                self.pages = try fields.required("pages")
                self.format = try fields.optional("format")
            }
            public func encode(to encoder: Encoder) throws {
                var fields = AgentWriter(encoder)
                try fields.required("layout", layout)
                try fields.required("pages", pages)
                try fields.optional("format", format)
            }
        }
        public struct Preview: Codable, Equatable, Sendable {
            public struct Cell: Codable, Equatable, Sendable {
                public var layout: String
                public var `case`: AgentFixtureCase
                public init(layout: String, case: AgentFixtureCase) {
                    self.layout = layout
                    self.case = `case`
                }
                static let form = AgentForm(required: ["layout", "case"], known: ["layout", "case"], isOpen: false)
                public init(from decoder: Decoder) throws {
                    let fields = try AgentReader(decoder, Self.form)
                    self.layout = try fields.required("layout")
                    self.case = try fields.required("case")
                }
                public func encode(to encoder: Encoder) throws {
                    var fields = AgentWriter(encoder)
                    try fields.required("layout", layout)
                    try fields.required("case", `case`)
                }
            }
            public var printFormat: String?
            public var cells: [Cell]?
            public var columns: Int
            public var bounds: AgentPreviewBounds
            public var maxEdge: Int
            public var format: AgentImageFormat
            public var guides: Bool
            public var labels: Bool
            public init(columns: Int, bounds: AgentPreviewBounds, maxEdge: Int, format: AgentImageFormat, guides: Bool, labels: Bool, printFormat: String? = nil, cells: [Cell]? = nil) {
                self.printFormat = printFormat
                self.cells = cells
                self.columns = columns
                self.bounds = bounds
                self.maxEdge = maxEdge
                self.format = format
                self.guides = guides
                self.labels = labels
            }
            static let form = AgentForm(required: ["columns", "bounds", "maxEdge", "format", "guides", "labels"], known: ["printFormat", "cells", "columns", "bounds", "maxEdge", "format", "guides", "labels"], isOpen: false)
            public init(from decoder: Decoder) throws {
                let fields = try AgentReader(decoder, Self.form)
                self.printFormat = try fields.optional("printFormat")
                self.cells = try fields.optional("cells")
                self.columns = try fields.required("columns")
                self.bounds = try fields.required("bounds")
                self.maxEdge = try fields.required("maxEdge")
                self.format = try fields.required("format")
                self.guides = try fields.required("guides")
                self.labels = try fields.required("labels")
            }
            public func encode(to encoder: Encoder) throws {
                var fields = AgentWriter(encoder)
                try fields.optional("printFormat", printFormat)
                try fields.optional("cells", cells)
                try fields.required("columns", columns)
                try fields.required("bounds", bounds)
                try fields.required("maxEdge", maxEdge)
                try fields.required("format", format)
                try fields.required("guides", guides)
                try fields.required("labels", labels)
            }
        }
        public var layouts: [String]?
        public var formats: Formats?
        public var cases: [AgentFixtureCase]?
        public var params: AgentMap<AgentValue>?
        public var document: AgentMap<AgentValue>?
        public var cover: Cover?
        public var preview: Preview?
        public init(layouts: [String]? = nil, formats: Formats? = nil, cases: [AgentFixtureCase]? = nil, params: AgentMap<AgentValue>? = nil, document: AgentMap<AgentValue>? = nil, cover: Cover? = nil, preview: Preview? = nil) {
            self.layouts = layouts
            self.formats = formats
            self.cases = cases
            self.params = params
            self.document = document
            self.cover = cover
            self.preview = preview
        }
        static let form = AgentForm(required: [], known: ["layouts", "formats", "cases", "params", "document", "cover", "preview"], isOpen: false)
        public init(from decoder: Decoder) throws {
            let fields = try AgentReader(decoder, Self.form)
            self.layouts = try fields.optional("layouts")
            self.formats = try fields.optional("formats")
            self.cases = try fields.optional("cases")
            self.params = try fields.optional("params")
            self.document = try fields.optional("document")
            self.cover = try fields.optional("cover")
            self.preview = try fields.optional("preview")
        }
        public func encode(to encoder: Encoder) throws {
            var fields = AgentWriter(encoder)
            try fields.optional("layouts", layouts)
            try fields.optional("formats", formats)
            try fields.optional("cases", cases)
            try fields.optional("params", params)
            try fields.optional("document", document)
            try fields.optional("cover", cover)
            try fields.optional("preview", preview)
        }
    }
    public var project: String
    public var cover: Bool
    public var includeTemplate: Bool?
    public var include: [Include]?
    public var expectedRevision: String?
    public var preview: Preview?
    public var inspect: Inspect?
    public var typescript: Bool?
    public var draft: Draft?
    public var fixtures: Fixtures?
    public init(project: String, includeTemplate: Bool? = nil, include: [Include]? = nil, expectedRevision: String? = nil, preview: Preview? = nil, inspect: Inspect? = nil, typescript: Bool? = nil, draft: Draft? = nil, fixtures: Fixtures? = nil, cover: Bool = false) {
        self.project = project
        self.cover = cover
        self.includeTemplate = includeTemplate
        self.include = include
        self.expectedRevision = expectedRevision
        self.preview = preview
        self.inspect = inspect
        self.typescript = typescript
        self.draft = draft
        self.fixtures = fixtures
    }
    static let form = AgentForm(required: ["project"], known: ["project", "cover", "includeTemplate", "include", "expectedRevision", "preview", "inspect", "typescript", "draft", "fixtures"], isOpen: false)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.project = try fields.required("project")
        self.cover = try fields.flag("cover")
        self.includeTemplate = try fields.optional("includeTemplate")
        self.include = try fields.optional("include")
        self.expectedRevision = try fields.optional("expectedRevision")
        self.preview = try fields.optional("preview")
        self.inspect = try fields.optional("inspect")
        self.typescript = try fields.optional("typescript")
        self.draft = try fields.optional("draft")
        self.fixtures = try fields.optional("fixtures")
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("project", project)
        try fields.flag("cover", cover)
        try fields.optional("includeTemplate", includeTemplate)
        try fields.optional("include", include)
        try fields.optional("expectedRevision", expectedRevision)
        try fields.optional("preview", preview)
        try fields.optional("inspect", inspect)
        try fields.optional("typescript", typescript)
        try fields.optional("draft", draft)
        try fields.optional("fixtures", fixtures)
    }
}

public struct CheckBookResult: AgentResult {
    public enum Image: Codable, Equatable, Sendable {
        public struct Page: Codable, Equatable, Sendable {
            public var width: Double
            public var height: Double
            public var widthMm: Double
            public var heightMm: Double
            public var bounds: AgentPreviewBounds
            public var spread: String
            public var side: AgentPrintSide
            public var page: AgentPageNumbers
            public var detail: AgentDetail?
            public var guides: Bool
            public var labels: Bool
            public var mimeType: AgentMimeType
            public var draft: Bool
            public var fixture: Bool
            /// What a later version adds, or docs/mcp.md alone describes.
            public var more: AgentMap<AgentValue>
            public init(width: Double, height: Double, widthMm: Double, heightMm: Double, bounds: AgentPreviewBounds, spread: String, side: AgentPrintSide, page: AgentPageNumbers, mimeType: AgentMimeType, detail: AgentDetail? = nil, guides: Bool = false, labels: Bool = false, draft: Bool = false, fixture: Bool = false, more: AgentMap<AgentValue> = [:]) {
                self.width = width
                self.height = height
                self.widthMm = widthMm
                self.heightMm = heightMm
                self.bounds = bounds
                self.spread = spread
                self.side = side
                self.page = page
                self.detail = detail
                self.guides = guides
                self.labels = labels
                self.mimeType = mimeType
                self.draft = draft
                self.fixture = fixture
                self.more = more
            }
            static let form = AgentForm(required: ["width", "height", "widthMm", "heightMm", "bounds", "spread", "side", "page", "mimeType"], known: ["width", "height", "widthMm", "heightMm", "bounds", "spread", "side", "page", "detail", "guides", "labels", "mimeType", "draft", "fixture"], isOpen: true)
            public init(from decoder: Decoder) throws {
                let fields = try AgentReader(decoder, Self.form)
                self.width = try fields.required("width")
                self.height = try fields.required("height")
                self.widthMm = try fields.required("widthMm")
                self.heightMm = try fields.required("heightMm")
                self.bounds = try fields.required("bounds")
                self.spread = try fields.required("spread")
                self.side = try fields.required("side")
                self.page = try fields.required("page")
                self.detail = try fields.optional("detail")
                self.guides = try fields.flag("guides")
                self.labels = try fields.flag("labels")
                self.mimeType = try fields.required("mimeType")
                self.draft = try fields.flag("draft")
                self.fixture = try fields.flag("fixture")
                more = try fields.rest()
            }
            public func encode(to encoder: Encoder) throws {
                var fields = AgentWriter(encoder)
                try fields.required("width", width)
                try fields.required("height", height)
                try fields.required("widthMm", widthMm)
                try fields.required("heightMm", heightMm)
                try fields.required("bounds", bounds)
                try fields.required("spread", spread)
                try fields.required("side", side)
                try fields.required("page", page)
                try fields.optional("detail", detail)
                try fields.flag("guides", guides)
                try fields.flag("labels", labels)
                try fields.required("mimeType", mimeType)
                try fields.flag("draft", draft)
                try fields.flag("fixture", fixture)
                try fields.rest(more)
            }
        }
        public struct Cover: Codable, Equatable, Sendable {
            public var interiorPages: Double
            public var previewPages: Double?
            public var width: Double
            public var height: Double
            public var widthMm: Double
            public var heightMm: Double
            public var bounds: AgentPreviewBounds
            public var detail: AgentDetail?
            public var guides: Bool
            public var labels: Bool
            public var mimeType: AgentMimeType
            public var draft: Bool
            public var fixture: Bool
            /// What a later version adds, or docs/mcp.md alone describes.
            public var more: AgentMap<AgentValue>
            public init(interiorPages: Double, width: Double, height: Double, widthMm: Double, heightMm: Double, bounds: AgentPreviewBounds, mimeType: AgentMimeType, previewPages: Double? = nil, detail: AgentDetail? = nil, guides: Bool = false, labels: Bool = false, draft: Bool = false, fixture: Bool = false, more: AgentMap<AgentValue> = [:]) {
                self.interiorPages = interiorPages
                self.previewPages = previewPages
                self.width = width
                self.height = height
                self.widthMm = widthMm
                self.heightMm = heightMm
                self.bounds = bounds
                self.detail = detail
                self.guides = guides
                self.labels = labels
                self.mimeType = mimeType
                self.draft = draft
                self.fixture = fixture
                self.more = more
            }
            static let form = AgentForm(required: ["cover", "interiorPages", "width", "height", "widthMm", "heightMm", "bounds", "mimeType"], known: ["cover", "interiorPages", "previewPages", "width", "height", "widthMm", "heightMm", "bounds", "detail", "guides", "labels", "mimeType", "draft", "fixture"], isOpen: true, constants: ["cover": .bool(true)])
            public init(from decoder: Decoder) throws {
                let fields = try AgentReader(decoder, Self.form)
                self.interiorPages = try fields.required("interiorPages")
                self.previewPages = try fields.optional("previewPages")
                self.width = try fields.required("width")
                self.height = try fields.required("height")
                self.widthMm = try fields.required("widthMm")
                self.heightMm = try fields.required("heightMm")
                self.bounds = try fields.required("bounds")
                self.detail = try fields.optional("detail")
                self.guides = try fields.flag("guides")
                self.labels = try fields.flag("labels")
                self.mimeType = try fields.required("mimeType")
                self.draft = try fields.flag("draft")
                self.fixture = try fields.flag("fixture")
                more = try fields.rest()
            }
            public func encode(to encoder: Encoder) throws {
                var fields = AgentWriter(encoder)
                try fields.required("cover", true)
                try fields.required("interiorPages", interiorPages)
                try fields.optional("previewPages", previewPages)
                try fields.required("width", width)
                try fields.required("height", height)
                try fields.required("widthMm", widthMm)
                try fields.required("heightMm", heightMm)
                try fields.required("bounds", bounds)
                try fields.optional("detail", detail)
                try fields.flag("guides", guides)
                try fields.flag("labels", labels)
                try fields.required("mimeType", mimeType)
                try fields.flag("draft", draft)
                try fields.flag("fixture", fixture)
                try fields.rest(more)
            }
        }
        public struct ContactSheet: Codable, Equatable, Sendable {
            public struct Banner: Codable, Equatable, Sendable {
                public var text: String
                public var height: Double
                /// What a later version adds, or docs/mcp.md alone describes.
                public var more: AgentMap<AgentValue>
                public init(text: String, height: Double, more: AgentMap<AgentValue> = [:]) {
                    self.text = text
                    self.height = height
                    self.more = more
                }
                static let form = AgentForm(required: ["text", "height"], known: ["text", "height"], isOpen: true)
                public init(from decoder: Decoder) throws {
                    let fields = try AgentReader(decoder, Self.form)
                    self.text = try fields.required("text")
                    self.height = try fields.required("height")
                    more = try fields.rest()
                }
                public func encode(to encoder: Encoder) throws {
                    var fields = AgentWriter(encoder)
                    try fields.required("text", text)
                    try fields.required("height", height)
                    try fields.rest(more)
                }
            }
            public struct Cell: Codable, Equatable, Sendable {
                public var width: Double
                public var height: Double
                public var widthMm: Double
                public var heightMm: Double
                public var bounds: AgentPreviewBounds
                public var spread: String
                public var side: AgentPrintSide
                public var page: AgentPageNumbers
                public var detail: AgentDetail?
                public var guides: Bool
                public var labels: Bool
                public var x: Double
                public var y: Double
                public var label: String
                /// What a later version adds, or docs/mcp.md alone describes.
                public var more: AgentMap<AgentValue>
                public init(width: Double, height: Double, widthMm: Double, heightMm: Double, bounds: AgentPreviewBounds, spread: String, side: AgentPrintSide, page: AgentPageNumbers, x: Double, y: Double, label: String, detail: AgentDetail? = nil, guides: Bool = false, labels: Bool = false, more: AgentMap<AgentValue> = [:]) {
                    self.width = width
                    self.height = height
                    self.widthMm = widthMm
                    self.heightMm = heightMm
                    self.bounds = bounds
                    self.spread = spread
                    self.side = side
                    self.page = page
                    self.detail = detail
                    self.guides = guides
                    self.labels = labels
                    self.x = x
                    self.y = y
                    self.label = label
                    self.more = more
                }
                static let form = AgentForm(required: ["width", "height", "widthMm", "heightMm", "bounds", "spread", "side", "page", "x", "y", "label"], known: ["width", "height", "widthMm", "heightMm", "bounds", "spread", "side", "page", "detail", "guides", "labels", "x", "y", "label"], isOpen: true)
                public init(from decoder: Decoder) throws {
                    let fields = try AgentReader(decoder, Self.form)
                    self.width = try fields.required("width")
                    self.height = try fields.required("height")
                    self.widthMm = try fields.required("widthMm")
                    self.heightMm = try fields.required("heightMm")
                    self.bounds = try fields.required("bounds")
                    self.spread = try fields.required("spread")
                    self.side = try fields.required("side")
                    self.page = try fields.required("page")
                    self.detail = try fields.optional("detail")
                    self.guides = try fields.flag("guides")
                    self.labels = try fields.flag("labels")
                    self.x = try fields.required("x")
                    self.y = try fields.required("y")
                    self.label = try fields.required("label")
                    more = try fields.rest()
                }
                public func encode(to encoder: Encoder) throws {
                    var fields = AgentWriter(encoder)
                    try fields.required("width", width)
                    try fields.required("height", height)
                    try fields.required("widthMm", widthMm)
                    try fields.required("heightMm", heightMm)
                    try fields.required("bounds", bounds)
                    try fields.required("spread", spread)
                    try fields.required("side", side)
                    try fields.required("page", page)
                    try fields.optional("detail", detail)
                    try fields.flag("guides", guides)
                    try fields.flag("labels", labels)
                    try fields.required("x", x)
                    try fields.required("y", y)
                    try fields.required("label", label)
                    try fields.rest(more)
                }
            }
            public var width: Double
            public var height: Double
            public var bounds: AgentPreviewBounds
            public var columns: Double
            public var banner: Banner?
            public var guides: Bool
            public var labels: Bool
            public var cells: [Cell]
            public var mimeType: AgentMimeType
            public var draft: Bool
            public var fixture: Bool
            /// What a later version adds, or docs/mcp.md alone describes.
            public var more: AgentMap<AgentValue>
            public init(width: Double, height: Double, bounds: AgentPreviewBounds, columns: Double, cells: [Cell], mimeType: AgentMimeType, banner: Banner? = nil, guides: Bool = false, labels: Bool = false, draft: Bool = false, fixture: Bool = false, more: AgentMap<AgentValue> = [:]) {
                self.width = width
                self.height = height
                self.bounds = bounds
                self.columns = columns
                self.banner = banner
                self.guides = guides
                self.labels = labels
                self.cells = cells
                self.mimeType = mimeType
                self.draft = draft
                self.fixture = fixture
                self.more = more
            }
            static let form = AgentForm(required: ["kind", "width", "height", "bounds", "columns", "cells", "mimeType"], known: ["kind", "width", "height", "bounds", "columns", "banner", "guides", "labels", "cells", "mimeType", "draft", "fixture"], isOpen: true, constants: ["kind": .text("contact-sheet")])
            public init(from decoder: Decoder) throws {
                let fields = try AgentReader(decoder, Self.form)
                self.width = try fields.required("width")
                self.height = try fields.required("height")
                self.bounds = try fields.required("bounds")
                self.columns = try fields.required("columns")
                self.banner = try fields.optional("banner")
                self.guides = try fields.flag("guides")
                self.labels = try fields.flag("labels")
                self.cells = try fields.required("cells")
                self.mimeType = try fields.required("mimeType")
                self.draft = try fields.flag("draft")
                self.fixture = try fields.flag("fixture")
                more = try fields.rest()
            }
            public func encode(to encoder: Encoder) throws {
                var fields = AgentWriter(encoder)
                try fields.required("kind", "contact-sheet")
                try fields.required("width", width)
                try fields.required("height", height)
                try fields.required("bounds", bounds)
                try fields.required("columns", columns)
                try fields.optional("banner", banner)
                try fields.flag("guides", guides)
                try fields.flag("labels", labels)
                try fields.required("cells", cells)
                try fields.required("mimeType", mimeType)
                try fields.flag("draft", draft)
                try fields.flag("fixture", fixture)
                try fields.rest(more)
            }
        }
        public struct Picker: Codable, Equatable, Sendable {
            public enum Picker: String, Codable, CaseIterable, Sendable { case choice, choices, component }
            public struct Variant: Codable, Equatable, Sendable {
                public var id: String
                public var label: String
                public var variant: AgentMap<AgentValue>
                /// What a later version adds, or docs/mcp.md alone describes.
                public var more: AgentMap<AgentValue>
                public init(id: String, label: String, variant: AgentMap<AgentValue>, more: AgentMap<AgentValue> = [:]) {
                    self.id = id
                    self.label = label
                    self.variant = variant
                    self.more = more
                }
                static let form = AgentForm(required: ["id", "label", "variant"], known: ["id", "label", "variant"], isOpen: true)
                public init(from decoder: Decoder) throws {
                    let fields = try AgentReader(decoder, Self.form)
                    self.id = try fields.required("id")
                    self.label = try fields.required("label")
                    self.variant = try fields.required("variant")
                    more = try fields.rest()
                }
                public func encode(to encoder: Encoder) throws {
                    var fields = AgentWriter(encoder)
                    try fields.required("id", id)
                    try fields.required("label", label)
                    try fields.required("variant", variant)
                    try fields.rest(more)
                }
            }
            public var width: Double
            public var height: Double
            public var spread: String
            public var page: AgentPageSide?
            public var family: String
            public var picker: Picker
            public var variants: [Variant]
            public var current: String
            public var chosen: String?
            public var notices: [String]?
            public var mimeType: AgentMimeType
            public var draft: Bool
            public var fixture: Bool
            /// What a later version adds, or docs/mcp.md alone describes.
            public var more: AgentMap<AgentValue>
            public init(width: Double, height: Double, spread: String, family: String, picker: Picker, variants: [Variant], current: String, mimeType: AgentMimeType, page: AgentPageSide? = nil, chosen: String? = nil, notices: [String]? = nil, draft: Bool = false, fixture: Bool = false, more: AgentMap<AgentValue> = [:]) {
                self.width = width
                self.height = height
                self.spread = spread
                self.page = page
                self.family = family
                self.picker = picker
                self.variants = variants
                self.current = current
                self.chosen = chosen
                self.notices = notices
                self.mimeType = mimeType
                self.draft = draft
                self.fixture = fixture
                self.more = more
            }
            static let form = AgentForm(required: ["kind", "width", "height", "spread", "family", "picker", "variants", "current", "mimeType"], known: ["kind", "width", "height", "spread", "page", "family", "picker", "variants", "current", "chosen", "notices", "mimeType", "draft", "fixture"], isOpen: true, constants: ["kind": .text("picker")])
            public init(from decoder: Decoder) throws {
                let fields = try AgentReader(decoder, Self.form)
                self.width = try fields.required("width")
                self.height = try fields.required("height")
                self.spread = try fields.required("spread")
                self.page = try fields.optional("page")
                self.family = try fields.required("family")
                self.picker = try fields.required("picker")
                self.variants = try fields.required("variants")
                self.current = try fields.required("current")
                self.chosen = try fields.optional("chosen")
                self.notices = try fields.optional("notices")
                self.mimeType = try fields.required("mimeType")
                self.draft = try fields.flag("draft")
                self.fixture = try fields.flag("fixture")
                more = try fields.rest()
            }
            public func encode(to encoder: Encoder) throws {
                var fields = AgentWriter(encoder)
                try fields.required("kind", "picker")
                try fields.required("width", width)
                try fields.required("height", height)
                try fields.required("spread", spread)
                try fields.optional("page", page)
                try fields.required("family", family)
                try fields.required("picker", picker)
                try fields.required("variants", variants)
                try fields.required("current", current)
                try fields.optional("chosen", chosen)
                try fields.optional("notices", notices)
                try fields.required("mimeType", mimeType)
                try fields.flag("draft", draft)
                try fields.flag("fixture", fixture)
                try fields.rest(more)
            }
        }
        case page(Page)
        case cover(Cover)
        case contactSheet(ContactSheet)
        case picker(Picker)
        public init(from decoder: Decoder) throws {
            let value = try AgentValue(from: decoder).value
            if Page.form.fits(value) { self = .page(try Page(from: decoder)); return }
            if Cover.form.fits(value) { self = .cover(try Cover(from: decoder)); return }
            if ContactSheet.form.fits(value) { self = .contactSheet(try ContactSheet(from: decoder)); return }
            if Picker.form.fits(value) { self = .picker(try Picker(from: decoder)); return }
            throw AgentShapeError("image")
        }
        public func encode(to encoder: Encoder) throws {
            switch self {
            case .page(let value): try value.encode(to: encoder)
            case .cover(let value): try value.encode(to: encoder)
            case .contactSheet(let value): try value.encode(to: encoder)
            case .picker(let value): try value.encode(to: encoder)
            }
        }
    }
    public struct Typecheck: Codable, Equatable, Sendable {
        public var files: [String]
        public var totalDiagnostics: Double
        public var truncated: Bool
        public var elapsedMs: Double
        /// What a later version adds, or docs/mcp.md alone describes.
        public var more: AgentMap<AgentValue>
        public init(files: [String], totalDiagnostics: Double, truncated: Bool, elapsedMs: Double, more: AgentMap<AgentValue> = [:]) {
            self.files = files
            self.totalDiagnostics = totalDiagnostics
            self.truncated = truncated
            self.elapsedMs = elapsedMs
            self.more = more
        }
        static let form = AgentForm(required: ["files", "totalDiagnostics", "truncated", "elapsedMs"], known: ["files", "totalDiagnostics", "truncated", "elapsedMs"], isOpen: true)
        public init(from decoder: Decoder) throws {
            let fields = try AgentReader(decoder, Self.form)
            self.files = try fields.required("files")
            self.totalDiagnostics = try fields.required("totalDiagnostics")
            self.truncated = try fields.required("truncated")
            self.elapsedMs = try fields.required("elapsedMs")
            more = try fields.rest()
        }
        public func encode(to encoder: Encoder) throws {
            var fields = AgentWriter(encoder)
            try fields.required("files", files)
            try fields.required("totalDiagnostics", totalDiagnostics)
            try fields.required("truncated", truncated)
            try fields.required("elapsedMs", elapsedMs)
            try fields.rest(more)
        }
    }
    public struct Draft: Codable, Equatable, Sendable {
        public struct Template: Codable, Equatable, Sendable {
            public var folder: String
            public var replaced: [String]
            public var added: [String]
            /// What a later version adds, or docs/mcp.md alone describes.
            public var more: AgentMap<AgentValue>
            public init(folder: String, replaced: [String], added: [String], more: AgentMap<AgentValue> = [:]) {
                self.folder = folder
                self.replaced = replaced
                self.added = added
                self.more = more
            }
            static let form = AgentForm(required: ["folder", "replaced", "added"], known: ["folder", "replaced", "added"], isOpen: true)
            public init(from decoder: Decoder) throws {
                let fields = try AgentReader(decoder, Self.form)
                self.folder = try fields.required("folder")
                self.replaced = try fields.required("replaced")
                self.added = try fields.required("added")
                more = try fields.rest()
            }
            public func encode(to encoder: Encoder) throws {
                var fields = AgentWriter(encoder)
                try fields.required("folder", folder)
                try fields.required("replaced", replaced)
                try fields.required("added", added)
                try fields.rest(more)
            }
        }
        public var applied: Bool
        public var changes: [String]?
        public var unchanged: [String]?
        public var affectedSpreads: [String]?
        public var affectedSpreadCount: Double?
        public var renumbered: String?
        public var affectedCover: Bool
        public var references: AgentMap<String>?
        public var reflow: Bool?
        public var template: Template?
        /// What a later version adds, or docs/mcp.md alone describes.
        public var more: AgentMap<AgentValue>
        public init(applied: Bool, changes: [String]? = nil, unchanged: [String]? = nil, affectedSpreads: [String]? = nil, affectedSpreadCount: Double? = nil, renumbered: String? = nil, references: AgentMap<String>? = nil, reflow: Bool? = nil, template: Template? = nil, affectedCover: Bool = false, more: AgentMap<AgentValue> = [:]) {
            self.applied = applied
            self.changes = changes
            self.unchanged = unchanged
            self.affectedSpreads = affectedSpreads
            self.affectedSpreadCount = affectedSpreadCount
            self.renumbered = renumbered
            self.affectedCover = affectedCover
            self.references = references
            self.reflow = reflow
            self.template = template
            self.more = more
        }
        static let form = AgentForm(required: ["applied", "committed"], known: ["applied", "committed", "changes", "unchanged", "affectedSpreads", "affectedSpreadCount", "renumbered", "affectedCover", "references", "reflow", "template"], isOpen: true, constants: ["committed": .bool(false)])
        public init(from decoder: Decoder) throws {
            let fields = try AgentReader(decoder, Self.form)
            self.applied = try fields.required("applied")
            self.changes = try fields.optional("changes")
            self.unchanged = try fields.optional("unchanged")
            self.affectedSpreads = try fields.optional("affectedSpreads")
            self.affectedSpreadCount = try fields.optional("affectedSpreadCount")
            self.renumbered = try fields.optional("renumbered")
            self.affectedCover = try fields.flag("affectedCover")
            self.references = try fields.optional("references")
            self.reflow = try fields.optional("reflow")
            self.template = try fields.optional("template")
            more = try fields.rest()
        }
        public func encode(to encoder: Encoder) throws {
            var fields = AgentWriter(encoder)
            try fields.required("applied", applied)
            try fields.required("committed", false)
            try fields.optional("changes", changes)
            try fields.optional("unchanged", unchanged)
            try fields.optional("affectedSpreads", affectedSpreads)
            try fields.optional("affectedSpreadCount", affectedSpreadCount)
            try fields.optional("renumbered", renumbered)
            try fields.flag("affectedCover", affectedCover)
            try fields.optional("references", references)
            try fields.optional("reflow", reflow)
            try fields.optional("template", template)
            try fields.rest(more)
        }
    }
    public var state: AgentState
    public var revision: String?
    public var diagnostics: [AgentDiagnostic]
    public var checks: AgentChecks
    public var superseded: AgentSuperseded?
    public var image: Image?
    public var typecheck: Typecheck?
    public var draft: Draft?
    public var fixtures: AgentMap<AgentValue>?
    public var revisionMoved: AgentRevisionMoved?
    public var notice: String?
    /// What a later version adds, or docs/mcp.md alone describes.
    public var more: AgentMap<AgentValue>
    public init(state: AgentState, revision: String?, diagnostics: [AgentDiagnostic], checks: AgentChecks, superseded: AgentSuperseded? = nil, image: Image? = nil, typecheck: Typecheck? = nil, draft: Draft? = nil, fixtures: AgentMap<AgentValue>? = nil, revisionMoved: AgentRevisionMoved? = nil, notice: String? = nil, more: AgentMap<AgentValue> = [:]) {
        self.state = state
        self.revision = revision
        self.diagnostics = diagnostics
        self.checks = checks
        self.superseded = superseded
        self.image = image
        self.typecheck = typecheck
        self.draft = draft
        self.fixtures = fixtures
        self.revisionMoved = revisionMoved
        self.notice = notice
        self.more = more
    }
    static let form = AgentForm(required: ["state", "revision", "diagnostics", "checks"], known: ["state", "revision", "diagnostics", "checks", "superseded", "image", "typecheck", "draft", "fixtures", "revisionMoved", "notice"], isOpen: true)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.state = try fields.required("state")
        self.revision = try fields.required("revision")
        self.diagnostics = try fields.required("diagnostics")
        self.checks = try fields.required("checks")
        self.superseded = try fields.optional("superseded")
        self.image = try fields.optional("image")
        self.typecheck = try fields.optional("typecheck")
        self.draft = try fields.optional("draft")
        self.fixtures = try fields.optional("fixtures")
        self.revisionMoved = try fields.optional("revisionMoved")
        self.notice = try fields.optional("notice")
        more = try fields.rest()
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("state", state)
        try fields.required("revision", revision)
        try fields.required("diagnostics", diagnostics)
        try fields.required("checks", checks)
        try fields.optional("superseded", superseded)
        try fields.optional("image", image)
        try fields.optional("typecheck", typecheck)
        try fields.optional("draft", draft)
        try fields.optional("fixtures", fixtures)
        try fields.optional("revisionMoved", revisionMoved)
        try fields.optional("notice", notice)
        try fields.rest(more)
    }
}

public struct ApplyBookChangesArguments: Codable, Equatable, Sendable {
    public var project: String
    public var expectedRevision: String
    public var idempotencyKey: String
    public var label: String
    public var operations: [AgentValue]
    public var dryRun: Bool
    public var convert: AgentConvert?
    public init(project: String, expectedRevision: String, idempotencyKey: String, label: String, operations: [AgentValue], dryRun: Bool, convert: AgentConvert? = nil) {
        self.project = project
        self.expectedRevision = expectedRevision
        self.idempotencyKey = idempotencyKey
        self.label = label
        self.operations = operations
        self.dryRun = dryRun
        self.convert = convert
    }
    static let form = AgentForm(required: ["project", "expectedRevision", "idempotencyKey", "label", "operations", "dryRun"], known: ["project", "expectedRevision", "idempotencyKey", "label", "operations", "dryRun", "convert"], isOpen: false)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.project = try fields.required("project")
        self.expectedRevision = try fields.required("expectedRevision")
        self.idempotencyKey = try fields.required("idempotencyKey")
        self.label = try fields.required("label")
        self.operations = try fields.required("operations")
        self.dryRun = try fields.required("dryRun")
        self.convert = try fields.optional("convert")
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("project", project)
        try fields.required("expectedRevision", expectedRevision)
        try fields.required("idempotencyKey", idempotencyKey)
        try fields.required("label", label)
        try fields.required("operations", operations)
        try fields.required("dryRun", dryRun)
        try fields.optional("convert", convert)
    }
}

public struct ApplyBookChangesResult: AgentResult {
    public var state: AgentState
    public var revision: String?
    public var committed: AgentCommitted
    public var dryRun: Bool?
    public var changes: [String]?
    public var unchanged: [String]?
    public var affectedSpreads: [String]?
    public var affectedSpreadCount: Double?
    public var renumbered: String?
    public var affectedCover: Bool
    public var references: AgentMap<String>?
    public var reflow: Bool?
    public var revisionMoved: AgentRevisionMoved?
    public var replayed: Bool
    public var checkpointId: AgentNullable<String>?
    public var requestFingerprint: String?
    public var history: AgentHistory?
    public var notice: String?
    /// What a later version adds, or docs/mcp.md alone describes.
    public var more: AgentMap<AgentValue>
    public init(state: AgentState, revision: String?, committed: AgentCommitted, dryRun: Bool? = nil, changes: [String]? = nil, unchanged: [String]? = nil, affectedSpreads: [String]? = nil, affectedSpreadCount: Double? = nil, renumbered: String? = nil, references: AgentMap<String>? = nil, reflow: Bool? = nil, revisionMoved: AgentRevisionMoved? = nil, checkpointId: AgentNullable<String>? = nil, requestFingerprint: String? = nil, history: AgentHistory? = nil, notice: String? = nil, affectedCover: Bool = false, replayed: Bool = false, more: AgentMap<AgentValue> = [:]) {
        self.state = state
        self.revision = revision
        self.committed = committed
        self.dryRun = dryRun
        self.changes = changes
        self.unchanged = unchanged
        self.affectedSpreads = affectedSpreads
        self.affectedSpreadCount = affectedSpreadCount
        self.renumbered = renumbered
        self.affectedCover = affectedCover
        self.references = references
        self.reflow = reflow
        self.revisionMoved = revisionMoved
        self.replayed = replayed
        self.checkpointId = checkpointId
        self.requestFingerprint = requestFingerprint
        self.history = history
        self.notice = notice
        self.more = more
    }
    static let form = AgentForm(required: ["state", "revision", "committed"], known: ["state", "revision", "committed", "dryRun", "changes", "unchanged", "affectedSpreads", "affectedSpreadCount", "renumbered", "affectedCover", "references", "reflow", "revisionMoved", "replayed", "checkpointId", "requestFingerprint", "history", "notice"], isOpen: true)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.state = try fields.required("state")
        self.revision = try fields.required("revision")
        self.committed = try fields.required("committed")
        self.dryRun = try fields.optional("dryRun")
        self.changes = try fields.optional("changes")
        self.unchanged = try fields.optional("unchanged")
        self.affectedSpreads = try fields.optional("affectedSpreads")
        self.affectedSpreadCount = try fields.optional("affectedSpreadCount")
        self.renumbered = try fields.optional("renumbered")
        self.affectedCover = try fields.flag("affectedCover")
        self.references = try fields.optional("references")
        self.reflow = try fields.optional("reflow")
        self.revisionMoved = try fields.optional("revisionMoved")
        self.replayed = try fields.flag("replayed")
        self.checkpointId = try fields.optional("checkpointId")
        self.requestFingerprint = try fields.optional("requestFingerprint")
        self.history = try fields.optional("history")
        self.notice = try fields.optional("notice")
        more = try fields.rest()
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("state", state)
        try fields.required("revision", revision)
        try fields.required("committed", committed)
        try fields.optional("dryRun", dryRun)
        try fields.optional("changes", changes)
        try fields.optional("unchanged", unchanged)
        try fields.optional("affectedSpreads", affectedSpreads)
        try fields.optional("affectedSpreadCount", affectedSpreadCount)
        try fields.optional("renumbered", renumbered)
        try fields.flag("affectedCover", affectedCover)
        try fields.optional("references", references)
        try fields.optional("reflow", reflow)
        try fields.optional("revisionMoved", revisionMoved)
        try fields.flag("replayed", replayed)
        try fields.optional("checkpointId", checkpointId)
        try fields.optional("requestFingerprint", requestFingerprint)
        try fields.optional("history", history)
        try fields.optional("notice", notice)
        try fields.rest(more)
    }
}

public struct ListBookCheckpointsArguments: Codable, Equatable, Sendable {
    public enum Include: String, Codable, CaseIterable, Sendable { case changes }
    public var project: String
    public var idempotencyKey: String?
    public var cursor: String?
    public var limit: Int
    public var include: [Include]?
    public init(project: String, limit: Int, idempotencyKey: String? = nil, cursor: String? = nil, include: [Include]? = nil) {
        self.project = project
        self.idempotencyKey = idempotencyKey
        self.cursor = cursor
        self.limit = limit
        self.include = include
    }
    static let form = AgentForm(required: ["project", "limit"], known: ["project", "idempotencyKey", "cursor", "limit", "include"], isOpen: false)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.project = try fields.required("project")
        self.idempotencyKey = try fields.optional("idempotencyKey")
        self.cursor = try fields.optional("cursor")
        self.limit = try fields.required("limit")
        self.include = try fields.optional("include")
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("project", project)
        try fields.optional("idempotencyKey", idempotencyKey)
        try fields.optional("cursor", cursor)
        try fields.required("limit", limit)
        try fields.optional("include", include)
    }
}

public struct ListBookCheckpointsResult: AgentResult {
    public struct Checkpoint: Codable, Equatable, Sendable {
        public enum Origin: String, Codable, CaseIterable, Sendable { case app, mcp }
        public struct Mcp: Codable, Equatable, Sendable {
            public var tool: String
            public var idempotencyKey: String
            public var requestFingerprint: String
            public var session: String
            /// What a later version adds, or docs/mcp.md alone describes.
            public var more: AgentMap<AgentValue>
            public init(tool: String, idempotencyKey: String, requestFingerprint: String, session: String, more: AgentMap<AgentValue> = [:]) {
                self.tool = tool
                self.idempotencyKey = idempotencyKey
                self.requestFingerprint = requestFingerprint
                self.session = session
                self.more = more
            }
            static let form = AgentForm(required: ["tool", "idempotencyKey", "requestFingerprint", "session"], known: ["tool", "idempotencyKey", "requestFingerprint", "session"], isOpen: true)
            public init(from decoder: Decoder) throws {
                let fields = try AgentReader(decoder, Self.form)
                self.tool = try fields.required("tool")
                self.idempotencyKey = try fields.required("idempotencyKey")
                self.requestFingerprint = try fields.required("requestFingerprint")
                self.session = try fields.required("session")
                more = try fields.rest()
            }
            public func encode(to encoder: Encoder) throws {
                var fields = AgentWriter(encoder)
                try fields.required("tool", tool)
                try fields.required("idempotencyKey", idempotencyKey)
                try fields.required("requestFingerprint", requestFingerprint)
                try fields.required("session", session)
                try fields.rest(more)
            }
        }
        public var checkpointId: String
        public var time: String
        public var origin: Origin
        public var label: String
        public var changed: [String]
        public var changedOutsideBefore: [String]?
        public var mcp: Mcp?
        /// What a later version adds, or docs/mcp.md alone describes.
        public var more: AgentMap<AgentValue>
        public init(checkpointId: String, time: String, origin: Origin, label: String, changed: [String], changedOutsideBefore: [String]? = nil, mcp: Mcp? = nil, more: AgentMap<AgentValue> = [:]) {
            self.checkpointId = checkpointId
            self.time = time
            self.origin = origin
            self.label = label
            self.changed = changed
            self.changedOutsideBefore = changedOutsideBefore
            self.mcp = mcp
            self.more = more
        }
        static let form = AgentForm(required: ["checkpointId", "time", "origin", "label", "changed"], known: ["checkpointId", "time", "origin", "label", "changed", "changedOutsideBefore", "mcp"], isOpen: true)
        public init(from decoder: Decoder) throws {
            let fields = try AgentReader(decoder, Self.form)
            self.checkpointId = try fields.required("checkpointId")
            self.time = try fields.required("time")
            self.origin = try fields.required("origin")
            self.label = try fields.required("label")
            self.changed = try fields.required("changed")
            self.changedOutsideBefore = try fields.optional("changedOutsideBefore")
            self.mcp = try fields.optional("mcp")
            more = try fields.rest()
        }
        public func encode(to encoder: Encoder) throws {
            var fields = AgentWriter(encoder)
            try fields.required("checkpointId", checkpointId)
            try fields.required("time", time)
            try fields.required("origin", origin)
            try fields.required("label", label)
            try fields.required("changed", changed)
            try fields.optional("changedOutsideBefore", changedOutsideBefore)
            try fields.optional("mcp", mcp)
            try fields.rest(more)
        }
    }
    public var project: String
    public var checkpoints: [Checkpoint]
    public var nextCursor: String?
    public var retained: Double?
    public var oldest: AgentNullable<String>?
    public var unreadable: Double?
    public var changedOutsideSinceLatest: [String]
    /// What a later version adds, or docs/mcp.md alone describes.
    public var more: AgentMap<AgentValue>
    public init(project: String, checkpoints: [Checkpoint], nextCursor: String?, changedOutsideSinceLatest: [String], retained: Double? = nil, oldest: AgentNullable<String>? = nil, unreadable: Double? = nil, more: AgentMap<AgentValue> = [:]) {
        self.project = project
        self.checkpoints = checkpoints
        self.nextCursor = nextCursor
        self.retained = retained
        self.oldest = oldest
        self.unreadable = unreadable
        self.changedOutsideSinceLatest = changedOutsideSinceLatest
        self.more = more
    }
    static let form = AgentForm(required: ["project", "checkpoints", "nextCursor", "changedOutsideSinceLatest"], known: ["project", "checkpoints", "nextCursor", "retained", "oldest", "unreadable", "changedOutsideSinceLatest"], isOpen: true)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.project = try fields.required("project")
        self.checkpoints = try fields.required("checkpoints")
        self.nextCursor = try fields.required("nextCursor")
        self.retained = try fields.optional("retained")
        self.oldest = try fields.optional("oldest")
        self.unreadable = try fields.optional("unreadable")
        self.changedOutsideSinceLatest = try fields.required("changedOutsideSinceLatest")
        more = try fields.rest()
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("project", project)
        try fields.required("checkpoints", checkpoints)
        try fields.required("nextCursor", nextCursor)
        try fields.optional("retained", retained)
        try fields.optional("oldest", oldest)
        try fields.optional("unreadable", unreadable)
        try fields.required("changedOutsideSinceLatest", changedOutsideSinceLatest)
        try fields.rest(more)
    }
}

public struct RebuildDependenciesArguments: Codable, Equatable, Sendable {
    public var project: String
    public init(project: String) {
        self.project = project
    }
    static let form = AgentForm(required: ["project"], known: ["project"], isOpen: false)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.project = try fields.required("project")
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("project", project)
    }
}

public struct RebuildDependenciesResult: AgentResult {
    public enum State: String, Codable, CaseIterable, Sendable { case ready, installing }
    public var state: State
    public var project: String
    public var packages: AgentMap<String>?
    public var imports: [String]?
    public var untyped: [String]?
    public var reused: Bool?
    public var lockfileUpdated: Bool?
    public var leftoverNodeModules: Bool?
    public var notice: String?
    /// What a later version adds, or docs/mcp.md alone describes.
    public var more: AgentMap<AgentValue>
    public init(state: State, project: String, packages: AgentMap<String>? = nil, imports: [String]? = nil, untyped: [String]? = nil, reused: Bool? = nil, lockfileUpdated: Bool? = nil, leftoverNodeModules: Bool? = nil, notice: String? = nil, more: AgentMap<AgentValue> = [:]) {
        self.state = state
        self.project = project
        self.packages = packages
        self.imports = imports
        self.untyped = untyped
        self.reused = reused
        self.lockfileUpdated = lockfileUpdated
        self.leftoverNodeModules = leftoverNodeModules
        self.notice = notice
        self.more = more
    }
    static let form = AgentForm(required: ["state", "project"], known: ["state", "project", "packages", "imports", "untyped", "reused", "lockfileUpdated", "leftoverNodeModules", "notice"], isOpen: true)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.state = try fields.required("state")
        self.project = try fields.required("project")
        self.packages = try fields.optional("packages")
        self.imports = try fields.optional("imports")
        self.untyped = try fields.optional("untyped")
        self.reused = try fields.optional("reused")
        self.lockfileUpdated = try fields.optional("lockfileUpdated")
        self.leftoverNodeModules = try fields.optional("leftoverNodeModules")
        self.notice = try fields.optional("notice")
        more = try fields.rest()
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("state", state)
        try fields.required("project", project)
        try fields.optional("packages", packages)
        try fields.optional("imports", imports)
        try fields.optional("untyped", untyped)
        try fields.optional("reused", reused)
        try fields.optional("lockfileUpdated", lockfileUpdated)
        try fields.optional("leftoverNodeModules", leftoverNodeModules)
        try fields.optional("notice", notice)
        try fields.rest(more)
    }
}

public struct ListLibraryTemplatesArguments: Codable, Equatable, Sendable {
    public init() {
    }
    static let form = AgentForm(required: [], known: [], isOpen: false)
    public init(from decoder: Decoder) throws {
        _ = try AgentReader(decoder, Self.form)
    }
    public func encode(to encoder: Encoder) throws {
        let fields = AgentWriter(encoder)
        _ = fields
    }
}

public struct ListLibraryTemplatesResult: AgentResult {
    public struct Template: Codable, Equatable, Sendable {
        public enum Shape: String, Codable, CaseIterable, Sendable { case Square, Landscape, Portrait }
        public struct Package: Codable, Equatable, Sendable {
            public var name: String
            public var version: String
            public var license: String
            /// What a later version adds, or docs/mcp.md alone describes.
            public var more: AgentMap<AgentValue>
            public init(name: String, version: String, license: String, more: AgentMap<AgentValue> = [:]) {
                self.name = name
                self.version = version
                self.license = license
                self.more = more
            }
            static let form = AgentForm(required: ["name", "version", "license"], known: ["name", "version", "license"], isOpen: true)
            public init(from decoder: Decoder) throws {
                let fields = try AgentReader(decoder, Self.form)
                self.name = try fields.required("name")
                self.version = try fields.required("version")
                self.license = try fields.required("license")
                more = try fields.rest()
            }
            public func encode(to encoder: Encoder) throws {
                var fields = AgentWriter(encoder)
                try fields.required("name", name)
                try fields.required("version", version)
                try fields.required("license", license)
                try fields.rest(more)
            }
        }
        public enum NetworkTrust: String, Codable, CaseIterable, Sendable { case builtIn = "built-in", allowed }
        public var id: String
        public var version: String
        public var label: String
        public var description: String?
        public var source: AgentTemplateSource
        public var replacesBuiltIn: Bool?
        public var hash: String
        public var importedAt: String?
        public var formats: [String]
        public var layouts: [String]
        public var openingSpreads: Double
        public var shape: Shape?
        public var packages: [Package]?
        public var network: [String]?
        public var networkTrust: NetworkTrust?
        public var unavailable: String?
        /// What a later version adds, or docs/mcp.md alone describes.
        public var more: AgentMap<AgentValue>
        public init(id: String, version: String, label: String, source: AgentTemplateSource, hash: String, formats: [String], layouts: [String], openingSpreads: Double, description: String? = nil, replacesBuiltIn: Bool? = nil, importedAt: String? = nil, shape: Shape? = nil, packages: [Package]? = nil, network: [String]? = nil, networkTrust: NetworkTrust? = nil, unavailable: String? = nil, more: AgentMap<AgentValue> = [:]) {
            self.id = id
            self.version = version
            self.label = label
            self.description = description
            self.source = source
            self.replacesBuiltIn = replacesBuiltIn
            self.hash = hash
            self.importedAt = importedAt
            self.formats = formats
            self.layouts = layouts
            self.openingSpreads = openingSpreads
            self.shape = shape
            self.packages = packages
            self.network = network
            self.networkTrust = networkTrust
            self.unavailable = unavailable
            self.more = more
        }
        static let form = AgentForm(required: ["id", "version", "label", "source", "hash", "formats", "layouts", "openingSpreads"], known: ["id", "version", "label", "description", "source", "replacesBuiltIn", "hash", "importedAt", "formats", "layouts", "openingSpreads", "shape", "packages", "network", "networkTrust", "unavailable"], isOpen: true)
        public init(from decoder: Decoder) throws {
            let fields = try AgentReader(decoder, Self.form)
            self.id = try fields.required("id")
            self.version = try fields.required("version")
            self.label = try fields.required("label")
            self.description = try fields.optional("description")
            self.source = try fields.required("source")
            self.replacesBuiltIn = try fields.optional("replacesBuiltIn")
            self.hash = try fields.required("hash")
            self.importedAt = try fields.optional("importedAt")
            self.formats = try fields.required("formats")
            self.layouts = try fields.required("layouts")
            self.openingSpreads = try fields.required("openingSpreads")
            self.shape = try fields.optional("shape")
            self.packages = try fields.optional("packages")
            self.network = try fields.optional("network")
            self.networkTrust = try fields.optional("networkTrust")
            self.unavailable = try fields.optional("unavailable")
            more = try fields.rest()
        }
        public func encode(to encoder: Encoder) throws {
            var fields = AgentWriter(encoder)
            try fields.required("id", id)
            try fields.required("version", version)
            try fields.required("label", label)
            try fields.optional("description", description)
            try fields.required("source", source)
            try fields.optional("replacesBuiltIn", replacesBuiltIn)
            try fields.required("hash", hash)
            try fields.optional("importedAt", importedAt)
            try fields.required("formats", formats)
            try fields.required("layouts", layouts)
            try fields.required("openingSpreads", openingSpreads)
            try fields.optional("shape", shape)
            try fields.optional("packages", packages)
            try fields.optional("network", network)
            try fields.optional("networkTrust", networkTrust)
            try fields.optional("unavailable", unavailable)
            try fields.rest(more)
        }
    }
    public var templates: [Template]
    /// What a later version adds, or docs/mcp.md alone describes.
    public var more: AgentMap<AgentValue>
    public init(templates: [Template], more: AgentMap<AgentValue> = [:]) {
        self.templates = templates
        self.more = more
    }
    static let form = AgentForm(required: ["templates"], known: ["templates"], isOpen: true)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.templates = try fields.required("templates")
        more = try fields.rest()
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("templates", templates)
        try fields.rest(more)
    }
}

public struct ReadLibraryTemplateArguments: Codable, Equatable, Sendable {
    public var template: String
    public var path: String?
    public var project: String?
    public init(template: String, path: String? = nil, project: String? = nil) {
        self.template = template
        self.path = path
        self.project = project
    }
    static let form = AgentForm(required: ["template"], known: ["template", "path", "project"], isOpen: false)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.template = try fields.required("template")
        self.path = try fields.optional("path")
        self.project = try fields.optional("project")
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("template", template)
        try fields.optional("path", path)
        try fields.optional("project", project)
    }
}

public struct ReadLibraryTemplateResult: AgentResult {
    public struct File: Codable, Equatable, Sendable {
        public enum Status: String, Codable, CaseIterable, Sendable { case same, changed, libraryOnly = "library-only", bookOnly = "book-only" }
        public var path: String
        public var files: Double?
        public var status: Status?
        /// What a later version adds, or docs/mcp.md alone describes.
        public var more: AgentMap<AgentValue>
        public init(path: String, files: Double? = nil, status: Status? = nil, more: AgentMap<AgentValue> = [:]) {
            self.path = path
            self.files = files
            self.status = status
            self.more = more
        }
        static let form = AgentForm(required: ["path"], known: ["path", "files", "status"], isOpen: true)
        public init(from decoder: Decoder) throws {
            let fields = try AgentReader(decoder, Self.form)
            self.path = try fields.required("path")
            self.files = try fields.optional("files")
            self.status = try fields.optional("status")
            more = try fields.rest()
        }
        public func encode(to encoder: Encoder) throws {
            var fields = AgentWriter(encoder)
            try fields.required("path", path)
            try fields.optional("files", files)
            try fields.optional("status", status)
            try fields.rest(more)
        }
    }
    public var template: AgentTemplateVersion
    public var files: [File]?
    public var changelog: String?
    public var path: String?
    public var text: String?
    public var truncated: Bool?
    public var sha256: String?
    /// What a later version adds, or docs/mcp.md alone describes.
    public var more: AgentMap<AgentValue>
    public init(template: AgentTemplateVersion, files: [File]? = nil, changelog: String? = nil, path: String? = nil, text: String? = nil, truncated: Bool? = nil, sha256: String? = nil, more: AgentMap<AgentValue> = [:]) {
        self.template = template
        self.files = files
        self.changelog = changelog
        self.path = path
        self.text = text
        self.truncated = truncated
        self.sha256 = sha256
        self.more = more
    }
    static let form = AgentForm(required: ["template"], known: ["template", "files", "changelog", "path", "text", "truncated", "sha256"], isOpen: true)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.template = try fields.required("template")
        self.files = try fields.optional("files")
        self.changelog = try fields.optional("changelog")
        self.path = try fields.optional("path")
        self.text = try fields.optional("text")
        self.truncated = try fields.optional("truncated")
        self.sha256 = try fields.optional("sha256")
        more = try fields.rest()
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("template", template)
        try fields.optional("files", files)
        try fields.optional("changelog", changelog)
        try fields.optional("path", path)
        try fields.optional("text", text)
        try fields.optional("truncated", truncated)
        try fields.optional("sha256", sha256)
        try fields.rest(more)
    }
}

public struct SaveTemplateToLibraryArguments: Codable, Equatable, Sendable {
    public var project: String
    public var replaceHash: String?
    public init(project: String, replaceHash: String? = nil) {
        self.project = project
        self.replaceHash = replaceHash
    }
    static let form = AgentForm(required: ["project"], known: ["project", "replaceHash"], isOpen: false)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.project = try fields.required("project")
        self.replaceHash = try fields.optional("replaceHash")
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("project", project)
        try fields.optional("replaceHash", replaceHash)
    }
}

public struct SaveTemplateToLibraryResult: AgentResult {
    public enum Status: String, Codable, CaseIterable, Sendable { case saved, replaced, unchanged, conflict }
    public struct Template: Codable, Equatable, Sendable {
        public var id: String
        public var version: String
        public var label: String
        public var hash: String?
        /// What a later version adds, or docs/mcp.md alone describes.
        public var more: AgentMap<AgentValue>
        public init(id: String, version: String, label: String, hash: String? = nil, more: AgentMap<AgentValue> = [:]) {
            self.id = id
            self.version = version
            self.label = label
            self.hash = hash
            self.more = more
        }
        static let form = AgentForm(required: ["id", "version", "label"], known: ["id", "version", "label", "hash"], isOpen: true)
        public init(from decoder: Decoder) throws {
            let fields = try AgentReader(decoder, Self.form)
            self.id = try fields.required("id")
            self.version = try fields.required("version")
            self.label = try fields.required("label")
            self.hash = try fields.optional("hash")
            more = try fields.rest()
        }
        public func encode(to encoder: Encoder) throws {
            var fields = AgentWriter(encoder)
            try fields.required("id", id)
            try fields.required("version", version)
            try fields.required("label", label)
            try fields.optional("hash", hash)
            try fields.rest(more)
        }
    }
    public enum Reason: String, Codable, CaseIterable, Sendable { case changed, older, builtIn = "built-in", replacedMeanwhile = "replaced-meanwhile" }
    public var status: Status
    public var template: Template
    public var reason: Reason?
    public var current: AgentTemplateVersion?
    public var replaced: AgentTemplateVersion?
    public var notice: String?
    /// What a later version adds, or docs/mcp.md alone describes.
    public var more: AgentMap<AgentValue>
    public init(status: Status, template: Template, reason: Reason? = nil, current: AgentTemplateVersion? = nil, replaced: AgentTemplateVersion? = nil, notice: String? = nil, more: AgentMap<AgentValue> = [:]) {
        self.status = status
        self.template = template
        self.reason = reason
        self.current = current
        self.replaced = replaced
        self.notice = notice
        self.more = more
    }
    static let form = AgentForm(required: ["status", "template"], known: ["status", "template", "reason", "current", "replaced", "notice"], isOpen: true)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.status = try fields.required("status")
        self.template = try fields.required("template")
        self.reason = try fields.optional("reason")
        self.current = try fields.optional("current")
        self.replaced = try fields.optional("replaced")
        self.notice = try fields.optional("notice")
        more = try fields.rest()
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("status", status)
        try fields.required("template", template)
        try fields.optional("reason", reason)
        try fields.optional("current", current)
        try fields.optional("replaced", replaced)
        try fields.optional("notice", notice)
        try fields.rest(more)
    }
}

public struct ImportSourcesArguments: Codable, Equatable, Sendable {
    public var project: String
    public var expectedRevision: String
    public var idempotencyKey: String
    public var paths: [String]
    public var kind: AgentSourceKind
    public var accept: [String]?
    public var convert: AgentConvert?
    public init(project: String, expectedRevision: String, idempotencyKey: String, paths: [String], kind: AgentSourceKind, accept: [String]? = nil, convert: AgentConvert? = nil) {
        self.project = project
        self.expectedRevision = expectedRevision
        self.idempotencyKey = idempotencyKey
        self.paths = paths
        self.kind = kind
        self.accept = accept
        self.convert = convert
    }
    static let form = AgentForm(required: ["project", "expectedRevision", "idempotencyKey", "paths", "kind"], known: ["project", "expectedRevision", "idempotencyKey", "paths", "kind", "accept", "convert"], isOpen: false)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.project = try fields.required("project")
        self.expectedRevision = try fields.required("expectedRevision")
        self.idempotencyKey = try fields.required("idempotencyKey")
        self.paths = try fields.required("paths")
        self.kind = try fields.required("kind")
        self.accept = try fields.optional("accept")
        self.convert = try fields.optional("convert")
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("project", project)
        try fields.required("expectedRevision", expectedRevision)
        try fields.required("idempotencyKey", idempotencyKey)
        try fields.required("paths", paths)
        try fields.required("kind", kind)
        try fields.optional("accept", accept)
        try fields.optional("convert", convert)
    }
}

public struct ImportSourcesResult: AgentResult {
    public struct Source: Codable, Equatable, Sendable {
        public var id: String
        public var path: String
        public var kind: AgentSourceKind
        /// What a later version adds, or docs/mcp.md alone describes.
        public var more: AgentMap<AgentValue>
        public init(id: String, path: String, kind: AgentSourceKind, more: AgentMap<AgentValue> = [:]) {
            self.id = id
            self.path = path
            self.kind = kind
            self.more = more
        }
        static let form = AgentForm(required: ["id", "path", "kind"], known: ["id", "path", "kind"], isOpen: true)
        public init(from decoder: Decoder) throws {
            let fields = try AgentReader(decoder, Self.form)
            self.id = try fields.required("id")
            self.path = try fields.required("path")
            self.kind = try fields.required("kind")
            more = try fields.rest()
        }
        public func encode(to encoder: Encoder) throws {
            var fields = AgentWriter(encoder)
            try fields.required("id", id)
            try fields.required("path", path)
            try fields.required("kind", kind)
            try fields.rest(more)
        }
    }
    public var state: AgentState
    public var revision: String?
    public var committed: AgentCommitted
    public var sources: [Source]?
    public var replayed: Bool
    public var checkpointId: AgentNullable<String>?
    public var requestFingerprint: String?
    public var history: AgentHistory?
    public var notice: String?
    /// What a later version adds, or docs/mcp.md alone describes.
    public var more: AgentMap<AgentValue>
    public init(state: AgentState, revision: String?, committed: AgentCommitted, sources: [Source]? = nil, checkpointId: AgentNullable<String>? = nil, requestFingerprint: String? = nil, history: AgentHistory? = nil, notice: String? = nil, replayed: Bool = false, more: AgentMap<AgentValue> = [:]) {
        self.state = state
        self.revision = revision
        self.committed = committed
        self.sources = sources
        self.replayed = replayed
        self.checkpointId = checkpointId
        self.requestFingerprint = requestFingerprint
        self.history = history
        self.notice = notice
        self.more = more
    }
    static let form = AgentForm(required: ["state", "revision", "committed"], known: ["state", "revision", "committed", "sources", "replayed", "checkpointId", "requestFingerprint", "history", "notice"], isOpen: true)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.state = try fields.required("state")
        self.revision = try fields.required("revision")
        self.committed = try fields.required("committed")
        self.sources = try fields.optional("sources")
        self.replayed = try fields.flag("replayed")
        self.checkpointId = try fields.optional("checkpointId")
        self.requestFingerprint = try fields.optional("requestFingerprint")
        self.history = try fields.optional("history")
        self.notice = try fields.optional("notice")
        more = try fields.rest()
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("state", state)
        try fields.required("revision", revision)
        try fields.required("committed", committed)
        try fields.optional("sources", sources)
        try fields.flag("replayed", replayed)
        try fields.optional("checkpointId", checkpointId)
        try fields.optional("requestFingerprint", requestFingerprint)
        try fields.optional("history", history)
        try fields.optional("notice", notice)
        try fields.rest(more)
    }
}

public struct RenameSourceArguments: Codable, Equatable, Sendable {
    public var project: String
    public var expectedRevision: String
    public var idempotencyKey: String
    public var source: String
    public var name: String
    public var convert: AgentConvert?
    public init(project: String, expectedRevision: String, idempotencyKey: String, source: String, name: String, convert: AgentConvert? = nil) {
        self.project = project
        self.expectedRevision = expectedRevision
        self.idempotencyKey = idempotencyKey
        self.source = source
        self.name = name
        self.convert = convert
    }
    static let form = AgentForm(required: ["project", "expectedRevision", "idempotencyKey", "source", "name"], known: ["project", "expectedRevision", "idempotencyKey", "source", "name", "convert"], isOpen: false)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.project = try fields.required("project")
        self.expectedRevision = try fields.required("expectedRevision")
        self.idempotencyKey = try fields.required("idempotencyKey")
        self.source = try fields.required("source")
        self.name = try fields.required("name")
        self.convert = try fields.optional("convert")
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("project", project)
        try fields.required("expectedRevision", expectedRevision)
        try fields.required("idempotencyKey", idempotencyKey)
        try fields.required("source", source)
        try fields.required("name", name)
        try fields.optional("convert", convert)
    }
}

public struct RenameSourceResult: AgentResult {
    public struct Source: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, CaseIterable, Sendable { case markdown, file }
        public var id: String
        public var kind: Kind
        public var path: String
        /// What a later version adds, or docs/mcp.md alone describes.
        public var more: AgentMap<AgentValue>
        public init(id: String, kind: Kind, path: String, more: AgentMap<AgentValue> = [:]) {
            self.id = id
            self.kind = kind
            self.path = path
            self.more = more
        }
        static let form = AgentForm(required: ["id", "kind", "path"], known: ["id", "kind", "path"], isOpen: true)
        public init(from decoder: Decoder) throws {
            let fields = try AgentReader(decoder, Self.form)
            self.id = try fields.required("id")
            self.kind = try fields.required("kind")
            self.path = try fields.required("path")
            more = try fields.rest()
        }
        public func encode(to encoder: Encoder) throws {
            var fields = AgentWriter(encoder)
            try fields.required("id", id)
            try fields.required("kind", kind)
            try fields.required("path", path)
            try fields.rest(more)
        }
    }
    public var state: AgentState
    public var revision: String?
    public var committed: AgentCommitted
    public var source: Source?
    public var replayed: Bool
    public var checkpointId: AgentNullable<String>?
    public var requestFingerprint: String?
    public var notice: String?
    /// What a later version adds, or docs/mcp.md alone describes.
    public var more: AgentMap<AgentValue>
    public init(state: AgentState, revision: String?, committed: AgentCommitted, source: Source? = nil, checkpointId: AgentNullable<String>? = nil, requestFingerprint: String? = nil, notice: String? = nil, replayed: Bool = false, more: AgentMap<AgentValue> = [:]) {
        self.state = state
        self.revision = revision
        self.committed = committed
        self.source = source
        self.replayed = replayed
        self.checkpointId = checkpointId
        self.requestFingerprint = requestFingerprint
        self.notice = notice
        self.more = more
    }
    static let form = AgentForm(required: ["state", "revision", "committed"], known: ["state", "revision", "committed", "source", "replayed", "checkpointId", "requestFingerprint", "notice"], isOpen: true)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.state = try fields.required("state")
        self.revision = try fields.required("revision")
        self.committed = try fields.required("committed")
        self.source = try fields.optional("source")
        self.replayed = try fields.flag("replayed")
        self.checkpointId = try fields.optional("checkpointId")
        self.requestFingerprint = try fields.optional("requestFingerprint")
        self.notice = try fields.optional("notice")
        more = try fields.rest()
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("state", state)
        try fields.required("revision", revision)
        try fields.required("committed", committed)
        try fields.optional("source", source)
        try fields.flag("replayed", replayed)
        try fields.optional("checkpointId", checkpointId)
        try fields.optional("requestFingerprint", requestFingerprint)
        try fields.optional("notice", notice)
        try fields.rest(more)
    }
}

public struct ResolveSyncConflictsArguments: Codable, Equatable, Sendable {
    public var project: String
    public var defaultSide: AgentSyncSide
    public var choices: AgentMap<AgentSyncSide>?
    public var keepBackup: Bool?
    public var dryRun: Bool
    public init(project: String, defaultSide: AgentSyncSide, dryRun: Bool, choices: AgentMap<AgentSyncSide>? = nil, keepBackup: Bool? = nil) {
        self.project = project
        self.defaultSide = defaultSide
        self.choices = choices
        self.keepBackup = keepBackup
        self.dryRun = dryRun
    }
    static let form = AgentForm(required: ["project", "defaultSide", "dryRun"], known: ["project", "defaultSide", "choices", "keepBackup", "dryRun"], isOpen: false)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.project = try fields.required("project")
        self.defaultSide = try fields.required("defaultSide")
        self.choices = try fields.optional("choices")
        self.keepBackup = try fields.optional("keepBackup")
        self.dryRun = try fields.required("dryRun")
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("project", project)
        try fields.required("defaultSide", defaultSide)
        try fields.optional("choices", choices)
        try fields.optional("keepBackup", keepBackup)
        try fields.required("dryRun", dryRun)
    }
}

public struct ResolveSyncConflictsResult: AgentResult {
    public enum Action: String, Codable, CaseIterable, Sendable { case preview, merged, inSync = "in-sync", fastForward = "fast-forward", push, diverged, deferred }
    public struct Conflict: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, CaseIterable, Sendable { case bookField = "book-field", bookParam = "book-param", cover, spreadOrder = "spread-order", spreadDeleteEdit = "spread-delete-edit", spreadField = "spread-field", spreadParam = "spread-param", box, boxParam = "box-param", elementParam = "element-param", photo, textRef = "text-ref", fileRef = "file-ref", textContent = "text-content", fileContent = "file-content", templateFile = "template-file" }
        public var id: String
        public var kind: Kind
        public var location: String
        public var label: String
        public var localSummary: String
        public var remoteSummary: String
        public var winner: AgentSyncSide
        /// What a later version adds, or docs/mcp.md alone describes.
        public var more: AgentMap<AgentValue>
        public init(id: String, kind: Kind, location: String, label: String, localSummary: String, remoteSummary: String, winner: AgentSyncSide, more: AgentMap<AgentValue> = [:]) {
            self.id = id
            self.kind = kind
            self.location = location
            self.label = label
            self.localSummary = localSummary
            self.remoteSummary = remoteSummary
            self.winner = winner
            self.more = more
        }
        static let form = AgentForm(required: ["id", "kind", "location", "label", "localSummary", "remoteSummary", "winner"], known: ["id", "kind", "location", "label", "localSummary", "remoteSummary", "winner"], isOpen: true)
        public init(from decoder: Decoder) throws {
            let fields = try AgentReader(decoder, Self.form)
            self.id = try fields.required("id")
            self.kind = try fields.required("kind")
            self.location = try fields.required("location")
            self.label = try fields.required("label")
            self.localSummary = try fields.required("localSummary")
            self.remoteSummary = try fields.required("remoteSummary")
            self.winner = try fields.required("winner")
            more = try fields.rest()
        }
        public func encode(to encoder: Encoder) throws {
            var fields = AgentWriter(encoder)
            try fields.required("id", id)
            try fields.required("kind", kind)
            try fields.required("location", location)
            try fields.required("label", label)
            try fields.required("localSummary", localSummary)
            try fields.required("remoteSummary", remoteSummary)
            try fields.required("winner", winner)
            try fields.rest(more)
        }
    }
    public var project: String
    public var action: Action
    public var dryRun: Bool
    public var revision: String?
    public var canMerge: Bool?
    public var conflicts: [Conflict]
    public var suggestBackup: Bool?
    public var remoteDate: String?
    public var conflictCopy: String?
    public var pushed: [String]?
    public var pulled: String?
    public var changed: Bool?
    public var history: AgentHistory?
    public var notice: String
    /// What a later version adds, or docs/mcp.md alone describes.
    public var more: AgentMap<AgentValue>
    public init(project: String, action: Action, dryRun: Bool, revision: String?, conflicts: [Conflict], notice: String, canMerge: Bool? = nil, suggestBackup: Bool? = nil, remoteDate: String? = nil, conflictCopy: String? = nil, pushed: [String]? = nil, pulled: String? = nil, changed: Bool? = nil, history: AgentHistory? = nil, more: AgentMap<AgentValue> = [:]) {
        self.project = project
        self.action = action
        self.dryRun = dryRun
        self.revision = revision
        self.canMerge = canMerge
        self.conflicts = conflicts
        self.suggestBackup = suggestBackup
        self.remoteDate = remoteDate
        self.conflictCopy = conflictCopy
        self.pushed = pushed
        self.pulled = pulled
        self.changed = changed
        self.history = history
        self.notice = notice
        self.more = more
    }
    static let form = AgentForm(required: ["project", "action", "dryRun", "revision", "conflicts", "notice"], known: ["project", "action", "dryRun", "revision", "canMerge", "conflicts", "suggestBackup", "remoteDate", "conflictCopy", "pushed", "pulled", "changed", "history", "notice"], isOpen: true)
    public init(from decoder: Decoder) throws {
        let fields = try AgentReader(decoder, Self.form)
        self.project = try fields.required("project")
        self.action = try fields.required("action")
        self.dryRun = try fields.required("dryRun")
        self.revision = try fields.required("revision")
        self.canMerge = try fields.optional("canMerge")
        self.conflicts = try fields.required("conflicts")
        self.suggestBackup = try fields.optional("suggestBackup")
        self.remoteDate = try fields.optional("remoteDate")
        self.conflictCopy = try fields.optional("conflictCopy")
        self.pushed = try fields.optional("pushed")
        self.pulled = try fields.optional("pulled")
        self.changed = try fields.optional("changed")
        self.history = try fields.optional("history")
        self.notice = try fields.required("notice")
        more = try fields.rest()
    }
    public func encode(to encoder: Encoder) throws {
        var fields = AgentWriter(encoder)
        try fields.required("project", project)
        try fields.required("action", action)
        try fields.required("dryRun", dryRun)
        try fields.required("revision", revision)
        try fields.optional("canMerge", canMerge)
        try fields.required("conflicts", conflicts)
        try fields.optional("suggestBackup", suggestBackup)
        try fields.optional("remoteDate", remoteDate)
        try fields.optional("conflictCopy", conflictCopy)
        try fields.optional("pushed", pushed)
        try fields.optional("pulled", pulled)
        try fields.optional("changed", changed)
        try fields.optional("history", history)
        try fields.required("notice", notice)
        try fields.rest(more)
    }
}
