import SwiftUI

/// The RM-IP500's selection routes an ATEM AUX: status, how the Mac taps the
/// panel's traffic, the ATEM, and the camera → input table.
struct BridgeView: View {
    @Environment(AppModel.self) private var app
    private var rm: RMSelection { app.rm }
    @State private var hostField = ""
    @State private var newIP = ""
    @State private var showSteps = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                statusSection
                connectionSection
                adaptersSection
                if rm.tap == .bridge { bridgeSection }
                listenSection
                destinationSection
                camerasSection
            }
        }
        .background(Theme.background)
        .onAppear {
            hostField = app.destinationHost
            rm.refreshInterfaces()
        }
        // Link lights follow cables being plugged in.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                rm.refreshInterfaces()
            }
        }
    }

    // MARK: - Status

    private enum ListenState { case off, waiting, listening, failed }

    private var listenState: ListenState {
        if rm.listening { return .listening }
        if !rm.enabled { return rm.error == nil ? .off : .failed }
        // On but not running: an adapter that isn't there is waited for quietly.
        if let error = rm.error, error.contains("isn't connected") { return .waiting }
        return rm.error == nil ? .waiting : .failed
    }

    private var statusSection: some View {
        StripSection(title: "Selected on RM-IP500") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 3) {
                        if let ip = app.heldIP {
                            HStack(spacing: 10) {
                                Text(app.displayName(ip))
                                    .font(Theme.valueFont(28)).foregroundStyle(Theme.value)
                                TallyTag(state: app.tallyState(for: ip))
                            }
                            if let input = app.mapping(for: ip)?.input {
                                Text("→ \(app.inputLabel(input))  ·  \(app.destinationTarget)")
                                    .font(Theme.labelFont(13))
                                    .foregroundStyle(app.follow && app.destinationConnected ? Theme.accent : Theme.label)
                            } else {
                                Text("No input set for this camera").sonyLabel(11).foregroundStyle(Theme.accent)
                            }
                        } else {
                            Text("—").font(Theme.valueFont(28)).foregroundStyle(Theme.dim)
                            Text(rm.listening ? "Move the joystick or press a camera button on the panel" : "Not listening")
                                .sonyLabel(10.5)
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        StatusLamp(title: listenTitle, color: listenColor)
                        StatusLamp(title: destinationTitle, color: destinationColor)
                    }
                }
                if let error = rm.error {
                    Label(error, systemImage: listenState == .waiting ? "clock" : "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(listenState == .waiting ? Theme.label : Theme.offline)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let message = rm.message {
                    Label(message, systemImage: "checkmark.circle").font(.caption).foregroundStyle(Theme.online)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var listenTitle: String {
        switch listenState {
        case .off: "Not listening"
        case .waiting: rm.error == nil ? "Starting…" : "Adapter not connected"
        case .listening: "Listening · \(rm.captureInterface)"
        case .failed: "Listening failed"
        }
    }

    private var listenColor: Color {
        switch listenState {
        case .off: Theme.dim
        case .waiting: Theme.accent
        case .listening: Theme.online
        case .failed: Theme.offline
        }
    }

    private var destinationTitle: String {
        let name = app.destination.title
        if app.destinationHost.isEmpty { return "No \(name)" }
        switch app.destination {
        case .atem:
            if app.atem.full { return "ATEM full" }
            return app.atem.connected ? (app.atem.productName ?? "ATEM connected") : "ATEM connecting…"
        case .vmix:
            return app.vmix.connected ? "vMix \(app.vmix.version ?? "")".trimmingCharacters(in: .whitespaces) : "vMix connecting…"
        case .ross:
            return app.ross.connected ? "Carbonite connected" : "Carbonite connecting…"
        }
    }

    private var destinationColor: Color {
        if app.destinationHost.isEmpty { return Theme.dim }
        if app.destination == .atem && app.atem.full { return Theme.offline }
        return app.destinationConnected ? Theme.online : Theme.accent
    }

    // MARK: - Connection

    private var connectionSection: some View {
        StripSection(title: "Connection") {
            VStack(alignment: .leading, spacing: 8) {
                ChoicePicker(
                    options: [.init("bridge", "Mac as bridge · 2 adapters"), .init("mirror", "Switch port mirror")],
                    selection: rm.tap.rawValue, height: 24
                ) { rm.tap = RMSelection.Tap(rawValue: $0) ?? .bridge }
                Text(rm.tap == .bridge
                     ? "The RM-IP500 is plugged into this Mac, and the Mac passes its traffic on to the switch, reading along on the way."
                     : "A managed switch copies the RM-IP500's port to the port this Mac is on. Nothing else changes in the wiring.")
                    .font(.caption).foregroundStyle(Theme.label)
                    .fixedSize(horizontal: false, vertical: true)
                WiringDiagram(rm: rm)
                    .frame(height: 210)
                    .frame(maxWidth: .infinity)
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { showSteps.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: showSteps ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8, weight: .bold))
                        Text("How to connect").sonyLabel(10)
                    }
                    .foregroundStyle(Theme.label)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if showSteps { steps }
            }
        }
    }

    @ViewBuilder private var steps: some View {
        let lines: [String] = rm.tap == .bridge ? [
            "Plug two spare USB-Ethernet adapters into this Mac. The Mac's own network connection stays as it is.",
            "Cable the RM-IP500 to adapter A, and adapter B to the switch with the cameras.",
            "Choose both adapters below and press Create Bridge; macOS asks for your administrator password.",
            "Turn on Listen. The camera selected on the RM-IP500 shows at the top.",
        ] : [
            "On the switch, mirror the RM-IP500's port (in and out) to the port this Mac is on.",
            "Choose that Mac port below and turn on Listen.",
            "The camera selected on the RM-IP500 shows at the top.",
        ]
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(index + 1)").font(Theme.labelFont(10)).foregroundStyle(Theme.accent).frame(width: 12)
                    Text(line).font(.caption).foregroundStyle(Theme.value)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if rm.tap == .bridge {
                Label("While bridged, the RM-IP500 only reaches the cameras through this Mac: if the Mac sleeps, shuts down or the bridge is removed, the panel loses its cameras. The bridge is gone after a restart; create it again here.",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(Theme.accent)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
        }
    }

    // MARK: - Adapters, bridge, listen

    private var adaptersSection: some View {
        StripSection(title: rm.tap == .bridge ? "Adapters" : "Mirror port", trailing: AnyView(refreshButton)) {
            VStack(alignment: .leading, spacing: 6) {
                adapterRow(rm.tap == .bridge ? "RM-IP500 side" : "Receives mirror",
                           selection: Binding(get: { rm.panelSide }, set: { rm.panelSide = $0 }))
                if rm.tap == .bridge {
                    adapterRow("Switch side", selection: Binding(get: { rm.networkSide }, set: { rm.networkSide = $0 }))
                }
            }
        }
    }

    private var refreshButton: some View {
        Button { rm.refreshInterfaces() } label: {
            Image(systemName: "arrow.clockwise").foregroundStyle(Theme.label)
        }
        .buttonStyle(.plain)
        .help("Look for adapters again")
    }

    private func adapterRow(_ title: String, selection: Binding<String>) -> some View {
        let current = selection.wrappedValue
        let present = rm.interface(current)
        return HStack(spacing: 8) {
            Text(title).sonyLabel(9.5).frame(width: 118, alignment: .leading)
            Circle()
                .fill(present?.active == true ? Theme.online : Theme.dim)
                .frame(width: 7, height: 7)
                .help(present?.active == true ? "Cable connected" : "No link")
            ChoiceMenu(
                options: [.init("", "—")] + rm.interfaces.map { .init($0.device, $0.title) }
                    + (current.isEmpty || present != nil ? [] : [.init(current, "\(current) (not plugged in)")]),
                selection: current
            ) { selection.wrappedValue = $0 }
        }
    }

    private var bridgeSection: some View {
        StripSection(title: "Bridge") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Circle().fill(rm.bridgeActive ? Theme.online : Theme.dim).frame(width: 7, height: 7)
                    Text(rm.bridgeActive
                         ? "On: \(rm.bridgeMembers.joined(separator: " ↔ "))" + (rm.bridgeMatches ? "" : " — not the adapters chosen above")
                         : "Off")
                        .font(.caption).foregroundStyle(rm.bridgeActive ? Theme.value : Theme.label)
                    Spacer()
                    if rm.busy { ProgressView().controlSize(.small) }
                }
                HStack(spacing: 6) {
                    Tile(title: rm.bridgeActive ? "Re-create Bridge" : "Create Bridge",
                         enabled: !rm.busy && !rm.panelSide.isEmpty && !rm.networkSide.isEmpty && rm.panelSide != rm.networkSide,
                         primary: !rm.bridgeActive) { rm.createBridge() }
                    Tile(title: "Remove Bridge", enabled: !rm.busy && rm.bridgeActive) { rm.removeBridge() }
                }
                if rm.panelSide == rm.networkSide && !rm.panelSide.isEmpty {
                    Text("Choose two different adapters.").font(.caption).foregroundStyle(Theme.accent)
                }
            }
        }
    }

    private var listenSection: some View {
        StripSection(title: "Selection") {
            HStack(spacing: 8) {
                Tile(title: rm.enabled ? "Listening — Stop" : "Listen", enabled: !rm.captureInterface.isEmpty,
                     primary: !rm.enabled) { rm.setEnabled(!rm.enabled) }
                    .frame(width: 180)
                Spacer()
                if rm.listening {
                    Text(rm.lastPacket.map { "last packet \(age($0))" } ?? "no RM-IP500 traffic yet").sonyLabel(9)
                }
            }
        }
    }

    // MARK: - Destination

    private func connect(_ host: String) {
        switch app.destination {
        case .atem: app.setATEMHost(host)
        case .vmix: app.setVMixHost(host)
        case .ross: app.setRossHost(host)
        }
    }

    private var destinationSection: some View {
        StripSection(title: "Destination") {
            VStack(alignment: .leading, spacing: 6) {
                ChoicePicker(options: AppModel.Destination.allCases.map { .init($0.rawValue, $0.title) },
                             selection: app.destination.rawValue, height: 24) {
                    app.destination = AppModel.Destination(rawValue: $0) ?? .atem
                    hostField = app.destinationHost
                }
                if app.destination != .atem {
                    Text(app.destination == .vmix
                         ? "Beta: vMix's Web API (port 8088) puts the camera's input on Preview or on Output 2, 3 or 4. Not yet tested on a real vMix."
                         : "Beta: RossTalk (port 7788) puts the camera's input on an aux bus with XPT AUX:n:IN:m. The Carbonite doesn't report back, so input names and the current aux source can't be shown. Not yet tested on a real Carbonite.")
                        .font(.caption).foregroundStyle(Theme.accent)
                        .fixedSize(horizontal: false, vertical: true)
                }
                FieldRow(title: "Address") {
                    TextField("", text: $hostField, prompt: Text(addressPrompt).foregroundStyle(Theme.dim))
                        .valueField(width: 170)
                        .onSubmit { connect(hostField) }
                    Tile(title: app.destinationHost == hostField.trimmingCharacters(in: .whitespaces) && !app.destinationHost.isEmpty
                         ? "Reconnect" : "Connect", primary: app.destinationHost.isEmpty, height: 22) { connect(hostField) }
                        .frame(width: 100)
                    if !app.destinationHost.isEmpty {
                        Tile(title: "Disconnect", height: 22) { hostField = ""; connect("") }
                            .frame(width: 100)
                    }
                    Spacer(minLength: 0)
                }
                switch app.destination {
                case .atem:
                    FieldRow(title: "AUX output") {
                        ChoiceMenu(options: auxChoices.map { .init(String($0), auxLabel($0)) }, selection: String(app.aux)) {
                            if let aux = Int($0) { app.aux = aux }
                        }
                        .frame(width: 260)
                        Spacer(minLength: 0)
                    }
                case .vmix:
                    FieldRow(title: "vMix target") {
                        ChoicePicker(options: VMixClient.Target.allCases.map { .init($0.rawValue, $0.title) },
                                     selection: app.vmixTarget.rawValue) {
                            app.vmixTarget = VMixClient.Target(rawValue: $0) ?? .preview
                        }
                        .frame(width: 360)
                        Spacer(minLength: 0)
                    }
                case .ross:
                    FieldRow(title: "Aux bus") {
                        ChoiceMenu(options: (1...16).map { .init(String($0), "AUX \($0)") }, selection: String(app.rossAux)) {
                            if let aux = Int($0) { app.rossAux = aux }
                        }
                        .frame(width: 140)
                        Spacer(minLength: 0)
                    }
                }
                FieldRow(title: "Follow RM-IP500") {
                    OnOffPicker(isOn: app.follow) { app.follow = $0 }
                    Spacer(minLength: 0)
                }
                FieldRow(title: "Camera tally") {
                    OnOffPicker(isOn: app.tallyLamps) { app.tallyLamps = $0 }
                        .disabled(!app.tallySupported)
                        .opacity(app.tallySupported ? 1 : 0.5)
                    Spacer(minLength: 0)
                }
                Text(app.tallySupported
                     ? "Beta: lights each camera's own tally lamp over VISCA: red on program, green on preview, from its input in the table below. Set Tally Control to External in the camera's menu (FR7: Technical › Tally › Tally Control)."
                     : "The Carbonite doesn't report program and preview over RossTalk, so the camera tally lamps can't follow it.")
                    .font(.caption).foregroundStyle(app.tallyLamps && app.tallySupported ? Theme.accent : Theme.label)
                    .fixedSize(horizontal: false, vertical: true)
                if let error = destinationError {
                    Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Theme.offline)
                } else if let note = app.routeNote, app.follow {
                    Text(note).font(.caption).foregroundStyle(Theme.accent)
                } else if let last = app.lastRouted {
                    Text("Last routed: \(app.displayName(last.ip)) → \(app.inputLabel(last.input)), \(age(last.at))")
                        .font(.caption).foregroundStyle(Theme.label)
                }
                if app.destination == .ross, let reply = app.ross.lastReply {
                    Text("Carbonite said: \(reply)").font(.caption).foregroundStyle(Theme.label)
                }
            }
        }
    }

    private var addressPrompt: String {
        switch app.destination {
        case .atem: "IP address"
        case .vmix: "IP address (port 8088)"
        case .ross: "IP address (port 7788)"
        }
    }

    private var destinationError: String? {
        guard !app.destinationHost.isEmpty else { return nil }
        switch app.destination {
        case .atem: return nil
        case .vmix: return app.vmix.lastError
        case .ross: return app.ross.lastError
        }
    }

    /// The aux outputs the switcher reported, else 1…6; always the chosen one.
    private var auxChoices: [Int] {
        let reported = app.atem.auxSources.keys.map { $0 + 1 }
        let base = reported.isEmpty ? Array(1...6) : reported
        return Array(Set(base + [app.aux])).sorted()
    }

    private func auxLabel(_ aux: Int) -> String {
        guard let source = app.atem.auxSources[aux - 1] else { return "AUX \(aux)" }
        let name = app.atem.inputNames[source].map { " · \($0)" } ?? ""
        return "AUX \(aux)  (now \(source)\(name))"
    }

    // MARK: - Cameras

    private var camerasSection: some View {
        StripSection(title: "Cameras → inputs") {
            VStack(alignment: .leading, spacing: 4) {
                if app.mappings.isEmpty {
                    Text("Cameras the RM-IP500 talks to appear here by themselves once listening. You can also add one by IP address.")
                        .font(.caption).foregroundStyle(Theme.label)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack(spacing: 10) {
                        Color.clear.frame(width: 12, height: 1)
                        Text("Camera IP").sonyLabel(9).frame(width: 120, alignment: .leading)
                        Text("Name").sonyLabel(9).frame(width: 110, alignment: .leading)
                        Text("Input").sonyLabel(9).frame(width: 170, alignment: .leading)
                        Text("Tally").sonyLabel(9).frame(width: 34, alignment: .leading)
                        Text("Traffic").sonyLabel(9)
                    }
                }
                ForEach(app.mappings) { mapping in
                    cameraRow(mapping)
                }
                HStack(spacing: 8) {
                    TextField("", text: $newIP, prompt: Text("Camera IP address").foregroundStyle(Theme.dim))
                        .valueField(width: 170)
                        .onSubmit(addCamera)
                    Tile(title: "Add Camera", enabled: AppModel.isIPv4(newIP.trimmingCharacters(in: .whitespaces)),
                         height: 22, action: addCamera)
                        .frame(width: 120)
                    Spacer()
                }
                .padding(.top, 4)
                Text("The bar shows commands to each camera in the last 1.5 s; the busiest one is the selected camera. A new selection counts after \(String(format: "%.1f", AppModel.holdTime)) s.")
                    .font(.caption).foregroundStyle(Theme.label)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
        }
    }

    private func addCamera() {
        app.addMapping(ip: newIP)
        newIP = ""
    }

    private func cameraRow(_ mapping: AppModel.Mapping) -> some View {
        let selected = app.heldIP == mapping.ip
        let count = rm.traffic[mapping.ip]
        return HStack(spacing: 10) {
            Circle()
                .fill(selected ? Theme.selection : Color.clear)
                .overlay(Circle().strokeBorder(selected ? Color.clear : Theme.border))
                .frame(width: 12, height: 12)
                .help(selected ? "Selected on the RM-IP500" : "")
            Text(mapping.ip).font(Theme.valueFont(13))
                .foregroundStyle(selected ? Theme.selection : Theme.value)
                .frame(width: 120, alignment: .leading)
            TextField("", text: Binding(get: { mapping.name }, set: { app.setName($0, for: mapping.ip) }),
                      prompt: Text("Name").foregroundStyle(Theme.dim))
                .valueField(width: 110)
            ChoiceMenu(options: [.init("0", "Not routed")] + inputChoices(including: mapping.input).map { .init(String($0), app.inputLabel($0)) },
                       selection: String(mapping.input ?? 0)) { value in
                let input = Int(value) ?? 0
                app.setInput(input == 0 ? nil : input, for: mapping.ip)
            }
            .frame(width: 170)
            tallyLamp(app.tallyState(for: mapping.ip))
                .frame(width: 34, alignment: .leading)
            RoundedRectangle(cornerRadius: 1)
                .fill(selected ? Theme.selection : Theme.dim)
                .frame(width: CGFloat(min(count ?? 0, 30)) * 2, height: 6)
                .frame(width: 60, alignment: .leading)
                .opacity(count == nil ? 0 : 1)
            Spacer(minLength: 0)
            Button { app.removeMapping(ip: mapping.ip) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.label)
            }
            .buttonStyle(.plain)
            .help("Remove from the table")
        }
        .frame(minHeight: 26)
    }

    /// A tally lamp as drawn in the app: red program, green preview, dark otherwise.
    private func tallyLamp(_ state: ViscaTally.Lamp, size: CGFloat = 12) -> some View {
        let color: Color? = switch state {
        case .program: Theme.offline
        case .preview: Theme.online
        case .off: nil
        }
        return Circle()
            .fill(color ?? Theme.tile)
            .overlay(Circle().strokeBorder(color == nil ? Theme.border : Color.clear))
            .shadow(color: color ?? .clear, radius: 4)
            .frame(width: size, height: size)
            .help(state == .program ? "On program" : state == .preview ? "On preview" : "Not on program or preview")
    }

    /// The ATEM's external inputs when known, else 1…20.
    private func inputChoices(including current: Int?) -> [Int] {
        let known = app.inputNames.keys.sorted()
        let base = known.isEmpty ? Array(1...24) : known
        guard let current, !base.contains(current) else { return base }
        return (base + [current]).sorted()
    }

    private func age(_ date: Date) -> String {
        let seconds = Int(Date().timeIntervalSince(date))
        return seconds < 2 ? "just now" : seconds < 120 ? "\(seconds) s ago" : "\(seconds / 60) min ago"
    }
}
