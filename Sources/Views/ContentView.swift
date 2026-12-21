import SwiftUI

/// Two pages: Setup (find and configure RM-IP500 controllers and cameras),
/// and Bridge (the panel's selection routes an ATEM AUX).
struct ContentView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("tab") private var tab = "setup"

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                HStack(spacing: 6) {
                    Text("FORGEPTZ").font(Theme.labelFont(13)).tracking(1.2).foregroundStyle(Theme.accent)
                    Text("RM-IP").font(Theme.labelFont(13)).tracking(1.2).foregroundStyle(Theme.value)
                }
                ChoicePicker(options: [.init("setup", "Setup"), .init("bridge", "Bridge")], selection: tab, height: 24) {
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
                        TallyTag(state: app.tallyState(for: ip))
                    }
                }
                SupportButton()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Theme.panel)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }

            Group {
                if tab == "bridge" {
                    BridgeView()
                } else {
                    SetupView().environment(app.finder)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.background)
        .frame(minWidth: 780, minHeight: 640)
    }
}
