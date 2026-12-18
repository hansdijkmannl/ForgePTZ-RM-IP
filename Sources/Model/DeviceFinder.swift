import Foundation
import Observation

/// One controller or camera that answered the network inquiry.
struct Device: Identifiable, Hashable {
    var id: String { mac }
    let mac: String
    let replyFrom: String
    var model: String
    var softVersion: String
    var ip: String
    var mask: String
    var gateway: String
    var name: String
    /// "on" while the device accepts settings (Update Mode on an RM-IP500).
    var writable: Bool
    /// Everything the device reported, for the details panel.
    var fields: [Field]

    struct Field: Hashable {
        let key: String
        let value: String
    }

    var isController: Bool { model.uppercased().hasPrefix("RM-") }

    init?(fields raw: [(key: String, value: String)], from address: String) {
        func value(_ key: String) -> String { raw.first { $0.key == key }?.value ?? "" }
        guard !value("MAC").isEmpty else { return nil }
        mac = value("MAC")
        replyFrom = address
        model = value("MODEL")
        softVersion = value("SOFTVERSION")
        ip = value("IPADR")
        mask = value("MASK")
        gateway = value("GATEWAY")
        name = value("NAME")
        writable = value("WRITE").lowercased() == "on"
        fields = raw.map { Field(key: $0.key, value: $0.value) }
    }
}

/// New network settings for one device.
struct NetworkChange: Equatable {
    var name: String
    var ip: String
    var mask: String
    var gateway: String

    init(_ device: Device) {
        name = device.name
        ip = device.ip
        mask = device.mask
        gateway = device.gateway
    }

    /// Name: at most 8 characters from the set Sony's setup tool allows.
    static let nameCharacters = CharacterSet(charactersIn:
        " ,!#$&'()*+-./0123456789;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvwxyz{|}")

    var problems: [String] {
        var out: [String] = []
        if name.isEmpty || name.count > 8 { out.append("Name must be 1–8 characters.") }
        if !name.unicodeScalars.allSatisfy(Self.nameCharacters.contains) {
            out.append("Name contains a character the device doesn't accept.")
        }
        for (label, value) in [("IP address", ip), ("Subnet mask", mask), ("Gateway", gateway)]
        where !Self.isIPv4(value) {
            out.append("\(label) is not a valid IPv4 address.")
        }
        return out
    }

    static func isIPv4(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { Int($0).map { (0...255).contains($0) } ?? false }
    }
}

@MainActor @Observable
final class DeviceFinder {
    private(set) var devices: [Device] = []
    private(set) var searching = false
    private(set) var lastSearch: Date?
    var error: String?

    var controllers: [Device] { devices.filter(\.isController) }
    var cameras: [Device] { devices.filter { !$0.isController } }

    /// Broadcasts the inquiry on every interface and collects answers for 2 s.
    func search() {
        guard !searching else { return }
        searching = true
        error = nil
        Task {
            let result = await Task.detached { () -> Result<[Device], Error> in
                do {
                    let socket = try NetworkSettingSocket()
                    // Broadcast reaches cameras even on another subnet of the same
                    // segment; the RM-IP500 only answers an inquiry sent to it
                    // directly, so also ask every address of our own subnets.
                    for address in NetworkSetting.broadcastAddresses() {
                        socket.send(NetworkSetting.inquiry, to: address)
                    }
                    for host in NetworkSetting.subnetHosts() {
                        socket.send(NetworkSetting.inquiry, to: host)
                    }
                    var found: [String: Device] = [:]
                    let end = Date().addingTimeInterval(2)
                    while Date() < end {
                        guard let (data, from) = socket.receive(),
                              let fields = NetworkSetting.decode(data),
                              let device = Device(fields: fields, from: from) else { continue }
                        found[device.mac] = device
                    }
                    return .success(Array(found.values))
                } catch {
                    return .failure(error)
                }
            }.value
            switch result {
            case .success(let found):
                devices = found.sorted { ($0.isController ? 0 : 1, $0.ip) < ($1.isController ? 0 : 1, $1.ip) }
            case .failure(let failure):
                error = failure.localizedDescription
            }
            lastSearch = Date()
            searching = false
        }
    }

    enum ApplyResult: Equatable {
        case accepted, refused(String), noAnswer
    }

    /// Sends new network settings to one device (by MAC, broadcast — its current
    /// IP may not be reachable) and waits up to 3 s for ACK or NAK.
    func apply(_ change: NetworkChange, to device: Device) async -> ApplyResult {
        let message = NetworkSetting.encode([
            ("MAC", device.mac), ("IPADR", change.ip), ("MASK", change.mask),
            ("GATEWAY", change.gateway), ("NAME", change.name),
        ])
        let result = await Task.detached { () -> ApplyResult in
            guard let socket = try? NetworkSettingSocket() else { return .noAnswer }

            func awaitAnswer(for seconds: TimeInterval) -> ApplyResult? {
                let end = Date().addingTimeInterval(seconds)
                while Date() < end {
                    guard let (data, _) = socket.receive(), let fields = NetworkSetting.decode(data) else { continue }
                    if let ack = fields.first(where: { $0.key == "ACK" }), ack.value.caseInsensitiveCompare(device.mac) == .orderedSame || ack.value.isEmpty {
                        return .accepted
                    }
                    if let nak = fields.first(where: { $0.key == "NAK" }), nak.value.isEmpty || nak.value.localizedCaseInsensitiveContains(device.mac) {
                        return .refused(nak.value)
                    }
                }
                return nil
            }

            // Straight to the address it answered from (the RM-IP500 ignores
            // broadcasts). Only if that gets no answer, broadcast once per
            // interface — never both at once, as a setting may restart it.
            socket.send(message, to: device.replyFrom)
            if let answer = awaitAnswer(for: 1.5) { return answer }
            for address in NetworkSetting.broadcastAddresses(includeLimited: false) { socket.send(message, to: address) }
            return awaitAnswer(for: 2) ?? .noAnswer
        }.value
        // Devices may restart after a change; look again once they're back.
        if result == .accepted {
            Task {
                try? await Task.sleep(for: .seconds(4))
                search()
            }
        }
        return result
    }

    /// The device list as CSV, for keeping a record of a setup.
    func csv() -> String {
        var lines = ["Type,Name,Model,IP address,Subnet mask,Gateway,MAC address,Version,Update mode"]
        for d in devices {
            let row = [d.isController ? "Controller" : "Camera", d.name, d.model, d.ip, d.mask, d.gateway,
                       d.mac, d.softVersion, d.writable ? "on" : "off"]
            lines.append(row.map { $0.contains(",") ? "\"\($0)\"" : $0 }.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
