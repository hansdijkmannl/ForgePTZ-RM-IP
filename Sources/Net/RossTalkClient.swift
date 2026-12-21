import Foundation
import Network
import Observation

/// Minimal RossTalk client for a Ross Carbonite (TCP port 7788): keeps a
/// connection open and sends `XPT AUX:<aux>:IN:<input>` to route an input to
/// an aux bus. Nothing else is ever sent.
///
/// RossTalk has no documented way to ask what is on an aux, so the app can't
/// read back the result or the input names: it only sends.
@MainActor @Observable
final class RossTalkClient {
    private(set) var connected = false
    /// The last line the switcher sent, if it sends anything at all.
    private(set) var lastReply: String?
    private(set) var lastError: String?
    /// Goes up with every new connection, so "send again after reconnecting" can be noticed.
    private(set) var generation = 0

    @ObservationIgnored private(set) var host = ""
    @ObservationIgnored private var connection: NWConnection?
    @ObservationIgnored private var retry: Task<Void, Never>?
    private static let queue = DispatchQueue(label: "rosstalk")

    /// "192.0.2.30" or "192.0.2.30:7788"; empty disconnects.
    func connect(to host: String) {
        disconnect()
        self.host = host
        guard !host.isEmpty else { return }
        open()
    }

    func disconnect() {
        retry?.cancel()
        retry = nil
        connection?.cancel()
        connection = nil
        host = ""
        connected = false
        lastReply = nil
        lastError = nil
    }

    private func open() {
        let parts = host.split(separator: ":")
        let name = String(parts.first ?? "")
        let port = parts.count == 2 ? UInt16(parts[1]).flatMap { NWEndpoint.Port(rawValue: $0) } ?? 7788 : 7788
        let connection = NWConnection(host: NWEndpoint.Host(name), port: port, using: .tcp)
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.connection === connection else { return }
                switch state {
                case .ready:
                    if !self.connected { self.generation += 1 }
                    self.connected = true
                    self.lastError = nil
                    self.receive(on: connection)
                case .failed, .waiting:
                    self.connected = false
                    self.lastError = "No connection to the Carbonite on \(name) port \(port)."
                    self.reopenLater()
                case .cancelled:
                    self.connected = false
                default:
                    break
                }
            }
        }
        connection.start(queue: Self.queue)
    }

    private func reopenLater() {
        guard retry == nil else { return }
        connection?.cancel()
        connection = nil
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled, !self.host.isEmpty else { return }
            self.retry = nil
            self.open()
        }
    }

    private func receive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self, self.connection === connection else { return }
                if let data, let text = String(data: data, encoding: .utf8) {
                    let line = text.split(whereSeparator: \.isNewline).last.map(String.init)
                    if let line, !line.isEmpty { self.lastReply = line }
                }
                if isComplete || error != nil {
                    self.connected = false
                    self.reopenLater()
                } else {
                    self.receive(on: connection)
                }
            }
        }
    }

    /// The RossTalk line that routes `input` to aux bus `aux` (both 1-based).
    nonisolated static func command(aux: Int, input: Int) -> String { "XPT AUX:\(aux):IN:\(input)" }

    /// Routes `input` to aux bus `aux`. False when not connected.
    @discardableResult
    func route(input: Int, toAux aux: Int) -> Bool {
        guard connected, let connection else { return false }
        let line = Self.command(aux: aux, input: input) + "\r\n"
        connection.send(content: Data(line.utf8), completion: .contentProcessed { [weak self] error in
            guard let error else { return }
            Task { @MainActor in self?.lastError = "Sending to the Carbonite failed: \(error.localizedDescription)" }
        })
        return true
    }
}
