import Foundation
import Network

/// Answers on 127.0.0.1 with what it is given, by path.
final class LocalServer: @unchecked Sendable {
    struct Answer: Sendable {
        let body: Data, status: Int, location: String?, isSlow: Bool
        /// `isSlow`: a byte every tenth of a second, for ever.
        init(_ body: Data, status: Int = 200, location: String? = nil, isSlow: Bool = false) { (self.body, self.status, self.location, self.isSlow) = (body, status, location, isSlow) }
    }
    private let listener: NWListener, answers: [String: Answer], queue = DispatchQueue(label: "LocalServer")
    private init(_ answers: [String: Answer]) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        (listener, self.answers) = (try NWListener(using: parameters), answers)
    }
    var base: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")! }
    func stop() { listener.cancel() }

    static func start(_ answers: [String: Answer]) async throws -> LocalServer {
        let server = try LocalServer(answers)
        server.listener.newConnectionHandler = { server.serve($0) }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            server.listener.stateUpdateHandler = { state in
                switch state {
                case .ready: server.listener.stateUpdateHandler = nil; done.resume()
                case .failed(let error): server.listener.stateUpdateHandler = nil; done.resume(throwing: error)
                default: break
                }
            }
            server.listener.start(queue: server.queue)
        }
        return server
    }
    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, _, _ in
            let path = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first.map(String.init) ?? ""
            let answer = answers[path] ?? Answer(Data(), status: 404)
            let head = "HTTP/1.1 \(answer.status) X\r\n" + (answer.location.map { "Location: \($0)\r\n" } ?? "") + (answer.isSlow ? "" : "Content-Length: \(answer.body.count)\r\n") + "Connection: close\r\n\r\n"
            if answer.isSlow {
                connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
                return drip(connection)
            }
            connection.send(content: Data(head.utf8) + answer.body, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
    private func drip(_ connection: NWConnection) {
        connection.send(content: Data(" ".utf8), completion: .contentProcessed { [self] error in
            if error == nil { queue.asyncAfter(deadline: .now() + 0.1) { self.drip(connection) } }
        })
    }
}
