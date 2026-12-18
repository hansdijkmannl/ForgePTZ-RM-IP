import SwiftUI

/// The ForgePTZ look, borrowed from the Sony Venice / FX status and menu
/// screens: black background, small grey caps labels, large white values, thin
/// tile borders and an amber selection cursor.
enum Theme {
    static let background = Color.black
    static let panel = Color(white: 0.07)
    static let tile = Color(white: 0.11)
    static let border = Color(white: 0.22)
    static let label = Color(white: 0.55)
    static let value = Color.white
    static let dim = Color(white: 0.35)
    static let accent = Color(red: 0.98, green: 0.66, blue: 0.13)   // amber cursor
    /// Section title bars: a band a step lighter than the panel, with bright text.
    static let sectionBar = Color(white: 0.16)
    static let sectionTitle = Color(white: 0.92)
    static let online = Color(red: 0.30, green: 0.85, blue: 0.40)
    static let offline = Color(red: 0.90, green: 0.22, blue: 0.20)
    /// The camera selected on the RM-IP500.
    static let selection = Color(red: 0.35, green: 0.70, blue: 1.0)

    static func labelFont(_ size: CGFloat = 9.5) -> Font {
        .system(size: size, weight: .semibold).width(.condensed)
    }

    static func valueFont(_ size: CGFloat) -> Font {
        .system(size: size, weight: .medium).width(.condensed).monospacedDigit()
    }
}

extension View {
    func sonyLabel(_ size: CGFloat = 9.5) -> some View {
        font(Theme.labelFont(size)).foregroundStyle(Theme.label).textCase(.uppercase).tracking(0.6)
    }

    /// A text field drawn as a value cell.
    func valueField(width: CGFloat? = nil) -> some View {
        textFieldStyle(.plain)
            .font(Theme.valueFont(13))
            .foregroundStyle(Theme.value)
            .padding(.horizontal, 7)
            .frame(width: width, height: 22)
            .background(Theme.tile, in: RoundedRectangle(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.border))
    }
}
