import Foundation
import Network

/// Minimal loopback HTTP/1.1 server for exercising the artifact download path.
/// Serves a single fixed payload for every request; honors `Range: bytes=N-` with a
/// `206 Partial Content` response unless `ignoreRange` is set (in which case it always
/// replies `200` with the full body, simulating a server that refuses resume).
final class RangeHTTPServer {
    private let listener: NWListener
    private let payload: Data
    private let queue = DispatchQueue(label: "gdkit.test.http")

    /// When true, ignore `Range` and always serve the full body with `200 OK`.
    var ignoreRange = false
    /// Set once the server has served at least one `206 Partial Content` response.
    private(set) var servedPartial = false

    init(payload: Data) throws {
        self.payload = payload
        listener = try NWListener(using: .tcp)
    }

    /// Starts listening on an ephemeral loopback port and returns it.
    func start() throws -> UInt16 {
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] conn in
            conn.start(queue: self?.queue ?? .main)
            self?.receive(conn, buffer: Data())
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let port = listener.port?.rawValue else {
            throw GDTestError("server failed to start")
        }
        return port
    }

    func stop() { listener.cancel() }

    /// Accumulate bytes until the end of the request headers (`\r\n\r\n`).
    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if let term = buf.range(of: Data("\r\n\r\n".utf8)) {
                self.respond(conn, header: String(decoding: buf[..<term.lowerBound], as: UTF8.self))
            } else if error == nil && !isComplete {
                self.receive(conn, buffer: buf)
            } else {
                conn.cancel()
            }
        }
    }

    private func respond(_ conn: NWConnection, header: String) {
        let rangeStart = ignoreRange ? nil : parseRangeStart(header)

        let body: Data
        let statusLine: String
        var headers = "Accept-Ranges: bytes\r\n"
        if let start = rangeStart, start > 0, start < payload.count {
            body = payload.subdata(in: start..<payload.count)
            statusLine = "HTTP/1.1 206 Partial Content"
            headers += "Content-Range: bytes \(start)-\(payload.count - 1)/\(payload.count)\r\n"
            servedPartial = true
        } else {
            body = payload
            statusLine = "HTTP/1.1 200 OK"
        }
        headers += "Content-Length: \(body.count)\r\n"
        headers += "Connection: close\r\n\r\n"

        var out = Data((statusLine + "\r\n" + headers).utf8)
        out.append(body)
        conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
    }

    /// Extract `N` from a `Range: bytes=N-` header line, if present.
    private func parseRangeStart(_ header: String) -> Int? {
        for line in header.split(separator: "\r\n") where line.lowercased().hasPrefix("range:") {
            guard let eq = line.firstIndex(of: "=") else { return nil }
            let spec = line[line.index(after: eq)...]
            let first = spec.split(separator: "-", omittingEmptySubsequences: false).first ?? ""
            return Int(first.trimmingCharacters(in: .whitespaces))
        }
        return nil
    }
}

struct GDTestError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
