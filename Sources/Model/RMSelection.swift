import Foundation
import Observation

/// Which camera an RM-IP500 has selected, read from its VISCA-over-IP traffic.
///
/// The panel sends a dense stream of commands (UDP 52381) to the camera it has
/// selected and only short polls to the others; the busiest panel → camera
/// destination in a short window is the selection.
///
/// The Mac has to see that traffic: either it sits between the panel and the
/// switch as a network bridge (two spare USB-Ethernet adapters, bridged by
/// macOS), or a switch port mirrors the panel's port to one of the Mac's ports.
@MainActor @Observable
final class RMSelection {
    enum Tap: String { case bridge, mirror }

    struct Interface: Identifiable, Hashable {
        var id: String { device }
        let device: String
        let port: String
        let active: Bool
        var title: String { port == device ? device : "\(port) (\(device))" }
    }

    /// One panel seen on the wire and what it has selected.
    struct Panel: Identifiable, Equatable {
        var id: String { ip }
        let ip: String
        var selected: String?
        var changedAt: Date?
    }

    /// Our own bridge. Not bridge0: on Macs with Thunderbolt that is the
    /// Thunderbolt Bridge, which must stay as it is.
    static let bridgeName = "bridge7"

    private let defaults = UserDefaults.standard

    var tap: Tap { didSet { defaults.set(tap.rawValue, forKey: "rm.tap") } }
    /// Bridge: the adapter the RM-IP500 is plugged into. Mirror: the port that receives the mirror.
    var panelSide: String { didSet { defaults.set(panelSide, forKey: "rm.panelSide") } }
    /// Bridge: the adapter that goes to the switch.
    var networkSide: String { didSet { defaults.set(networkSide, forKey: "rm.networkSide") } }
    /// Listen on launch and keep listening.
    private(set) var enabled: Bool { didSet { defaults.set(enabled, forKey: "rm.enabled") } }

    private(set) var interfaces: [Interface] = []
    /// Members of our bridge, empty when it isn't there.
    private(set) var bridgeMembers: [String] = []
    /// Source port of this app's own VISCA (the tally lamps): those packets are
    /// not the panel's and are left out of the selection.
    @ObservationIgnored var ownSourcePort: UInt16 = 0
    private(set) var listening = false
    private(set) var panels: [Panel] = []
    /// Cameras seen receiving commands, with their packets in the last window.
    private(set) var traffic: [String: Int] = [:]
    private(set) var lastPacket: Date?
    var message: String?
    var error: String?
    private(set) var busy = false

    @ObservationIgnored private var detector: SelectionDetector?
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var stopping = false

    init() {
        tap = Tap(rawValue: defaults.string(forKey: "rm.tap") ?? "") ?? .bridge
        panelSide = defaults.string(forKey: "rm.panelSide") ?? ""
        networkSide = defaults.string(forKey: "rm.networkSide") ?? ""
        enabled = defaults.bool(forKey: "rm.enabled")
        refreshInterfaces()
    }

    /// Starts listening when it was on last time. Called once the owner has set
    /// `ownSourcePort`.
    func resume() {
        if enabled { start() }
    }

    var bridgeActive: Bool { !bridgeMembers.isEmpty }
    var bridgeMatches: Bool {
        Set(bridgeMembers) == Set([panelSide, networkSide]) && !panelSide.isEmpty
    }

    /// The interface tcpdump listens on: the panel's side of the bridge, or the mirror port.
    var captureInterface: String { panelSide }

    /// The camera IP a panel has selected; the first panel when there are more.
    var selectedIP: String? { panels.first { $0.selected != nil }?.selected }

    /// Whether the camera at `host` ("192.0.2.11" or with ":port") is selected on a panel.
    func isSelected(host: String) -> Bool {
        let ip = host.split(separator: ":").first.map(String.init) ?? host
        return panels.contains { $0.selected == ip }
    }

    // MARK: - Interfaces

    /// Wired ports from `networksetup`, plus whatever `ifconfig` lists that is
    /// plain Ethernet (enX), with link state.
    func refreshInterfaces() {
        let ports = Self.run("/usr/sbin/networksetup", ["-listallhardwareports"]) ?? ""
        var names: [String: String] = [:]
        var virtual: Set<String> = []
        var port = "", device = ""
        for line in ports.split(separator: "\n") {
            if line.hasPrefix("Hardware Port: ") { port = String(line.dropFirst(15)) }
            if line.hasPrefix("Device: ") { device = String(line.dropFirst(8)); names[device] = port }
            // A locally administered address (second bit of the first byte) is a
            // virtual port of macOS itself, not a socket a cable goes into.
            if line.hasPrefix("Ethernet Address: "), let first = UInt8(line.dropFirst(18).prefix(2), radix: 16),
               first & 0x02 != 0 {
                virtual.insert(device)
            }
        }
        let all = (Self.run("/sbin/ifconfig", ["-l"]) ?? "").split(separator: " ").map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var found: [Interface] = []
        for device in all where device.hasPrefix("en") {
            let portName = names[device] ?? device
            // Wi-Fi and Thunderbolt ports can't take an Ethernet cable from the panel.
            if portName.contains("Wi-Fi") || portName.hasPrefix("Thunderbolt") || virtual.contains(device) { continue }
            let info = Self.run("/sbin/ifconfig", [device]) ?? ""
            found.append(Interface(device: device, port: portName, active: info.contains("status: active")))
        }
        // For testing with tools/mock_panel.py: `defaults write <bundle id> rm.showLoopback -bool true`.
        if defaults.bool(forKey: "rm.showLoopback") {
            found.append(Interface(device: "lo0", port: "Loopback · testing", active: true))
        }
        interfaces = found.sorted { $0.device.localizedStandardCompare($1.device) == .orderedAscending }

        let bridge = Self.run("/sbin/ifconfig", [Self.bridgeName]) ?? ""
        bridgeMembers = bridge.split(separator: "\n").compactMap { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("member: ") else { return nil }
            return t.dropFirst(8).split(separator: " ").first.map(String.init)
        }
    }

    func interface(_ device: String) -> Interface? { interfaces.first { $0.device == device } }

    // MARK: - Bridge

    /// Creates our bridge between the two adapters. macOS asks for an
    /// administrator password (the user types it, the app never sees it).
    func createBridge() {
        let a = panelSide, b = networkSide
        guard Self.isInterfaceName(a), Self.isInterfaceName(b), a != b else {
            error = "Choose two different adapters first."
            return
        }
        let name = Self.bridgeName
        let script = "ifconfig \(name) destroy 2>/dev/null; ifconfig \(a) up && ifconfig \(b) up && "
            + "ifconfig \(name) create && ifconfig \(name) addm \(a) addm \(b) && ifconfig \(name) up"
        runAdmin(script, done: "Bridge on: \(a) ↔ \(b). The RM-IP500 reaches the network through this Mac.")
    }

    func removeBridge() {
        runAdmin("ifconfig \(Self.bridgeName) destroy",
                 done: "Bridge removed. The RM-IP500 has no network until it's plugged into the switch.")
    }

    private func runAdmin(_ script: String, done: String) {
        guard !busy else { return }
        busy = true
        error = nil
        message = nil
        Task {
            let result = await Task.detached { () -> String? in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                let quoted = script.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                process.arguments = ["-e", "do shell script \"\(quoted)\" with administrator privileges"]
                let err = Pipe()
                process.standardError = err
                process.standardOutput = Pipe()
                do { try process.run() } catch { return error.localizedDescription }
                process.waitUntilExit()
                if process.terminationStatus == 0 { return nil }
                let text = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                return text.contains("-128") ? "Cancelled." : text.trimmingCharacters(in: .whitespacesAndNewlines)
            }.value
            busy = false
            refreshInterfaces()
            if let result { error = result } else { message = done }
            // tcpdump on a port that just joined or left a bridge may stop; pick it up again.
            if enabled { restart() }
        }
    }

    // MARK: - Listening

    func setEnabled(_ on: Bool) {
        enabled = on
        on ? start() : stop()
    }

    private func restart() {
        stop()
        start()
    }

    func start() {
        guard process == nil else { return }
        let device = captureInterface
        guard Self.isInterfaceName(device) else {
            error = "Choose the adapter the RM-IP500 is on."
            return
        }
        // An adapter that isn't plugged in: wait for it quietly instead of
        // starting tcpdump every few seconds (which flickered the RM layouts).
        guard if_nametoindex(device) != 0 else {
            error = "\(device) isn't connected: listening starts once it is."
            retryLater()
            return
        }
        guard FileManager.default.isReadableFile(atPath: "/dev/bpf0") else {
            error = "This Mac doesn't let \(AppInfo.name) listen to the network. Install Wireshark's \"ChmodBPF\" "
                + "(or add yourself to the access_bpf group), then log out and in."
            return
        }
        error = nil
        stopping = false
        let detector = SelectionDetector()
        detector.ignoredSourcePort = ownSourcePort
        self.detector = detector

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/tcpdump")
        // -tt: epoch timestamps, -l -U: a line per packet, -s 128: headers only.
        process.arguments = ["-tt", "-l", "-U", "-n", "-s", "128", "-i", device, "udp and dst port 52381"]
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        out.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty { detector.feed(chunk) }
        }
        err.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty { detector.noteError(chunk) }
        }
        process.terminationHandler = { [weak self] _ in
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            let detail = detector.errorText.split(separator: "\n")
                .filter { !$0.contains("listening on") && !$0.contains("verbose output suppressed") }
                .joined(separator: " ")
            Task { @MainActor in self?.captureEnded(detail) }
        }
        do {
            try process.run()
        } catch {
            self.error = "Couldn't start tcpdump: \(error.localizedDescription)"
            return
        }
        self.process = process
        // Only "listening" once tcpdump has kept running for a moment.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, self.process === process, process.isRunning else { return }
            self.listening = true
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluate() }
        }
    }

    func stop() {
        stopping = true
        retryTask?.cancel()
        retryTask = nil
        timer?.invalidate()
        timer = nil
        process?.terminate()
        process = nil
        detector = nil
        listening = false
        panels = []
        traffic = [:]
    }

    private func captureEnded(_ detail: String) {
        guard !stopping, process != nil else { return }
        process = nil
        timer?.invalidate()
        timer = nil
        listening = false
        error = detail.isEmpty ? "Listening stopped." : "Listening stopped: \(detail)"
        // An adapter that was unplugged or re-plugged: try again in a moment.
        retryLater()
    }

    /// One retry at a time, while listening is on and not running.
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    private func retryLater() {
        guard enabled, retryTask == nil else { return }
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self else { return }
            self.retryTask = nil
            if self.enabled && self.process == nil {
                self.refreshInterfaces()
                self.start()
            }
        }
    }

    private func evaluate() {
        guard let detector else { return }
        let state = detector.evaluate(now: Date().timeIntervalSince1970)
        lastPacket = state.lastPacket.map { Date(timeIntervalSince1970: $0) }
        if traffic != state.traffic { traffic = state.traffic }
        var updated: [Panel] = []
        for ip in state.panels {
            let old = panels.first { $0.ip == ip }
            let selected = state.selected[ip]
            let changed = old?.selected != selected ? Date() : old?.changedAt
            updated.append(Panel(ip: ip, selected: selected, changedAt: changed))
        }
        if updated != panels { panels = updated }
    }

    // MARK: - Helpers

    nonisolated static func isInterfaceName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 15 && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    nonisolated static func run(_ path: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()
        do { try process.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }
}

/// Counts panel → camera packets and picks each panel's busiest camera.
/// Fed from tcpdump's reader thread, read from the main thread.
final class SelectionDetector: @unchecked Sendable {
    struct State {
        var panels: [String] = []
        var selected: [String: String] = [:]
        var traffic: [String: Int] = [:]
        var lastPacket: TimeInterval?
    }

    /// Commands in this window count towards a selection. An RM-IP500 at
    /// rest sends the selected camera only about two commands a second (and
    /// the others next to nothing), so the window has to hold a few of those.
    var window: TimeInterval = 1.5
    var minPackets = 2
    /// Set before feeding starts; packets from this source port are skipped.
    var ignoredSourcePort: UInt16 = 0
    var margin = 2
    /// A packet within this time of one the other way is an answer to it.
    private let replyTime: TimeInterval = 0.005

    private let lock = NSLock()
    private var lastSeen: [String: TimeInterval] = [:]
    private var initiates: [String: Int] = [:]
    private var replies: [String: Int] = [:]
    private var sourceCount: [String: Int] = [:]
    private var destinations: [String: Set<String>] = [:]
    private var hits: [String: [String: [TimeInterval]]] = [:]
    private var selected: [String: String] = [:]
    private var last: TimeInterval?
    private var pending = Data()
    private var errors = ""

    /// tcpdump output as it arrives; split into lines here.
    func feed(_ chunk: Data) {
        lock.lock()
        pending.append(chunk)
        var lines: [String] = []
        while let newline = pending.firstIndex(of: 0x0A) {
            lines.append(String(decoding: pending[pending.startIndex..<newline], as: UTF8.self))
            pending.removeSubrange(pending.startIndex...newline)
        }
        lock.unlock()
        lines.forEach(feed(line:))
    }

    func noteError(_ chunk: Data) {
        lock.lock()
        errors += String(decoding: chunk, as: UTF8.self)
        lock.unlock()
    }

    var errorText: String {
        lock.lock()
        defer { lock.unlock() }
        return errors
    }

    /// "1764251234.123456 IP 192.0.2.50.52381 > 192.0.2.11.52381: UDP, length 13"
    func feed(line: String) {
        let parts = line.split(separator: " ")
        guard parts.count >= 5, parts[1] == "IP", parts[3] == ">",
              let time = TimeInterval(parts[0]),
              let src = Self.address(parts[2]), let dst = Self.address(parts[4].dropLast()) else { return }
        // Our own tally commands to the cameras: not panel traffic.
        if ignoredSourcePort != 0, parts[2].hasSuffix(".\(ignoredSourcePort)") { return }
        lock.lock()
        defer { lock.unlock() }
        // Initiator or replier: does it closely follow a packet the other way?
        if let back = lastSeen["\(dst)>\(src)"], time - back <= replyTime {
            replies[src, default: 0] += 1
        } else {
            initiates[src, default: 0] += 1
        }
        lastSeen["\(src)>\(dst)"] = time
        sourceCount[src, default: 0] += 1
        destinations[src, default: []].insert(dst)
        hits[src, default: [:]][dst, default: []].append(time)
        last = time
    }

    /// "192.0.2.50.52381" → "192.0.2.50"
    private static func address(_ text: Substring) -> String? {
        let pieces = text.split(separator: ".")
        guard pieces.count == 5, pieces[4] == "52381" || Int(pieces[4]) != nil else { return nil }
        return pieces[0..<4].joined(separator: ".")
    }

    func evaluate(now: TimeInterval) -> State {
        lock.lock()
        defer { lock.unlock() }
        // Panels start exchanges, cameras answer them. Cameras also send a late
        // "completion" after a move, so they start about half of their traffic
        // themselves; a panel starts nearly all of it. Most panel-like first:
        // anything a panel talks to is a camera and can't be a panel itself.
        func ratio(_ ip: String) -> Double { Double(initiates[ip, default: 0]) / Double(replies[ip, default: 0] + 1) }
        let candidates = Set(initiates.keys).union(replies.keys)
            .filter { initiates[$0, default: 0] > 2 * replies[$0, default: 0] }
            .sorted { ratio($0) > ratio($1) }
        var panels = Set<String>(), cameras = Set<String>()
        for ip in candidates where !cameras.contains(ip) {
            panels.insert(ip)
            cameras.formUnion(destinations[ip] ?? [])
        }
        if panels.isEmpty, let busiest = sourceCount.max(by: { $0.value < $1.value })?.key {
            panels.insert(busiest)
            cameras.formUnion(destinations[busiest] ?? [])
        }

        var state = State()
        let cutoff = now - window
        // Drop old packets everywhere (cameras' answers too), so nothing grows.
        for (source, perDestination) in hits {
            hits[source] = perDestination.compactMapValues { times in
                let recent = times.filter { $0 >= cutoff }
                return recent.isEmpty ? nil : recent
            }
        }
        for panel in panels.sorted() {
            let perCamera = hits[panel] ?? [:]
            let current = selected[panel]
            var best: String?, bestCount = 0, currentCount = 0
            for (camera, recent) in perCamera {
                if camera == current { currentCount = recent.count }
                if recent.count > bestCount { bestCount = recent.count; best = camera }
                state.traffic[camera, default: 0] += recent.count
            }
            if let best, best != current, bestCount >= minPackets, bestCount >= currentCount + margin {
                selected[panel] = best
            }
            state.panels.append(panel)
            if let pick = selected[panel] { state.selected[panel] = pick }
        }
        for camera in cameras where state.traffic[camera] == nil { state.traffic[camera] = 0 }
        state.lastPacket = last
        return state
    }
}
