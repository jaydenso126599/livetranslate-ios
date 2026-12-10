import Foundation
import Network

/// Localhost link between the broadcast extension and the main app.
/// SideStore free signing does not reliably provision App Groups, so the
/// extension streams PCM audio to the app over 127.0.0.1 instead of using
/// a shared container. The app does ASR + translation and drives PiP.
///
/// Framing: 4-byte big-endian length + payload (16kHz mono PCM16).
enum LocalLink {
    static let port: UInt16 = 17890

    static func frame(_ payload: Data) -> Data {
        var len = UInt32(payload.count).bigEndian
        var out = Data(bytes: &len, count: 4)
        out.append(payload)
        return out
    }

    /// Stats frames carry UTF-8 diagnostics text; length high bit set.
    static func statsFrame(_ text: String) -> Data {
        let payload = Data(text.utf8)
        var len = (UInt32(payload.count) | 0x8000_0000).bigEndian
        var out = Data(bytes: &len, count: 4)
        out.append(payload)
        return out
    }
}

/// Extension side: connects to the app and forwards PCM frames.
final class LocalAudioClient {
    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "locallink.client")
    private var stopped = false
    var onConnected: (() -> Void)?

    func start() {
        stopped = false
        connect()
    }

    func stop() {
        stopped = true
        connection?.cancel()
        connection = nil
    }

    func send(pcm: Data) {
        connection?.send(content: LocalLink.frame(pcm), completion: .idempotent)
    }

    func sendStats(_ text: String) {
        connection?.send(content: LocalLink.statsFrame(text), completion: .idempotent)
    }

    private func connect() {
        guard !stopped else { return }
        let conn = NWConnection(host: "127.0.0.1",
                                port: NWEndpoint.Port(rawValue: LocalLink.port)!,
                                using: .tcp)
        connection = conn
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.onConnected?()
            case .failed, .cancelled:
                if !self.stopped {
                    self.queue.asyncAfter(deadline: .now() + 1) { self.connect() }
                }
            default:
                break
            }
        }
        conn.start(queue: queue)
    }
}

/// App side: listens for the extension and delivers PCM frames.
final class LocalAudioServer {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "locallink.server")
    var onPCM: ((Data) -> Void)?
    var onStats: ((String) -> Void)?
    var onClientConnected: (() -> Void)?
    var onClientDisconnected: (() -> Void)?
    private(set) var isListening = false

    func start() {
        guard listener == nil else { return }
        do {
            let listener = try NWListener(using: .tcp,
                                          on: NWEndpoint.Port(rawValue: LocalLink.port)!)
            self.listener = listener
            listener.stateUpdateHandler = { [weak self] state in
                if case .ready = state { self?.isListening = true }
            }
            listener.newConnectionHandler = { [weak self] conn in
                self?.accept(conn)
            }
            listener.start(queue: queue)
        } catch {
            isListening = false
        }
    }

    private func accept(_ conn: NWConnection) {
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.onClientConnected?()
                self?.receiveHeader(conn)
            case .failed, .cancelled:
                self?.onClientDisconnected?()
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    private func receiveHeader(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] data, _, isComplete, error in
            guard let self, let data, data.count == 4, error == nil else {
                if isComplete || error != nil { self?.onClientDisconnected?() }
                return
            }
            let raw = data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
            let isStats = raw & 0x8000_0000 != 0
            let len = raw & 0x7fff_ffff
            guard len > 0, len < 1_000_000 else {
                // Framing is desynced; drop the connection so the
                // extension reconnects cleanly instead of stalling.
                conn.cancel()
                self.onClientDisconnected?()
                return
            }
            self.receivePayload(conn, total: Int(len), buffer: Data(), isStats: isStats)
        }
    }

    private func receivePayload(_ conn: NWConnection, total: Int, buffer: Data, isStats: Bool) {
        let remaining = total - buffer.count
        guard remaining > 0 else {
            if isStats {
                onStats?(String(data: buffer, encoding: .utf8) ?? "?")
            } else {
                onPCM?(buffer)
            }
            receiveHeader(conn)
            return
        }
        conn.receive(minimumIncompleteLength: 1, maximumLength: remaining) { [weak self] data, _, isComplete, error in
            guard let self, error == nil else {
                self?.onClientDisconnected?()
                return
            }
            var buf = buffer
            if let data { buf.append(data) }
            if buf.count >= total {
                if isStats {
                    self.onStats?(String(data: buf, encoding: .utf8) ?? "?")
                } else {
                    self.onPCM?(buf)
                }
                self.receiveHeader(conn)
            } else if isComplete {
                self.onClientDisconnected?()
            } else {
                // Keep the original total: subtracting the accumulated
                // buffer double-counts and can deliver a truncated
                // frame, desyncing every frame after it.
                self.receivePayload(conn, total: total, buffer: buf, isStats: isStats)
            }
        }
    }
}
