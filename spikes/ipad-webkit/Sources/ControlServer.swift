// The spike's handle for spike.mjs: HTTP on this Mac's loopback, which the simulator shares. Never part of an app.
import Foundation
import ImageFlowOpenBook
import ImageFlowPageChannel
import Network
import WebKit

final class ControlServer: @unchecked Sendable {
    private let listener: NWListener
    init() {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: 8791)
        parameters.allowLocalEndpointReuse = true
        listener = try! NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] in $0.start(queue: .global()); self?.read($0, Data()) }
        listener.start(queue: .global())
    }
    private func read(_ connection: NWConnection, _ before: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, done, error in
            let all = before + (data ?? Data())
            guard let end = all.range(of: Data("\r\n\r\n".utf8)) else { return done || error != nil ? connection.cancel() : self.read(connection, all) }
            let head = String(decoding: all[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n"), body = all[end.upperBound...]
            let headers = Dictionary(head.dropFirst().compactMap { line in line.firstIndex(of: ":").map { (line[..<$0].lowercased(), line[line.index(after: $0)...].trimmingCharacters(in: .whitespaces)) } }) { $1 }
            guard body.count >= Int(headers["content-length"] ?? "0")! else { return self.read(connection, all) }
            Task {
                let answer = await self.answer(Data(body))
                var text = "HTTP/1.1 \(answer.status) OK\r\nconnection: close\r\ncontent-length: \(answer.body.count)\r\n"
                for (name, value) in answer.headers where name.lowercased() != "content-length" { text += "\(name): \(value)\r\n" }
                connection.send(content: Data((text + "\r\n").utf8) + answer.body, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }

    typealias Reply = (status: Int, headers: [String: String], body: Data)
    @MainActor private func answer(_ body: Data) async -> Reply {
        do {
            let command = try JSONSerialization.jsonObject(with: body) as? [String: Any] ?? [:]
            if command["do"] as? String == "answer" { return try await served(command["url"] as! String) }
            let value = try await run(command)
            return (200, ["content-type": "application/json"], try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]))
        } catch { return (500, [:], Data("\((error as NSError).userInfo["WKJavaScriptExceptionMessage"] ?? error)".utf8)) }
    }
    struct Failure: Error { let message: String }
    @MainActor private var book: SpikeBook { get throws { guard let book = Spike.shared.book else { throw Failure(message: "no book") }; return book } }

    /// The very bytes the web views get, for Chromium.
    @MainActor private func served(_ url: String) async throws -> Reply {
        guard let response = await (try book).pages.editor(url, nil) else { return (404, [:], Data()) }
        switch response.body {
        case .data(let data): return (response.status, response.headers, data)
        case .file(let path): return (response.status, response.headers, try Data(contentsOf: URL(fileURLWithPath: path)))
        }
    }
    @MainActor private func run(_ command: [String: Any]) async throws -> Any {
        switch command["do"] as? String {
        case "open":
            Views.withoutPeers = command["withoutPeers"] as? Bool ?? true
            let book = try await Spike.shared.open(command["book"] as! String, viewport: command["viewport"] as? Bool ?? true, wall: command["wall"] as? Bool ?? true)
            return ["sheets": book.sheets, "previews": book.drawings.drawing?.previews ?? [:], "times": book.times] as [String: Any]
        case "drawing": return ["previews": try book.drawings.drawing?.previews ?? [:]]
        case "aspect": try book.aspect = command["value"] as! Double; return true
        case "show": return try await book.show(command["sheet"] as! String)
        case "finish": try await book.finish(); return true
        case "undo": await (try book).undo(); return true
        case "act":
            let payload = (command["payload"] as? [String: Any])?.compactMapValues { value -> ParameterValue? in try? JSONDecoder().decode(ParameterValue.self, from: JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])) }
            try await book.act(command["name"] as! String, payload); return true
        case "state":
            let book = try book, editor = book.editor!
            let log = try JSONSerialization.jsonObject(with: JSONEncoder().encode(editor.handler.log))
            return ["events": book.events, "connected": book.channel.isConnected, "ended": book.channel.hasEnded, "refused": book.channel.refused, "fromFrames": editor.fromFrames, "navigations": editor.refusedNavigations,
                    "requests": log, "stopped": editor.handler.stopped, "shown": book.shown ?? "", "undo": book.history.undo ?? "",
                    "project": try JSONSerialization.jsonObject(with: await book.project), "place": NSCoder.string(for: editor.web.convert(editor.web.bounds, to: nil))] as [String: Any]
        case "eval":
            let editor = try book.editor!
            var frame: WKFrameInfo?
            if let part = command["frame"] as? String {
                guard let found = editor.frames.filter({ $0.key.contains(part) }).values.first else { throw Failure(message: "no frame among \(editor.frames.keys)") }
                frame = found
            }
            return try await editor.web.callAsyncJavaScript(command["script"] as! String, arguments: [:], in: frame, contentWorld: .page) ?? NSNull()
        case "ping":
            let count = command["count"] as? Int ?? 1, length = command["length"] as? Int ?? 10, channel = try book.channel
            var times: [Double] = []
            for _ in 0..<count {
                let begun = Date()
                let answer = try await channel.request(PageAsksPing(text: "a", waitMs: nil, length: length))
                guard answer.text.utf16.count == length else { throw Failure(message: "length") }
                times.append(Date().timeIntervalSince(begun) * 1000)
            }
            return times
        case "preview":
            // As CEFPreviewRenderer: a hidden page at the sheet's address, pictured once it says that it is ready.
            let begun = Date(), pages = try book.pages, id = UUID().uuidString, width = command["width"] as? Double ?? 1100
            var times: [String: Double] = [:]
            defer { pages.host.close(id) }
            let answer = pages.editor
            guard let view = pages.host.openView(id, url: command["url"] as! String, network: [], viewport: CGSize(width: width, height: command["height"] as? Double ?? 1100), scale: 2, load: { _, _ in throw Failure(message: "") },
                                                 answer: { guard let made = await answer($0, $1) else { throw Failure(message: "refused") }; return made }) else { throw Failure(message: "no view") }
            try await view.loaded(timeout: .seconds(20))
            times["loaded"] = Date().timeIntervalSince(begun) * 1000
            let reply = await view.evaluate(command["script"] as! String, timeout: .seconds(40))
            times["ready"] = Date().timeIntervalSince(begun) * 1000
            guard let value = reply.value, let object = try JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any] else { throw Failure(message: reply.message ?? "no answer") }
            var result: [String: Any] = ["report": object]
            if let r = object["rect"] as? [Double] {
                let png = try await view.capture(CGRect(x: r[0], y: r[1], width: r[2], height: r[3]), scale: 1, timeout: .seconds(10))
                result["png"] = png.base64EncodedString()
                times["pictured"] = Date().timeIntervalSince(begun) * 1000
            }
            result["times"] = times
            result["requests"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode((view as! WebKitHiddenView).handler.log))
            return result
        default: throw Failure(message: "unknown")
        }
    }
}
