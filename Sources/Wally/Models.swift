import Foundation
import CoreGraphics

enum FitMode: String, Codable, CaseIterable, Identifiable {
    case auto, fill, extend
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Auto"
        case .fill: return "Fill"
        case .extend: return "Extend"
        }
    }
}

struct FitSetting: Codable, Equatable {
    var mode: FitMode = .auto
    var focalX: Double = 0.5
    var focalY: Double = 0.5
}

/// A fit after "auto" has been resolved for a particular canvas.
enum ResolvedFit {
    case fill(CGPoint)
    case extend
}

struct Wallpaper: Codable, Identifiable, Equatable {
    var id: UUID
    var file: String
    var name: String
    var fit: FitSetting = FitSetting()
    var displayFits: [String: FitSetting] = [:]
    /// Remembered "Show menu bar background" choice for this wallpaper (nil = leave as is).
    var menuBarBackground: Bool? = nil
    /// Remembered Liquid Glass level (0 clear … 1 frosted) for this wallpaper (nil = leave as is).
    var dockGlass: Double? = nil
}

extension Wallpaper {
    /// Human-friendly name: "Soft-Blue-Peach-4K" → "Soft Blue Peach".
    var displayName: String {
        var words = name.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .split(separator: " ").map(String.init)
        let noise = try! NSRegularExpression(pattern: "^(\\d{1,2}k|\\d{3,4}p|\\d{3,5}x\\d{3,5}|uhd|hd|fhd|qhd|wallpaper|@\\dx)$",
                                             options: .caseInsensitive)
        while let last = words.last, words.count > 1,
              noise.firstMatch(in: last, range: NSRange(last.startIndex..., in: last)) != nil {
            words.removeLast()
        }
        let joined = words.joined(separator: " ")
        return joined.isEmpty ? name : joined
    }
}

enum DisplayMode: String, Codable, CaseIterable, Identifiable {
    case same, each, span
    var id: String { rawValue }
    var label: String {
        switch self {
        case .same: return "Same"
        case .each: return "Each"
        case .span: return "Span"
        }
    }
    var help: String {
        switch self {
        case .same: return "The same picture on every display"
        case .each: return "A different picture on each display"
        case .span: return "One picture spread across all displays"
        }
    }
}

enum ThumbSize: String, Codable, CaseIterable, Identifiable {
    case small, medium, large
    var id: String { rawValue }
    var columns: Int {
        switch self {
        case .small: return 3
        case .medium: return 2
        case .large: return 1
        }
    }
    var symbol: String {
        switch self {
        case .small: return "square.grid.3x3"
        case .medium: return "square.grid.2x2"
        case .large: return "rectangle.grid.1x2"
        }
    }
}

struct SlideshowConfig: Codable, Equatable {
    var enabled: Bool = false
    var interval: Double = 3600
    var shuffle: Bool = false
    var nextDate: Date? = nil
}

struct HotKey: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32   // Carbon modifier flags
    var display: String
}

enum HotKeyAction: String, Codable, CaseIterable, Identifiable {
    case next, previous, random
    var id: String { rawValue }
    var label: String {
        switch self {
        case .next: return "Next wallpaper"
        case .previous: return "Previous wallpaper"
        case .random: return "Random wallpaper"
        }
    }
}

enum Direction { case next, previous, random }

struct AppState: Codable {
    var wallpapers: [Wallpaper] = []
    var displayMode: DisplayMode = .same
    var targetDisplay: String? = nil
    var assignments: [String: UUID] = [:]
    var slideshows: [String: SlideshowConfig] = [:]
    var thumbSize: ThumbSize = .medium
    var defaultFit: FitMode = .auto
    var hotkeys: [String: HotKey] = AppState.defaultHotkeys
    /// Wallpapers to use in Light and Dark mode, switched automatically when macOS changes appearance.
    var appearance = AppearanceSwitch()

    // ⌃⌥⌘ + arrows / R
    static let defaultHotkeys: [String: HotKey] = [
        HotKeyAction.next.rawValue: HotKey(keyCode: 124, modifiers: 256 | 2048 | 4096, display: "⌃⌥⌘→"),
        HotKeyAction.previous.rawValue: HotKey(keyCode: 123, modifiers: 256 | 2048 | 4096, display: "⌃⌥⌘←"),
        HotKeyAction.random.rawValue: HotKey(keyCode: 15, modifiers: 256 | 2048 | 4096, display: "⌃⌥⌘R"),
    ]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        wallpapers = try c.decodeIfPresent([Wallpaper].self, forKey: .wallpapers) ?? []
        displayMode = try c.decodeIfPresent(DisplayMode.self, forKey: .displayMode) ?? .same
        targetDisplay = try c.decodeIfPresent(String.self, forKey: .targetDisplay)
        assignments = try c.decodeIfPresent([String: UUID].self, forKey: .assignments) ?? [:]
        slideshows = try c.decodeIfPresent([String: SlideshowConfig].self, forKey: .slideshows) ?? [:]
        thumbSize = try c.decodeIfPresent(ThumbSize.self, forKey: .thumbSize) ?? .medium
        defaultFit = try c.decodeIfPresent(FitMode.self, forKey: .defaultFit) ?? .auto
        hotkeys = try c.decodeIfPresent([String: HotKey].self, forKey: .hotkeys) ?? AppState.defaultHotkeys
        appearance = try c.decodeIfPresent(AppearanceSwitch.self, forKey: .appearance) ?? AppearanceSwitch()
    }
}

struct AppearanceSwitch: Codable, Equatable {
    var enabled = false
    var light: UUID?
    var dark: UUID?
    /// The appearance last acted on, so a wallpaper picked by hand isn't replaced until macOS changes again.
    var appliedDark: Bool?
}

enum Route: Equatable {
    case grid
    case crop(UUID)
    case settings
}

let slideshowIntervals: [(String, Double)] = [
    ("1 minute", 60), ("5 minutes", 300), ("15 minutes", 900), ("30 minutes", 1800),
    ("1 hour", 3600), ("3 hours", 10800), ("6 hours", 21600), ("12 hours", 43200),
    ("1 day", 86400), ("3 days", 259200), ("1 week", 604800),
]

func intervalLabel(_ seconds: Double) -> String {
    slideshowIntervals.first(where: { $0.1 == seconds })?.0 ?? "\(Int(seconds / 60)) min"
}
