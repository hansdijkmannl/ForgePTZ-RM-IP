import Foundation
import Observation

/// One button of an RM-IP controller: the camera it controls, or empty.
struct CameraSlot: Equatable, Hashable {
    var mac: String
    var ip: String
    var name: String

    static let empty = CameraSlot(mac: "", ip: "", name: "")
    var isEmpty: Bool { mac.isEmpty && ip.isEmpty }
}

/// The camera table of an RM-IP500: 112 slots, of which CAM001–CAM100 are
/// Group1-1 … Group10-10 (ten buttons per group).
///
/// Protocol, found by watching Sony's RM-IP Setup Tool talk to a real
/// RM-IP500 (same UDP 52380 framing as the network setting):
///
///   read   02 "ENQ:camtable1" FF 03  …  "ENQ:camtable4"
///          → "MAC:<panel>" "INFO:camtableN" "CAM001:<cam-mac>:<ip>:<name>" … (28 slots each;
///            an empty slot is "CAM005:::")
///   write  "MAC:<panel>" "CAMxxx:<cam-mac>:<ip>:<name>" … with only the changed slots
///          → "ACK:<panel-mac>" or "NAK:…"
///
/// Unlike a network setting, a table write leaves the controller in Update Mode.
enum CameraTable {
    static let groups = 10
    static let buttonsPerGroup = 10
    static let slotsPerMessage = 28
    static let messageCount = 4

    static func slot(group: Int, button: Int) -> Int { (group - 1) * buttonsPerGroup + button }
    static func key(_ slot: Int) -> String { String(format: "CAM%03d", slot) }
    static func label(_ slot: Int) -> String {
        "Group\((slot - 1) / buttonsPerGroup + 1)-\((slot - 1) % buttonsPerGroup + 1)"
    }

    /// "CAM001" field value "<mac>:<ip>:<name>" → slot number and contents.
    static func parse(key: String, value: String) -> (Int, CameraSlot)? {
        guard key.hasPrefix("CAM"), let number = Int(key.dropFirst(3)) else { return nil }
        let parts = value.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else { return (number, .empty) }
        return (number, CameraSlot(mac: parts[0], ip: parts[1], name: parts[2]))
    }

    enum Failure: LocalizedError {
        case socket(String), noAnswer(Int), refused(String)

        var errorDescription: String? {
            switch self {
            case .socket(let detail): return detail
            case .noAnswer(let part): return "The controller didn't answer (part \(part) of the camera table)."
            case .refused(let detail): return detail.isEmpty ? "The controller refused (NAK)." : "The controller refused: \(detail)"
            }
        }
    }

    /// Reads all slots from the controller at `ip`. Blocking; call off the main thread.
    static func read(panelIP ip: String, panelMAC mac: String) -> Result<[Int: CameraSlot], Failure> {
        let socket: NetworkSettingSocket
        do { socket = try NetworkSettingSocket() } catch { return .failure(.socket(error.localizedDescription)) }
        var slots: [Int: CameraSlot] = [:]
        for part in 1...messageCount {
            var answered = false
            // Two tries per part; replies come back as broadcast to our port.
            for _ in 0..<2 where !answered {
                socket.send(NetworkSetting.encode([("ENQ", "camtable\(part)")]), to: ip)
                let end = Date().addingTimeInterval(1.5)
                while Date() < end, !answered {
                    guard let (data, _) = socket.receive(), let fields = NetworkSetting.decode(data),
                          fields.first?.key == "MAC", fields.first?.value.caseInsensitiveCompare(mac) == .orderedSame,
                          fields.contains(where: { $0.key == "INFO" && $0.value == "camtable\(part)" })
                    else { continue }
                    for field in fields {
                        if let (number, slot) = parse(key: field.key, value: field.value) { slots[number] = slot }
                    }
                    answered = true
                }
            }
            guard answered else { return .failure(.noAnswer(part)) }
        }
        return .success(slots)
    }

    /// Writes only `changes`, in messages of at most 28 slots, each confirmed
    /// with ACK before the next. Blocking; call off the main thread.
    static func write(_ changes: [Int: CameraSlot], panelIP ip: String, panelMAC mac: String) -> Result<Void, Failure> {
        let socket: NetworkSettingSocket
        do { socket = try NetworkSettingSocket() } catch { return .failure(.socket(error.localizedDescription)) }
        let ordered = changes.keys.sorted()
        for (index, start) in stride(from: 0, to: ordered.count, by: slotsPerMessage).enumerated() {
            let chunk = ordered[start..<min(start + slotsPerMessage, ordered.count)]
            var fields = [("MAC", mac)]
            for number in chunk {
                let slot = changes[number] ?? .empty
                fields.append((key(number), "\(slot.mac):\(slot.ip):\(slot.name)"))
            }
            socket.send(NetworkSetting.encode(fields), to: ip)
            var outcome: Result<Void, Failure>?
            let end = Date().addingTimeInterval(3)
            while Date() < end, outcome == nil {
                guard let (data, _) = socket.receive(), let reply = NetworkSetting.decode(data) else { continue }
                if let ack = reply.first(where: { $0.key == "ACK" }), ack.value.caseInsensitiveCompare(mac) == .orderedSame {
                    outcome = .success(())
                } else if let nak = reply.first(where: { $0.key == "NAK" }), nak.value.localizedCaseInsensitiveContains(mac) {
                    let detail = nak.value.replacingOccurrences(of: mac, with: "", options: .caseInsensitive)
                        .trimmingCharacters(in: .whitespaces)
                    outcome = .failure(.refused(detail))
                }
            }
            switch outcome {
            case .success?: continue
            case .failure(let failure)?: return .failure(failure)
            case nil: return .failure(.noAnswer(index + 1))
            }
        }
        return .success(())
    }
}

/// Camera table of one controller as shown and edited in the UI.
@MainActor @Observable
final class CameraTableModel {
    let panelIP: String
    let panelMAC: String

    /// What the controller last reported.
    private(set) var stored: [Int: CameraSlot] = [:]
    /// Edits not sent yet.
    var edits: [Int: CameraSlot] = [:]
    private(set) var loaded = false
    private(set) var busy = false
    var error: String?

    init(panelIP: String, panelMAC: String) {
        self.panelIP = panelIP
        self.panelMAC = panelMAC
    }

    func slot(_ number: Int) -> CameraSlot { edits[number] ?? stored[number] ?? .empty }

    func set(_ number: Int, to slot: CameraSlot) {
        if slot == (stored[number] ?? .empty) { edits[number] = nil } else { edits[number] = slot }
    }

    var hasEdits: Bool { !edits.isEmpty }

    /// Number of assigned buttons in a group, for the group picker.
    func assigned(inGroup group: Int) -> Int {
        (1...CameraTable.buttonsPerGroup).filter { !slot(CameraTable.slot(group: group, button: $0)).isEmpty }.count
    }

    /// "Group1-2: FR7-02 → FR7-03" lines for the confirmation.
    var summary: [String] {
        edits.keys.sorted().map { number in
            func describe(_ slot: CameraSlot) -> String { slot.isEmpty ? "—" : "\(slot.name) (\(slot.ip))" }
            return "\(CameraTable.label(number)): \(describe(stored[number] ?? .empty)) → \(describe(edits[number]!))"
        }
    }

    func refresh() {
        guard !busy else { return }
        busy = true
        error = nil
        let ip = panelIP, mac = panelMAC
        Task {
            let result = await Task.detached { CameraTable.read(panelIP: ip, panelMAC: mac) }.value
            switch result {
            case .success(let slots):
                stored = slots
                edits = [:]
                loaded = true
            case .failure(let failure):
                error = failure.localizedDescription
            }
            busy = false
        }
    }

    /// Sends the edits; on success the table is read back to confirm.
    func apply() async -> Bool {
        guard !busy, hasEdits else { return false }
        busy = true
        error = nil
        let changes = edits, ip = panelIP, mac = panelMAC
        let result = await Task.detached { CameraTable.write(changes, panelIP: ip, panelMAC: mac) }.value
        busy = false
        switch result {
        case .success:
            refresh()
            return true
        case .failure(let failure):
            error = failure.localizedDescription
            return false
        }
    }
}
