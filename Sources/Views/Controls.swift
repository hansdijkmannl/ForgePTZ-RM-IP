import SwiftUI

/// One choice of a picker or menu: the stored value and what is shown.
struct Option: Hashable {
    let value: String
    let label: String
    init(_ value: String, _ label: String) { self.value = value; self.label = label }
}

/// Row of option cells; the selected one gets the amber cursor, like a Sony menu.
struct ChoicePicker: View {
    @Environment(\.isEnabled) private var isEnabled
    let options: [Option]
    let selection: String?
    var height: CGFloat = 20
    let onChange: (String) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let selected = option.value == selection
                Button { onChange(option.value) } label: {
                    Text(option.label)
                        .font(Theme.labelFont(10.5))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: height)
                        .foregroundStyle(selected ? Color.black : (isEnabled ? Theme.value : Theme.dim))
                        .background(selected ? (isEnabled ? Theme.accent : Theme.dim) : Theme.tile,
                                    in: RoundedRectangle(cornerRadius: 3))
                        .overlay(RoundedRectangle(cornerRadius: 3)
                            .strokeBorder(selected ? Color.clear : Theme.border))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Dropdown styled as a Sony value cell.
struct ChoiceMenu: View {
    @Environment(\.isEnabled) private var isEnabled
    let options: [Option]
    let selection: String?
    let onChange: (String) -> Void

    var body: some View {
        Menu {
            ForEach(options, id: \.self) { option in
                Button(option.label) { onChange(option.value) }
            }
        } label: {
            HStack {
                Text(options.first { $0.value == selection }?.label ?? selection ?? "—")
                    .font(Theme.valueFont(13))
                    .foregroundStyle(isEnabled ? Theme.value : Theme.dim)
                    .lineLimit(1)
                Spacer()
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.label)
            }
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(Theme.tile, in: RoundedRectangle(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.border))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
    }
}

/// A button drawn as a tile; `primary` fills it with the amber accent.
struct Tile: View {
    let title: String
    var enabled = true
    var primary = false
    var height: CGFloat = 26
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.labelFont(11))
                .textCase(.uppercase)
                .tracking(0.5)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: height)
                .foregroundStyle(!enabled ? Theme.dim : primary ? Color.black : Theme.value)
                .background(primary && enabled ? Theme.accent : Theme.tile, in: RoundedRectangle(cornerRadius: 3))
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(primary && enabled ? Color.clear : Theme.border))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

/// On/off as a pair of cells, like the Sony menus.
struct OnOffPicker: View {
    let isOn: Bool
    var onTitle = "ON"
    var offTitle = "OFF"
    let onChange: (Bool) -> Void

    var body: some View {
        ChoicePicker(options: [.init("off", offTitle), .init("on", onTitle)], selection: isOn ? "on" : "off") {
            onChange($0 == "on")
        }
        .frame(width: 140)
    }
}

/// A status lamp with a caps label.
struct StatusLamp: View {
    let title: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title).sonyLabel(9.5).foregroundStyle(Theme.value)
        }
        .padding(.horizontal, 8)
        .frame(height: 20)
        .background(Theme.tile, in: RoundedRectangle(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.border))
    }
}

/// Label column + value, the row shape used in every section.
struct FieldRow<Content: View>: View {
    let title: String
    var width: CGFloat = 130
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 8) {
            Text(title).sonyLabel(9.5).frame(width: width, alignment: .leading)
            content
        }
        .frame(minHeight: 24)
    }
}

struct StripSection<Content: View>: View {
    let title: String
    var trailing: AnyView? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Title bar: a lighter band with bright text, so sections stand apart.
            HStack {
                Text(title)
                    .font(Theme.labelFont(10.5))
                    .foregroundStyle(Theme.sectionTitle)
                    .textCase(.uppercase)
                    .tracking(0.8)
                Spacer()
                trailing
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Theme.sectionBar)
            .overlay(alignment: .leading) { Rectangle().fill(Theme.accent).frame(width: 2) }
            content
                .padding(.horizontal, 9)
                .padding(.top, 7)
                .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.panel)
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}

/// "PGM" in red or "PVW" in green, for a camera on program or preview.
struct TallyTag: View {
    let state: ViscaTally.Lamp

    var body: some View {
        if state != .off {
            Text(state == .program ? "PGM" : "PVW")
                .font(Theme.labelFont(11)).tracking(0.8)
                .foregroundStyle(state == .program ? Color.white : Color.black)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(state == .program ? Theme.offline : Theme.online, in: RoundedRectangle(cornerRadius: 3))
                .help(state == .program ? "On program" : "On preview")
        }
    }
}
