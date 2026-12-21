import Foundation
import Network
import Observation

/// Minimal ATEM client: speaks just enough of the switcher's UDP protocol
/// (port 9910) to stay connected, read input names and aux sources, and set
/// an aux output's source (`CAuS`), and follow program and preview (tally).
/// The only command it ever sends is "set aux source".
@MainActor @Observable
final class ATEMSwitcher {
    private(set) var connected = false
    /// The switcher answered, but every connection it allows is in use.
    private(set) var full = false
    private(set) var productName: String?
    /// Long names of the external inputs (source id < 1000), as set on the ATEM.
    private(set) var inputNames: [Int: String] = [:]
    /// Source on each aux output (0-based aux index → source id), as the switcher reports it.
    private(set) var auxSources: [Int: Int] = [:]
    /// Sources on program and preview (keyers included), from tally by source.
    private(set) var program: Set<Int> = []
    private(set) var preview: Set<Int> = []
    @ObservationIgnored private var hasSourceTally = false
    /// Goes up with every new connection, so "send again after reconnecting" can be noticed.
    private(set) var generation = 0

    @ObservationIgnored private(set) var host = ""
    @ObservationIgnored private var connection: NWConnection?
    @ObservationIgnored private var sessionID: UInt16 = 0x53AB
    @ObservationIgnored private var lastReceived = Date.distantPast
    /// A full switcher is asked again at this pace, not every few seconds.
    @ObservationIgnored private var retryAt = Date.distantPast
    private static let fullRetry: TimeInterval = 10
    @ObservationIgnored private var askedAgain = false
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    /// Our reliable packets that the switcher hasn't acknowledged yet.
    @ObservationIgnored private var localID: UInt16 = 0
    @ObservationIgnored private var unacked: [UInt16: [UInt8]] = [:]

    /// 9910 on a real switcher; the mock in tools/ can listen elsewhere.
    @ObservationIgnored var port: NWEndpoint.Port = 9910
    private static let queue = DispatchQueue(label: "atem")

    // Packet flags (top 5 bits of the first header byte).
    private static let ackRequest: UInt8 = 0x01
    private static let hello: UInt8 = 0x02
    private static let ackReply: UInt8 = 0x10

    func connect(to host: String) {
        disconnect()
        self.host = host
        guard !host.isEmpty else { return }
        openConnection()
        // Reconnect when the switcher goes quiet (it pings about twice a second).
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self else { return }
                if Date() >= self.retryAt, Date().timeIntervalSince(self.lastReceived) > 5 {
                    self.markDisconnected()
                    self.openConnection()
                }
            }
        }
    }

    func disconnect() {
        watchdog?.cancel()
        watchdog = nil
        connection?.cancel()
        connection = nil
        host = ""
        retryAt = .distantPast
        full = false
        markDisconnected()
        inputNames = [:]
        productName = nil
    }

    private func markDisconnected() {
        connected = false
        auxSources = [:]
        program = []
        preview = []
        hasSourceTally = false
    }

    private func openConnection() {
        connection?.cancel()
        // "Full" stays shown while asking again, until that goes unanswered too.
        if full {
            if askedAgain { full = false }
            askedAgain = true
        }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .udp)
        self.connection = connection
        connection.start(queue: Self.queue)
        receive(on: connection)
        sessionID = 0x53AB
        localID = 0
        unacked = [:]
        send([0x10, 0x14, 0x53, 0xAB, 0, 0, 0, 0, 0, 0x3A, 0, 0,
              0x01, 0, 0, 0, 0, 0, 0, 0])
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            if let data {
                Task { @MainActor in
                    // Not from a connection that was replaced in the meantime.
                    guard let self, self.connection === connection else { return }
                    self.handle([UInt8](data))
                }
            }
            if error == nil {
                Task { @MainActor in
                    guard let self, self.connection === connection else { return }
                    self.receive(on: connection)
                }
            }
        }
    }

    private func send(_ bytes: [UInt8]) {
        connection?.send(content: Data(bytes), completion: .contentProcessed { _ in })
    }

    private func sendAck(_ remoteID: UInt16) {
        send([0x80, 0x0C, UInt8(sessionID >> 8), UInt8(sessionID & 0xFF),
              UInt8(remoteID >> 8), UInt8(remoteID & 0xFF), 0, 0, 0, 0, 0, 0])
    }

    private func handle(_ b: [UInt8]) {
        guard b.count >= 12 else { return }
        let flags = b[0] >> 3
        let length = min(Int(b[0] & 0x07) << 8 | Int(b[1]), b.count)
        sessionID = UInt16(b[2]) << 8 | UInt16(b[3])
        let remoteID = UInt16(b[10]) << 8 | UInt16(b[11])
        lastReceived = Date()

        if flags & Self.hello != 0 {
            // Status of the answer: 2 connected, 3 no free connection, 4 start over.
            switch b.count > 12 ? b[12] : 2 {
            case 3:
                full = true
                askedAgain = false
                retryAt = Date().addingTimeInterval(Self.fullRetry)
                lastReceived = .distantPast
                markDisconnected()
            case 4:
                lastReceived = .distantPast
            default:
                sendAck(0)
            }
            return
        }
        if flags & Self.ackReply != 0 {
            let acked = UInt16(b[4]) << 8 | UInt16(b[5])
            unacked = unacked.filter { $0.key > acked }
        }
        if flags & Self.ackRequest != 0 { sendAck(remoteID) }
        if full { full = false }
        if !connected {
            connected = true
            generation += 1
        }

        var i = 12
        while i + 8 <= length {
            let size = Int(b[i]) << 8 | Int(b[i + 1])
            guard size >= 8, i + size <= length else { break }
            let name = String(decoding: b[(i + 4)..<(i + 8)], as: UTF8.self)
            handleCommand(name, Array(b[(i + 8)..<(i + size)]))
            i += size
        }
    }

    private func handleCommand(_ name: String, _ body: [UInt8]) {
        func u16(_ at: Int) -> Int { body.count > at + 1 ? Int(body[at]) << 8 | Int(body[at + 1]) : 0 }
        switch name {
        case "_pin":
            let name = String(decoding: body.prefix(44).prefix { $0 != 0 }, as: UTF8.self)
            if productName != name { productName = name }
        case "InPr" where body.count >= 26:
            // Input properties: source id, then a 20-byte long name.
            let source = u16(0)
            guard source > 0, source < 1000 else { break }
            let name = String(decoding: body[2..<22].prefix { $0 != 0 }, as: UTF8.self)
            if inputNames[source] != name { inputNames[source] = name }
        case "AuxS" where body.count >= 4:
            // Aux source: aux index, unused byte, source id.
            let aux = Int(body[0]), source = u16(2)
            if auxSources[aux] != source { auxSources[aux] = source }
        case "TlSr":
            // Tally by source: count, then source id and state (bit 0 program, bit 1 preview).
            hasSourceTally = true
            var pgm = Set<Int>(), pvw = Set<Int>()
            for k in 0..<u16(0) {
                let at = 2 + 3 * k
                guard body.count > at + 2 else { break }
                let source = u16(at), state = body[at + 2]
                if state & 0x01 != 0 { pgm.insert(source) }
                if state & 0x02 != 0 { pvw.insert(source) }
            }
            if program != pgm { program = pgm }
            if preview != pvw { preview = pvw }
        case "PrgI" where !hasSourceTally && body.first == 0:
            if program != [u16(2)] { program = [u16(2)] }
        case "PrvI" where !hasSourceTally && body.first == 0:
            if preview != [u16(2)] { preview = [u16(2)] }
        default:
            break
        }
    }

    // MARK: - Sending

    /// Routes `source` to aux output `aux` (0-based). False when not connected.
    @discardableResult
    func setAux(_ aux: Int, source: Int) -> Bool {
        guard (0...255).contains(aux), (0...0xFFFF).contains(source) else { return false }
        // Mask (set source), aux index, source id.
        return sendCommand("CAuS", [0x01, UInt8(aux), UInt8(source >> 8), UInt8(source & 0xFF)])
    }

    /// One command in one reliable packet, resent until the switcher
    /// acknowledges it (three tries).
    private func sendCommand(_ name: String, _ body: [UInt8]) -> Bool {
        guard connected else { return false }
        let size = 8 + body.count
        let payload = [UInt8(size >> 8), UInt8(size & 0xFF), 0, 0] + Array(name.utf8) + body
        let length = 12 + payload.count
        localID = (localID + 1) & 0x7FFF
        let id = localID
        var packet = [UInt8](repeating: 0, count: 12)
        packet[0] = 0x08 | UInt8((length >> 8) & 0x07)
        packet[1] = UInt8(length & 0xFF)
        packet[2] = UInt8(sessionID >> 8); packet[3] = UInt8(sessionID & 0xFF)
        packet[10] = UInt8(id >> 8); packet[11] = UInt8(id & 0xFF)
        packet += payload
        unacked[id] = packet
        send(packet)
        Task { [weak self] in
            for _ in 0..<2 {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, let again = self.unacked[id] else { return }
                self.send(again)
            }
            try? await Task.sleep(for: .milliseconds(250))
            self?.unacked[id] = nil
        }
        return true
    }
}
