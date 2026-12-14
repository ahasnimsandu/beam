import Foundation

enum Fmt {
    static func bytes(_ n: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useMB, .useKB, .useGB]
        return f.string(fromByteCount: n)
    }
}

import AppKit

enum BeamTheme {
    static let bgTop = NSColor(hex: 0xF7F3EB)
    static let bgBottom = NSColor(hex: 0xEBE3D3)
    static let card = NSColor(hex: 0xFFFDF8)
    static let ink = NSColor(hex: 0x1F1C19)
    static let inkSoft = NSColor(hex: 0x6F665A)
    static let inkFaint = NSColor(hex: 0x9C9487)
    static let line = NSColor(hex: 0xE4DAC9)
    static let accent = NSColor(hex: 0xBF5A37)
    static let accentDark = NSColor(hex: 0xA84A2A)
    static let accentSoft = NSColor(hex: 0xF4E4D9)
    static let good = NSColor(hex: 0x4F7A46)
    static let warn = NSColor(hex: 0xA8752B)
    static let field = NSColor(hex: 0xF7F2E9)

    static func serif(_ size: CGFloat, _ weight: NSFont.Weight = .semibold) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        if let desc = base.fontDescriptor.withDesign(.serif), let font = NSFont(descriptor: desc, size: size) { return font }
        return base
    }
    static func mono(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: weight)
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}