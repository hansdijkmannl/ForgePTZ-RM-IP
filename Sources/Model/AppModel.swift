import Foundation
import Network
import Observation

/// Ties it together: the camera the RM-IP500 has selected, held steady for a
/// moment, is looked up in the camera → input table and routed to the chosen
/// destination: an ATEM aux, a vMix output or preview, or a Ross Carbonite aux.
@MainActor @Observable
final class AppModel {
    /// One camera the panel controls and the input it is on.
    struct Mapping: Codable, Identifiable, Equatable {
        var id: String { ip }
        var ip: String
        var name: String = ""
        /// Input number on the destination (1 = input 1); nil = not routed.
        var input: Int?
    }

    /// Where the selected camera is routed.
    enum Destination: String, CaseIterable {
        case atem, vmix, ross

        var title: String {
            switch self {
            case .atem: "ATEM"
            case .vmix: "vMix"
            case .ross: "Ross Carbonite"
            }
        }
    }

    let rm = RMSelection()
    let atem = ATEMSwitcher()
    let vmix = VMixClient()
    let ross = RossTalkClient()
    /// The Setup tab: controllers and cameras found on the network.
    let finder = DeviceFinder()
    /// The cameras' own tally lamps, over VISCA.
    @ObservationIgnored let tally = ViscaTally()

    private let defaults = UserDefaults.standard

    var mappings: [Mapping] { didSet { saveMappings(); applyIfNeeded() } }

    var destination: Destination {
        didSet {
            guard destination != oldValue else { return }
            defaults.set(destination.rawValue, forKey: "destination")
            connectDestination()
        }
    }
    /// "192.0.2.240" or "host:port"; empty = no ATEM.
    private(set) var atemHost: String
    /// ATEM aux output, 1-based as on the ATEM's front panel.
    var aux: Int { didSet { defaults.set(aux, forKey: "atem.aux"); applyIfNeeded() } }
    /// "192.0.2.20" or "host:port" (default 8088); empty = no vMix.
    private(set) var vmixHost: String
    var vmixTarget: VMixClient.Target { didSet { defaults.set(vmixTarget.rawValue, forKey: "vmix.target"); applyIfNeeded() } }
    /// "192.0.2.30" or "host:port" (default 7788); empty = no Carbonite.
    private(set) var rossHost: String
    /// Carbonite aux bus, 1-based.
    var rossAux: Int { didSet { defaults.set(rossAux, forKey: "ross.aux"); applyIfNeeded() } }
    /// Route the selection (off: only show it).
    var follow: Bool { didSet { defaults.set(follow, forKey: "atem.follow"); applyIfNeeded() } }
    /// Light the cameras' tally lamps from the switcher: red program, green preview.
    var tallyLamps: Bool { didSet { defaults.set(tallyLamps, forKey: "tally.lamps"); updateTally() } }

    /// The panel's selection, held steady: a new camera counts once it has
    /// stayed selected for `holdTime`; no selection keeps the last.
    private(set) var heldIP: String?
    /// What was last sent, for the status line.
    private(set) var lastRouted: (ip: String, input: Int, at: Date)?
    private(set) var routeNote: String?

    static let holdTime: TimeInterval = 0.8
    @ObservationIgnored private var candidate: (ip: String, since: Date)?
    @ObservationIgnored private var lastSentKey: String?
    @ObservationIgnored private var tick: Timer?
    @ObservationIgnored private var tallyRefresh: Timer?

    init() {
        if let data = defaults.data(forKey: "mappings"),
           let stored = try? JSONDecoder().decode([Mapping].self, from: data) {
            mappings = stored
        } else {
            mappings = []
        }
        destination = Destination(rawValue: defaults.string(forKey: "destination") ?? "") ?? .atem
        atemHost = defaults.string(forKey: "atem.host") ?? ""
        let storedAux = defaults.integer(forKey: "atem.aux")
        aux = storedAux > 0 ? storedAux : 1
        vmixHost = defaults.string(forKey: "vmix.host") ?? ""
        vmixTarget = VMixClient.Target(rawValue: defaults.string(forKey: "vmix.target") ?? "") ?? .preview
        rossHost = defaults.string(forKey: "ross.host") ?? ""
        let storedRossAux = defaults.integer(forKey: "ross.aux")
        rossAux = storedRossAux > 0 ? storedRossAux : 1
        follow = defaults.object(forKey: "atem.follow") as? Bool ?? true
        tallyLamps = defaults.bool(forKey: "tally.lamps")
        rm.ownSourcePort = tally?.localPort ?? 0
        rm.resume()
        connectDestination()
        tick = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        // A Sony camera turns a lamp off after 15 s without "on".
        tallyRefresh = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            self?.tally?.refresh()
        }
    }

    // MARK: - Destination

    func setATEMHost(_ host: String) {
        atemHost = Self.trimmed(host)
        defaults.set(atemHost, forKey: "atem.host")
        connectDestination()
    }

    func setVMixHost(_ host: String) {
        vmixHost = Self.trimmed(host)
        defaults.set(vmixHost, forKey: "vmix.host")
        connectDestination()
    }

    func setRossHost(_ host: String) {
        rossHost = Self.trimmed(host)
        defaults.set(rossHost, forKey: "ross.host")
        connectDestination()
    }

    /// Only the chosen destination is connected; the others stay quiet.
    private func connectDestination() {
        lastSentKey = nil
        lastRouted = nil
        routeNote = nil
        switch destination {
        case .atem:
            vmix.disconnect()
            ross.disconnect()
            // "host:port" for a switcher (or the mock) on another port.
            let parts = atemHost.split(separator: ":")
            if parts.count == 2, let port = UInt16(parts[1]), let p = NWEndpoint.Port(rawValue: port) {
                atem.port = p
                atem.connect(to: String(parts[0]))
            } else {
                atem.port = 9910
                atem.connect(to: atemHost)
            }
        case .vmix:
            atem.disconnect()
            ross.disconnect()
            vmix.connect(to: vmixHost)
        case .ross:
            atem.disconnect()
            vmix.disconnect()
            ross.connect(to: rossHost)
        }
    }

    /// The address of the chosen destination; empty when none is set.
    var destinationHost: String {
        switch destination {
        case .atem: atemHost
        case .vmix: vmixHost
        case .ross: rossHost
        }
    }

    var destinationConnected: Bool {
        switch destination {
        case .atem: atem.connected
        case .vmix: vmix.connected
        case .ross: ross.connected
        }
    }

    /// Where the selection goes, for the status line: "AUX 2", "vMix Preview", "Carbonite AUX 1".
    var destinationTarget: String {
        switch destination {
        case .atem: "AUX \(aux)"
        case .vmix: "vMix \(vmixTarget.title)"
        case .ross: "Carbonite AUX \(rossAux)"
        }
    }

    /// Input names the destination reports (the Carbonite reports none).
    var inputNames: [Int: String] {
        switch destination {
        case .atem: atem.inputNames
        case .vmix: vmix.inputNames
        case .ross: [:]
        }
    }

    // MARK: - Cameras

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
        tally?.forget(except: Set(mappings.map(\.ip)))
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
        updateTally()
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

    /// Sends once per change of selection, input, target or connection; a
    /// source switched by hand on the switcher is left alone until one of those changes.
    private func applyIfNeeded() {
        guard follow, rm.listening, let ip = heldIP else { return }
        guard let input = mapping(for: ip)?.input else {
            routeNote = "\(displayName(ip)) has no input in the table."
            return
        }
        guard destinationConnected else { return }
        let key: String
        switch destination {
        case .atem: key = "atem|\(ip)|\(input)|\(aux)|\(atem.generation)"
        case .vmix: key = "vmix|\(ip)|\(input)|\(vmixTarget.rawValue)|\(vmix.generation)"
        case .ross: key = "ross|\(ip)|\(input)|\(rossAux)|\(ross.generation)"
        }
        guard key != lastSentKey else { return }
        lastSentKey = key
        switch destination {
        case .atem:
            if atem.auxSources[aux - 1] != input { atem.setAux(aux - 1, source: input) }
        case .vmix:
            if !(vmixTarget == .preview && vmix.preview == input) { vmix.route(input: input, to: vmixTarget) }
        case .ross:
            ross.route(input: input, toAux: rossAux)
        }
        lastRouted = (ip, input, Date())
        routeNote = nil
    }

    // MARK: - Tally lamps

    /// The ATEM and vMix report program and preview; RossTalk can't.
    var tallySupported: Bool { destination != .ross }

    /// What the switcher has a camera on, from its input in the table: shown in
    /// the app whether or not the camera lamps follow it.
    func tallyState(for ip: String?) -> ViscaTally.Lamp {
        guard let ip, tallySupported, destinationConnected, let input = mapping(for: ip)?.input else { return .off }
        let (program, preview): (Set<Int>, Set<Int>) = switch destination {
        case .atem: (atem.program, atem.preview)
        case .vmix: (vmix.tallyProgram, vmix.tallyPreview)
        case .ross: ([], [])
        }
        if program.contains(input) { return .program }
        if preview.contains(input) { return .preview }
        return .off
    }

    /// What the camera's own lamps show: the tally, when camera tally is on.
    func lamp(for ip: String) -> ViscaTally.Lamp {
        tallyLamps ? tallyState(for: ip) : .off
    }

    @ObservationIgnored private var lampsLit = false

    /// Sends what changed; with tally off, puts out what this app lit.
    private func updateTally() {
        guard let tally else { return }
        guard tallyLamps, tallySupported else {
            if lampsLit { tally.releaseAll(); lampsLit = false }
            return
        }
        lampsLit = true
        // Every camera in the table, so one taken off its input goes dark too.
        for m in mappings { tally.set(lamp(for: m.ip), for: m.ip) }
    }

    private func saveMappings() {
        if let data = try? JSONEncoder().encode(mappings) { defaults.set(data, forKey: "mappings") }
    }

    // MARK: - Helpers

    static func isIPv4(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
    }

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Input label: "3 · CAM 3" with the destination's name when known.
    func inputLabel(_ input: Int) -> String {
        if let name = inputNames[input], !name.isEmpty { return "\(input) · \(name)" }
        return "Input \(input)"
    }

    func stopAll() {
        tally?.releaseAll()
        rm.stop()
        atem.disconnect()
        vmix.disconnect()
        ross.disconnect()
    }
}
