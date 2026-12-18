import SwiftUI

/// Which camera sits on which button of an RM-IP controller, per group.
struct CameraTableView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(DeviceFinder.self) private var finder
    let panel: Device
    let cameras: [Device]

    @State private var table: CameraTableModel
    @State private var group = 1
    @State private var confirming = false
    @State private var applied = false

    init(panel: Device, cameras: [Device]) {
        self.panel = panel
        self.cameras = cameras
        _table = State(initialValue: CameraTableModel(panelIP: panel.replyFrom, panelMAC: panel.mac))
    }

    /// The panel as last found, so Update Mode turned on since opening counts.
    private var writable: Bool {
        finder.devices.first { $0.mac == panel.mac }?.writable ?? panel.writable
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StripSection(title: "Camera table — \(panel.name)", trailing: AnyView(
                HStack(spacing: 8) {
                    if table.busy { ProgressView().controlSize(.mini) }
                    Text("\(panel.ip) · \(panel.model)").sonyLabel(9)
                }
            )) {
                VStack(alignment: .leading, spacing: 8) {
                    if !writable {
                        UpdateModeBanner { finder.search() }
                    }
                    HStack(spacing: 8) {
                        Text("Group").sonyLabel(9.5)
                        ChoicePicker(options: (1...CameraTable.groups).map { g in
                            let count = table.assigned(inGroup: g)
                            return .init(String(g), count > 0 ? "\(g) (\(count))" : "\(g)")
                        }, selection: String(group), height: 22) { group = Int($0) ?? 1 }
                        .disabled(!table.loaded)
                    }
                    VStack(spacing: 4) {
                        ForEach(1...CameraTable.buttonsPerGroup, id: \.self) { button in
                            row(slot: CameraTable.slot(group: group, button: button))
                        }
                    }
                    .disabled(!table.loaded || table.busy)
                    if let error = table.error {
                        Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Theme.offline)
                    }
                }
            }
            HStack(spacing: 6) {
                Tile(title: "Refresh", enabled: !table.busy) { table.refresh() }.frame(width: 100)
                Tile(title: "Revert", enabled: table.hasEdits && !table.busy) { table.edits = [:] }.frame(width: 100)
                Spacer()
                Tile(title: "Close") { dismiss() }.frame(width: 100)
                    .keyboardShortcut(.cancelAction)
                Tile(title: "Upload…", enabled: writable && table.hasEdits && !table.busy, primary: true) { confirming = true }
                    .frame(width: 130)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
            .background(Theme.panel)
            .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
        }
        .frame(width: 600)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.background)
        .onAppear { table.refresh() }
        .confirmationDialog("Upload these button assignments to \(panel.name)?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Upload to controller") {
                Task { applied = await table.apply() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(table.summary.joined(separator: "\n"))
        }
        .alert("Camera table updated", isPresented: $applied) {
            Button("OK") {}
        } message: {
            Text("The controller accepted the changes; the table was read back.")
        }
    }

    /// One button: a menu of the cameras found on the network, plus whatever
    /// the controller has on it now if that camera wasn't found.
    private func row(slot number: Int) -> some View {
        let current = table.slot(number)
        let edited = table.edits[number] != nil
        let known = cameras.first { $0.mac.caseInsensitiveCompare(current.mac) == .orderedSame }
        let stale = !current.isEmpty && (known == nil || known?.ip != current.ip)
        var choices: [CameraSlot] = [.empty] + cameras.map { CameraSlot(mac: $0.mac, ip: $0.ip, name: $0.name) }
        if !current.isEmpty && !choices.contains(current) { choices.append(current) }
        func key(_ slot: CameraSlot) -> String { "\(slot.mac)|\(slot.ip)|\(slot.name)" }
        func label(_ slot: CameraSlot) -> String {
            if slot.isEmpty { return "—" }
            let asStored = known.map { CameraSlot(mac: $0.mac, ip: $0.ip, name: $0.name) } != slot && slot == current
            return "\(slot.name) (\(slot.ip))" + (asStored ? " — as stored" : "")
        }

        return HStack(spacing: 8) {
            Text("Button \(number - (group - 1) * CameraTable.buttonsPerGroup)").sonyLabel(9.5)
                .frame(width: 80, alignment: .leading)
            HStack(spacing: 4) {
                if edited { Image(systemName: "pencil").foregroundStyle(Theme.accent).help("Changed, not uploaded yet") }
                if stale {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.accent)
                        .help(known == nil ? "This camera wasn't found on the network."
                                           : "The controller has \(current.ip), but the camera is at \(known!.ip) now.")
                }
            }
            .frame(width: 34, alignment: .leading)
            ChoiceMenu(options: choices.map { .init(key($0), label($0)) }, selection: key(current)) { value in
                if let slot = choices.first(where: { key($0) == value }) { table.set(number, to: slot) }
            }
        }
    }
}
