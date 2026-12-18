import Foundation
import Network
import Observation

/// Ties it together: the camera the RM-IP500 has selected, held steady for a
/// moment, is looked up in the camera → ATEM input table and routed to the
/// chosen aux output.
@MainActor @Observable
final class AppModel {
    /// One camera the panel controls and the ATEM input it is on.
    struct Mapping: Codable, Identifiable, Equatable {
        var id: String { ip }
        var ip: String
        var name: String = ""
        /// ATEM source id (1 = input 1); nil = not routed.
        var input: Int?
    }

    let rm = RMSelection()
    let atem = ATEMSwitcher()
    /// The Setup tab: controllers and cameras found on the network.
    let finder = DeviceFinder()

    private let defaults = UserDefaults.standard

    var mappings: [Mapping] { didSet { saveMappings(); applyIfNeeded() } }
    /// "192.0.2.240" or "host:port"; empty = no ATEM.
    private(set) var atemHost: String
    /// Aux output, 1-based as on the ATEM's front panel.
    var aux: Int { didSet { defaults.set(aux, forKey: "atem.aux"); applyIfNeeded() } }
    /// Route the selection to the aux (off: only show it).
    var follow: Bool { didSet { defaults.set(follow, forKey: "atem.follow"); applyIfNeeded() } }

    /// The panel's selection, held steady: a new camera counts once it has
    /// stayed selected for `holdTime`; no selection keeps the last.
    private(set) var heldIP: String?
    /// What was last sent to the aux, for the status line.
    private(set) var lastRouted: (ip: String, input: Int, at: Date)?
    private(set) var routeNote: String?

    static let holdTime: TimeInterval = 0.8
    @ObservationIgnored private var candidate: (ip: String, since: Date)?
    @ObservationIgnored private var lastSentKey: String?
    @ObservationIgnored private var tick: Timer?

    init() {
        if let data = defaults.data(forKey: "mappings"),
           let stored = try? JSONDecoder().decode([Mapping].self, from: data) {
            mappings = stored
        } else {
            mappings = []
        }
        atemHost = defaults.string(forKey: "atem.host") ?? ""
        let storedAux = defaults.integer(forKey: "atem.aux")
        aux = storedAux > 0 ? storedAux : 1
        follow = defaults.object(forKey: "atem.follow") as? Bool ?? true
        connectATEM()
        tick = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
    }

    func setATEMHost(_ host: String) {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        atemHost = trimmed
        defaults.set(trimmed, forKey: "atem.host")
        connectATEM()
    }

    private func connectATEM() {
        lastSentKey = nil
        // "host:port" for a switcher (or the mock) on another port.
        let parts = atemHost.split(separator: ":")
        if parts.count == 2, let port = UInt16(parts[1]), let p = NWEndpoint.Port(rawValue: port) {
            atem.port = p
            atem.connect(to: String(parts[0]))
        } else {
            atem.port = 9910
            atem.connect(to: atemHost)
        }
    }

    func mapping(for ip: String?) -> Mapping? {
        guard let ip else { return nil }
        return mappings.first { $0.ip == ip }
    }

    /// The name from the table, else the name the camera reported in Setup.
    func displayName(_ ip: String) -> String {
        var name = mapping(for: ip)?.name ?? ""
        if name.isEmpty { name = finder.devices.first { $0.ip == ip }?.name ?? "" }
        return name.isEmpty ? ip : "\(name) (\(ip))"
    }

    func addMapping(ip: String) {
        let ip = ip.trimmingCharacters(in: .whitespaces)
        guard Self.isIPv4(ip), mapping(for: ip) == nil else { return }
        mappings.append(Mapping(ip: ip))
        mappings.sort { $0.ip.localizedStandardCompare($1.ip) == .orderedAscending }
    }

    func removeMapping(ip: String) {
        mappings.removeAll { $0.ip == ip }
    }

    func setInput(_ input: Int?, for ip: String) {
        guard let index = mappings.firstIndex(where: { $0.ip == ip }) else { return }
        mappings[index].input = input
    }

    func setName(_ name: String, for ip: String) {
        guard let index = mappings.firstIndex(where: { $0.ip == ip }) else { return }
        mappings[index].name = name
    }

    // MARK: - Following

    private func update() {
        // Cameras seen on the wire join the table, without an input yet.
        for ip in rm.traffic.keys where mapping(for: ip) == nil && Self.isIPv4(ip) {
            addMapping(ip: ip)
        }
        updateHold()
        applyIfNeeded()
    }

    private func updateHold() {
        guard let now = rm.selectedIP else { candidate = nil; return }
        if now == heldIP { candidate = nil; return }
        if heldIP == nil { heldIP = now; return }
        if candidate?.ip != now { candidate = (now, Date()); return }
        if let since = candidate?.since, Date().timeIntervalSince(since) >= Self.holdTime {
            heldIP = now
            candidate = nil
        }
    }

    /// Sends the aux once per change of selection, input, aux or connection;
    /// a source switched by hand on the ATEM is left alone until one of those changes.
    private func applyIfNeeded() {
        guard follow, rm.listening, let ip = heldIP else { return }
        guard let input = mapping(for: ip)?.input else {
            routeNote = "\(displayName(ip)) has no ATEM input in the table."
            return
        }
        guard atem.connected else { return }
        let key = "\(ip)|\(input)|\(aux)|\(atem.generation)"
        guard key != lastSentKey else { return }
        lastSentKey = key
        if atem.auxSources[aux - 1] != input { atem.setAux(aux - 1, source: input) }
        lastRouted = (ip, input, Date())
        routeNote = nil
    }

    private func saveMappings() {
        if let data = try? JSONEncoder().encode(mappings) { defaults.set(data, forKey: "mappings") }
    }

    // MARK: - Helpers

    static func isIPv4(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
    }

    /// Input label: "3 · CAM 3" with the ATEM's name when known.
    func inputLabel(_ input: Int) -> String {
        if let name = atem.inputNames[input], !name.isEmpty { return "\(input) · \(name)" }
        return "Input \(input)"
    }

    func stopAll() {
        rm.stop()
        atem.disconnect()
    }
}
