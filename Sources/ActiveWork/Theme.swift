import SwiftUI

/// The board's calm palette: muted cream ground, dusty sage cards, walnut accents.
enum Theme {
    /// The text size, as a factor. View ▸ Bigger Text (⌘+) and Smaller Text (⌘−) change it. Default 1.25.
    static let scaleKey = "textScale"
    static var scale: CGFloat {
        let v = UserDefaults.standard.double(forKey: scaleKey)
        return v > 0 ? CGFloat(v) : 1.25
    }
    /// A font size from the design, scaled to the user's text size.
    static func s(_ size: CGFloat) -> CGFloat { (size * scale).rounded() }
    /// The base text size. The rendered proposals use about this size.
    static var bodySize: CGFloat { s(12) }
    static var callout: Font { .system(size: Theme.s(12)) }
    static var caption: Font { .system(size: Theme.s(10.5)) }

    static let bg = Color(hex: 0xE4DDCF)
    static let surface = Color(hex: 0xD3DAC4)
    static let sunk = Color(hex: 0xC7CFB6)
    static let ink = Color(hex: 0x332B23)
    static let muted = Color(hex: 0x6B6253)
    static let line = Color(hex: 0xC2C9B0)
    static let accent = Color(hex: 0x7A5A40)
    static let sand = Color(hex: 0xB49A74)
    static let ok = Color(hex: 0x4D6740)
    static let warn = Color(hex: 0x9E7238)
    static let bad = Color(hex: 0x9C5546)
    static let info = Color(hex: 0x5F6D6E)

    static func lane(_ key: String?) -> Color {
        switch key {
        case "active": return accent
        case "blocked": return bad
        case "waiting": return sand
        case "watching": return info
        default: return muted
        }
    }

    static func status(_ s: String?) -> Color {
        switch (s ?? "").lowercased() {
        case "in progress", "taken": return info
        case "in review": return accent
        case "blocked", "parked": return bad
        case "code complete", "done/live", "ready", "done": return ok
        case "draft": return warn
        default: return muted
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

struct Card<Content: View>: View {
    var stripe: Color? = nil
    var quiet = false
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 0) {
            if let stripe { Rectangle().fill(stripe).frame(width: 4) }
            VStack(alignment: .leading, spacing: 6) { content }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(quiet ? Color.clear : Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line, lineWidth: 1))
        .shadow(color: .black.opacity(quiet ? 0 : 0.05), radius: 6, y: 2)
    }
}

struct Pill: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text)
            .font(.system(size: Theme.s(11), weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 9).padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
            .lineLimit(1)
            .fixedSize()
    }
}

struct PrimaryButton: ButtonStyle {
    var color: Color = Theme.accent
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: Theme.s(12), weight: .semibold))
            .foregroundStyle(Theme.bg)
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(color.opacity(configuration.isPressed ? 0.8 : 1), in: Capsule())
    }
}

struct QuietButton: ButtonStyle {
    var color: Color = Theme.accent
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: Theme.s(12), weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .overlay(Capsule().stroke(color.opacity(0.7), lineWidth: 1))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
