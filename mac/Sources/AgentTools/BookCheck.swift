import Foundation
import ImageFlowAgents
import ImageFlowBook
import ImageFlowBookCore

/// One check of a book: the script says what to draw, the window draws it, and the script says what that means.
struct BookCheck: Sendable {
    let script: CheckScript, window: any AgentWindow
    /// The one that is drawn: of a draft, as it would be.
    let book: BookSnapshot

    struct Outcome: Sendable {
        /// As the contract has it, but for what `AgentBook` knows: the revision, the types, and what a draft came to.
        var reply: Record
        /// Of a check that other tools can be answered from: all it found, for later fixtures, and its findings for agents.
        let baseline: Value?, findings: Value?
    }

    /// `call`: `Call` of agent-checks.ts without the book.
    func run(_ call: [(String, Data?)]) async throws -> Outcome {
        let manifests: BookManifests
        do { manifests = try BookSchema.load(project: [UInt8](book.project), photos: [UInt8](book.photos)) } catch { throw AgentFailure("AUTHORING_FAILED", error.localizedDescription) }
        let begin = JSONPieces([("project", Value(.object(manifests.project)).data), ("photoIndex", Value(.object(manifests.photos)).data)] + call)
        var own: (any DrawnBook)?, images: [Data] = []
        do {
            let outcome = try await steps(from: script.call("begin", begin.data), &own, &images)
            await own?.end()
            return outcome
        } catch {
            await own?.end()
            throw error
        }
    }
    private func steps(from first: Value, _ own: inout (any DrawnBook)?, _ images: inout [Data]) async throws -> Outcome {
        var step = first.record ?? Record()
        while true {
            try Task.checkCancellation()
            if let error = step["error"]?.record { throw AgentFailure(error["code"]?.text?.text ?? "AUTHORING_FAILED", error["message"]?.text?.text ?? "The book could not be checked.") }
            if let done = step["done"]?.record { return Self.outcome(done, images) }
            guard let ask = step["ask"]?.record else { throw AgentFailure("AUTHORING_FAILED", "The book could not be checked.") }
            let answer: JSONPieces
            if let page = ask["draw"]?.record { answer = try await drawn(Self.page(page), ask["book"]?.record, &own, &images) } else {
                answer = JSONPieces([("sourceMap", own?.sourceMap.map { Value.text(ExactString(String(decoding: $0, as: UTF8.self))).data })])
            }
            step = try await script.call("next", answer.data).record ?? Record()
        }
    }
    private static func outcome(_ done: Record, _ images: [Data]) -> Outcome {
        var reply = done["reply"]?.record ?? Record()
        if var image = reply["image"]?.record, case .number(let number)? = image["picture"], images.indices.contains(Int(number)) {
            image = image.removing(["picture"])
            image.set("data", .text(ExactString(images[Int(number)].base64EncodedString())))
            reply.set("image", .record(image))
        }
        return Outcome(reply: reply, baseline: done["baseline"], findings: done["findings"])
    }
    private static func page(_ asked: Record) -> CheckPage {
        func text(_ value: Value?) -> String? { value.map { String(decoding: $0.data, as: UTF8.self) } }
        let request = asked["request"]?.record
        var edge = 0
        if case .number(let most)? = request?["maxEdge"] { edge = Int(most) }
        return CheckPage(view: asked["view"]?.text?.text ?? "check", request: text(asked["request"]), inspect: text(asked["inspect"]), maxEdge: edge, isJPEG: request?["format"]?.text == "jpeg")
    }

    /// `other`: the synthetic book of a fixture, which is drawn once.
    private func drawn(_ page: CheckPage, _ other: Record?, _ own: inout (any DrawnBook)?, _ images: inout [Data]) async throws -> JSONPieces {
        do {
            let book: any DrawnBook
            if let other { book = try await window.drawing(of: synthetic(other), fixture: other["fixture"]?.data) } else if let own { book = own } else {
                book = try await window.drawing(of: self.book, fixture: nil)
                own = book
            }
            let drawing: CheckDrawing
            do { drawing = try await book.draw(page) } catch {
                if other != nil { await book.end() }
                throw error
            }
            if other != nil { await book.end() }
            var number: Int?
            if let image = drawing.image {
                number = images.count
                images.append(image)
            }
            return JSONPieces([("status", drawing.status), ("preview", drawing.preview), ("sources", book.sources), ("picture", number.map { Data("\($0)".utf8) }),
                               ("problem", drawing.problem.map { Value.text(ExactString($0)).data })])
        } catch let failure as CheckDrawingFailure {
            return JSONPieces([("failure", Value.record(Record(["code": .text(ExactString(failure.code)), "message": .text(ExactString(failure.message))])).data)])
        }
    }
    /// It has the files of the open book besides its own: what of them it does not name is not drawn.
    private func synthetic(_ other: Record) -> BookSnapshot {
        var documents = book.documents
        documents["project.json"] = other["project"]?.data
        documents["photos.json"] = other["photoIndex"]?.data
        for entry in other["documents"]?.record?.entries ?? [] { documents[entry.key.text] = Data((entry.value.text?.text ?? "").utf8) }
        return BookSnapshot(revision: book.revision, folder: book.folder, bookID: book.bookID, documents: documents, resources: book.resources)
    }
}
