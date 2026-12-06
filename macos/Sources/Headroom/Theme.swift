import AppKit
import HeadroomCore
import SwiftUI

extension Color {
    /// A colour that switches between light and dark appearance.
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }

    init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

enum Theme {
    static let other = Color.adaptive(0xC3C8CF, 0x4B5059)      // graphite: everything Headroom does not clean
    static let track = Color.adaptive(0xECEEF1, 0x2A2D33)      // free space
    static let warning = Color.adaptive(0xB86E00, 0xE9A23B)
    static let critical = Color.adaptive(0xC23B32, 0xF0675C)
    static let success = Color.adaptive(0x2E7D5B, 0x5BC394)
    static let rowHover = Color.primary.opacity(0.055)

    /// Strata colours: earthy, distinct in both appearances, never pure hues.
    static func color(for id: CategoryID) -> Color {
        switch id {
        case .goTemp: .adaptive(0x8C4F7A, 0xC48AB3)            // plum
        case .nextBuild: .adaptive(0x2F8A7F, 0x5BBFB1)         // sea glass
        case .goCache: .adaptive(0x6A5FA8, 0x9C92D6)           // violet
        case .goModules: .adaptive(0x4D7FB0, 0x7FB0DE)         // lake
        case .packageCaches: .adaptive(0x55709A, 0x86A0C8)     // slate
        case .xcodeDerivedData: .adaptive(0x3F8FB8, 0x6CC0E6)  // glacier
        case .tempFiles: .adaptive(0x3E7A57, 0x6FB58A)         // pine
        case .nodeModules: .adaptive(0xB7821F, 0xE0AE4F)       // ochre
        case .pythonEnvs: .adaptive(0x3A5BA0, 0x7E9BE0)        // cobalt
        case .appCaches: .adaptive(0xB3563A, 0xE48A6C)         // rust
        case .toolCaches: .adaptive(0x7C8A3A, 0xB2C26A)        // moss
        case .xcodeArchives: .adaptive(0x8A6A4E, 0xC2A07F)     // sandstone
        case .largeDownloads: .adaptive(0xA34E6E, 0xDB86A5)    // rose quartz
        case .watchedFolders: .adaptive(0x80713A, 0xBDAA6A)    // bronze
        }
    }

    static func color(for level: SpaceLevel) -> Color {
        switch level {
        case .healthy: .primary
        case .low: warning
        case .critical: critical
        }
    }

    /// The hero panel: deep water when healthy, dusk when low, oxblood when almost full.
    static func heroGradient(for level: SpaceLevel) -> LinearGradient {
        let (top, bottom): (UInt32, UInt32) = switch level {
        case .healthy: (0x184A55, 0x0E2C33)
        case .low: (0x6A4512, 0x3E2809)
        case .critical: (0x6E2019, 0x3F100C)
        }
        return LinearGradient(colors: [Color(hex: top), Color(hex: bottom)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static func heroAccent(for level: SpaceLevel) -> Color {
        switch level {
        case .healthy: Color(hex: 0x8FE3D2)
        case .low: Color(hex: 0xF5C46B)
        case .critical: Color(hex: 0xFF9A8C)
        }
    }
}

enum Format {
    static func bytes(_ value: Int64) -> String {
        guard value > 0 else { return "0 B" }
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = value >= 1_000_000_000 ? [.useGB] : [.useMB, .useKB]
        return f.string(fromByteCount: value)
    }

    /// Whole units for tight spaces: "111 GB", "766 MB".
    static func short(_ value: Int64) -> String {
        if value >= 1_000_000_000 { return "\(Int((Double(value) / 1e9).rounded())) GB" }
        if value >= 1_000_000 { return "\(Int((Double(value) / 1e6).rounded())) MB" }
        return bytes(value)
    }

    /// Compact form for the menu bar, e.g. "71 GB".
    static func menuBar(_ value: Int64) -> String {
        "\(Int((Double(value) / 1_000_000_000).rounded())) GB"
    }

    static func relative(_ date: Date, now: Date = Date()) -> String {
        if now.timeIntervalSince(date) < 60 { return "just now" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f.localizedString(for: date, relativeTo: now)
    }

    /// Short age for dense lists: "3d", "5w", "2y".
    static func age(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "–" }
        let days = Int(now.timeIntervalSince(date) / 86_400)
        switch days {
        case ..<1: return "today"
        case ..<14: return "\(days)d ago"
        case ..<60: return "\(days / 7)w ago"
        case ..<730: return "\(days / 30)mo ago"
        default: return "\(days / 365)y ago"
        }
    }

    static func abbreviate(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }

    static func count(_ n: Int, _ singular: String, _ plural: String? = nil) -> String {
        "\(n) \(n == 1 ? singular : (plural ?? singular + "s"))"
    }
}
