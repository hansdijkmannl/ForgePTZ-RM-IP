import SwiftUI

/// Two pages: Bridge (the panel's selection routes an ATEM AUX) and Setup
/// (find and configure RM-IP500 controllers and cameras).
struct ContentView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("tab") private var tab = "bridge"

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                HStack(spacing: 6) {
                    Text("FORGEPTZ").font(Theme.labelFont(13)).tracking(1.2).foregroundStyle(Theme.accent)
                    Text("RM-IP").font(Theme.labelFont(13)).tracking(1.2).foregroundStyle(Theme.value)
                }
                ChoicePicker(options: [.init("bridge", "Bridge"), .init("setup", "Setup")], selection: tab, height: 24) {
                    tab = $0
                }
                .frame(width: 220)
                Spacer()
                if app.rm.listening, let ip = app.heldIP {
                    HStack(spacing: 6) {
                        Text("RM").font(Theme.labelFont(9)).foregroundStyle(.black)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(Theme.selection, in: RoundedRectangle(cornerRadius: 2))
                        Text(app.displayName(ip)).font(Theme.valueFont(13)).foregroundStyle(Theme.value)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Theme.panel)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }

            Group {
                if tab == "setup" {
                    SetupView().environment(app.finder)
                } else {
                    BridgeView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.background)
        .frame(minWidth: 780, minHeight: 640)
    }
}
