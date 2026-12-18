import AppKit
import SwiftUI

/// Find RM-IP500 controllers and cameras, and change their network settings.
struct SetupView: View {
    @Environment(DeviceFinder.self) private var app
    @State private var selection: Device.ID?

    private var selected: Device? { app.devices.first { $0.id == selection } }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 290)
            Rectangle().fill(Theme.border).frame(width: 1)
            Group {
                if let device = selected {
                    DeviceEditor(device: device).id(device.id)
                } else {
                    VStack(spacing: 6) {
                        Text("Select a controller or camera").sonyLabel(11)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background)
        }
        .alert("Search failed", isPresented: Binding(get: { app.error != nil }, set: { if !$0 { app.error = nil } })) {
            Button("OK") {}
        } message: {
            Text(app.error ?? "")
        }
        .task {
            // For some seconds after launch macOS drops incoming packets while
            // it checks the Local Network permission; keep trying while empty.
            app.search()
            for delay in [3, 4, 5, 8] {
                try? await Task.sleep(for: .seconds(delay))
                guard app.devices.isEmpty else { break }
                app.search()
            }
        }
    }

    // MARK: - Device list

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Tile(title: app.searching ? "Searching…" : "Search", enabled: !app.searching, primary: true, height: 24) {
                    app.search()
                }
                .keyboardShortcut("r")
                .help("Find controllers and cameras on this Mac's networks (⌘R)")
                Tile(title: "Export CSV", enabled: !app.devices.isEmpty, height: 24) { exportCSV() }
            }
            .padding(9)

            if app.controllers.contains(where: { !$0.writable }) {
                UpdateModeBanner(compact: true) { app.search() }
                    .padding(.horizontal, 9)
                    .padding(.bottom, 9)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if app.devices.isEmpty {
                        emptyState
                    } else {
                        listSection("Controllers", app.controllers)
                        listSection("Cameras", app.cameras)
                    }
                }
            }
            if let last = app.lastSearch {
                Text("Last search \(last.formatted(date: .omitted, time: .standard))")
                    .sonyLabel(8.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(9)
            }
        }
        .background(Theme.panel)
    }

    private func listSection(_ title: String, _ devices: [Device]) -> some View {
        StripSection(title: "\(title) · \(devices.count)") {
            VStack(spacing: 2) {
                if devices.isEmpty {
                    Text("None found").sonyLabel(9).frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(devices) { device in
                    DeviceRow(device: device, selected: device.id == selection)
                        .onTapGesture { selection = device.id }
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            if app.searching {
                ProgressView().controlSize(.small)
                Text("Searching…").sonyLabel(10)
            } else {
                Image(systemName: "network.slash").font(.title2).foregroundStyle(Theme.dim)
                Text("No devices found").sonyLabel(11).foregroundStyle(Theme.value)
                Text("Connect this Mac to the same network segment as the RM-IP500 and cameras, then search again.")
                    .font(.caption)
                    .foregroundStyle(Theme.label)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity)
    }

    private func exportCSV() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "RM-IP devices.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? app.csv().write(to: url, atomically: true, encoding: .utf8)
    }
}

/// Settings can only be uploaded while the controller is in Update Mode.
struct UpdateModeBanner: View {
    var compact = false
    var checkAgain: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "lock.fill").font(.system(size: 10, weight: .bold))
                Text("RM-IP500 not in Update Mode").font(Theme.labelFont(11)).textCase(.uppercase).tracking(0.6)
            }
            .foregroundStyle(.black)
            Text(compact
                 ? "To upload, set the panel to Update Mode: Maintenance › Update Mode › On. Then search again."
                 : "To upload network settings or the camera table, set the panel to Update Mode first: on the RM-IP500, open Maintenance › Update Mode and turn it on. Then press Check Again. The panel leaves Update Mode after each network change.")
                .font(.caption)
                .foregroundStyle(.black.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
            if let checkAgain {
                Button(action: checkAgain) {
                    Text("Check Again").font(Theme.labelFont(10)).textCase(.uppercase).tracking(0.5)
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 8).frame(height: 20)
                        .background(Color.black, in: RoundedRectangle(cornerRadius: 3))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 3))
    }
}

struct DeviceRow: View {
    let device: Device
    var selected = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: device.isController ? "slider.horizontal.below.rectangle" : "video")
                .frame(width: 18)
                .foregroundStyle(selected ? Color.black : Theme.label)
            VStack(alignment: .leading, spacing: 1) {
                Text(device.name.isEmpty ? device.model : device.name)
                    .font(Theme.valueFont(14))
                    .foregroundStyle(selected ? Color.black : Theme.value)
                Text("\(device.ip) · \(device.model)")
                    .font(Theme.labelFont(9.5))
                    .foregroundStyle(selected ? Color.black.opacity(0.7) : Theme.label)
            }
            Spacer()
            if device.isController {
                Text(device.writable ? "UPDATE" : "LOCKED")
                    .font(Theme.labelFont(8.5)).tracking(0.5)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .foregroundStyle(device.writable ? Color.black : Theme.accent)
                    .background(device.writable ? Theme.online : Color.clear, in: RoundedRectangle(cornerRadius: 2))
                    .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(device.writable ? Color.clear : Theme.accent))
                    .help(device.writable ? "Update Mode on: accepts settings" : "Update Mode off: settings can't be uploaded")
            } else if device.writable {
                Circle().fill(Theme.online).frame(width: 7, height: 7).help("Accepts settings")
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(selected ? Theme.accent : Theme.tile, in: RoundedRectangle(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(selected ? Color.clear : Theme.border))
        .contentShape(Rectangle())
    }
}

/// Network settings of one device, with a confirmation before anything is sent.
struct DeviceEditor: View {
    @Environment(DeviceFinder.self) private var app
    let device: Device

    @State private var change: NetworkChange
    @State private var confirming = false
    @State private var sending = false
    @State private var outcome: DeviceFinder.ApplyResult?
    @State private var showingTable = false

    init(device: Device) {
        self.device = device
        _change = State(initialValue: NetworkChange(device))
    }

    private var edited: Bool { change != NetworkChange(device) }
    private var title: String { device.name.isEmpty ? device.model : device.name }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                StripSection(title: title) {
                    VStack(alignment: .leading, spacing: 4) {
                        info("Model", device.model)
                        info("MAC address", device.mac)
                        info("Software", device.softVersion.isEmpty ? "—" : device.softVersion)
                        FieldRow(title: device.isController ? "Update mode" : "Accepts settings") {
                            Text(device.writable ? (device.isController ? "ON" : "YES") : (device.isController ? "OFF" : "NO"))
                                .font(Theme.valueFont(13))
                                .foregroundStyle(device.writable ? Theme.online : Theme.accent)
                        }
                    }
                }

                if !device.writable {
                    Group {
                        if device.isController {
                            UpdateModeBanner { app.search() }
                        } else {
                            Label("This camera doesn't accept network settings right now. Check its network setting switch or menu, then search again.",
                                  systemImage: "lock")
                                .font(.caption).foregroundStyle(Theme.accent)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(9)
                    .background(Theme.panel)
                }

                StripSection(title: "Network") {
                    VStack(alignment: .leading, spacing: 6) {
                        field("Name", $change.name)
                        field("IP address", $change.ip)
                        field("Subnet mask", $change.mask)
                        field("Gateway", $change.gateway)

                        let problems = change.problems
                        if edited && !problems.isEmpty {
                            ForEach(problems, id: \.self) {
                                Label($0, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Theme.offline)
                            }
                        }
                        HStack(spacing: 6) {
                            Tile(title: "Revert", enabled: edited && !sending) { change = NetworkChange(device) }
                                .frame(width: 110)
                            Spacer()
                            if sending { ProgressView().controlSize(.small) }
                            Tile(title: "Upload…", enabled: device.writable && edited && problems.isEmpty && !sending,
                                 primary: true) { confirming = true }
                                .frame(width: 140)
                                .keyboardShortcut(.defaultAction)
                        }
                        .padding(.top, 4)
                    }
                    .disabled(sending)
                }

                if device.isController {
                    StripSection(title: "Buttons") {
                        HStack {
                            Text("Which camera is on which button").font(.caption).foregroundStyle(Theme.value)
                            Spacer()
                            Tile(title: "Camera Table…") { showingTable = true }
                                .frame(width: 160)
                        }
                    }
                }

                StripSection(title: "Everything the device reported") {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(device.fields, id: \.self) { field in
                            info(field.key, field.value)
                        }
                    }
                }
            }
        }
        .background(Theme.background)
        .sheet(isPresented: $showingTable) {
            CameraTableView(panel: device, cameras: app.cameras)
                .environment(app)
        }
        .confirmationDialog("Upload these settings to \(title)?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Upload to device") { send() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(summary + "\n\nThe device may restart. If the new IP address is on another subnet, this Mac can lose contact with it.")
        }
        .alert(outcomeTitle, isPresented: Binding(get: { outcome != nil }, set: { if !$0 { outcome = nil } })) {
            Button("OK") {}
        } message: {
            Text(outcomeMessage)
        }
    }

    private func info(_ title: String, _ value: String) -> some View {
        FieldRow(title: title) {
            Text(value).font(Theme.valueFont(13)).foregroundStyle(Theme.value).textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private func field(_ title: String, _ text: Binding<String>) -> some View {
        FieldRow(title: title) {
            TextField("", text: text).valueField(width: 220)
                .disabled(!device.writable)
                .opacity(device.writable ? 1 : 0.5)
            Spacer(minLength: 0)
        }
    }

    private var summary: String {
        let before = NetworkChange(device)
        return [("Name", before.name, change.name), ("IP address", before.ip, change.ip),
                ("Subnet mask", before.mask, change.mask), ("Gateway", before.gateway, change.gateway)]
            .filter { $0.1 != $0.2 }
            .map { "\($0.0): \($0.1) → \($0.2)" }
            .joined(separator: "\n")
    }

    private func send() {
        sending = true
        Task {
            outcome = await app.apply(change, to: device)
            sending = false
        }
    }

    private var outcomeTitle: String {
        switch outcome {
        case .accepted: return "Settings accepted"
        case .refused: return "Device refused the settings"
        case .noAnswer: return "No answer"
        case nil: return ""
        }
    }

    private var outcomeMessage: String {
        switch outcome {
        case .accepted:
            // Seen on a real RM-IP500 (v2.10): it leaves Update Mode after every
            // accepted change and refuses the next one until it's turned on again.
            return device.isController
                ? "The list refreshes in a few seconds. The RM-IP500 leaves Update Mode after each change: turn it on again on the panel (Maintenance › Update Mode) before the next upload."
                : "The list refreshes in a few seconds."
        case .refused(let detail):
            let base = detail.isEmpty ? "The device answered NAK." : "The device answered NAK (\(detail))."
            return device.isController ? base + " Is the RM-IP500 still in Update Mode? (Maintenance › Update Mode)" : base
        case .noAnswer: return "The device didn't confirm within 3 seconds. Search again to see whether the change took effect."
        case nil: return ""
        }
    }
}
