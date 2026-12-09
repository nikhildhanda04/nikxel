import SwiftUI
import UIKit

/// The Nikxel window's palette (DashboardPage.swift): warm paper, near-black ink,
/// one blue accent. Light and dark both, like the desktop.
enum Theme {
    static let paper = dyn(0xf6f4ee, 0x151411)
    static let paper2 = dyn(0xefebe1, 0x1d1b17)
    static let card = dyn(0xfdfcf8, 0x211f1a)
    static let cloud = dyn(0xdcd6c6, 0x2b2822)
    static let ink = dyn(0x0a0a0a, 0xf2efe7)
    static let ink2 = dyn(0x45423b, 0xcdc8bb)
    static let muted = dyn(0x73706a, 0x9b968a)
    static let faint = dyn(0xa3a097, 0x6b675e)
    static let line = dyn(0xe3e0d6, 0x2d2a24)
    static let line2 = dyn(0xd3cdbd, 0x3c3830)
    static let accent = Color.accentColor
    static let red = dyn(0xc2410c, 0xf97352)
    static let green = dyn(0x3f7d3a, 0x86c27c)

    static func font(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        let name = weight == .bold || weight == .semibold || weight == .heavy ? "DMSans-Bold" : "DMSans-Medium"
        return UIFont(name: name, size: size) != nil
            ? .custom(name, size: size, relativeTo: size >= 24 ? .title : size >= 17 ? .body : .subheadline)
            : .system(size: size, weight: weight)
    }

    private static func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                  blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }
}

/// A rounded card on paper, hairline border: the desktop's `.card`.
struct CardStyle: ViewModifier {
    var padding: CGFloat = 16
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.line))
    }
}

extension View {
    func card(padding: CGFloat = 16) -> some View { modifier(CardStyle(padding: padding)) }
}

/// Small uppercase-free section label, like the desktop's muted headings.
struct SectionLabel: View {
    var text: String
    var body: some View {
        Text(text)
            .font(Theme.font(13, .semibold))
            .foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
