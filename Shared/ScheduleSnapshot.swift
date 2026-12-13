import Foundation
import Security
import SwiftUI
import UIKit

/// The days ahead as the schedule widgets show them: each day's things with their times and colors.
/// The app works it out from the notebook and leaves it in the keychain group it already shares with its
/// extensions; the widgets only read it. Nothing here leaves the device.
struct ScheduleSnapshot: Codable, Equatable {
    struct Item: Codable, Equatable, Hashable {
        var title: String
        /// Minutes from midnight; nil when it has no time yet.
        var start: Int?
        var end: Int?
        var isEvent = false
        var isMust = false
        var isDone = false
        /// The project's place in the palette; nil for Horme's own green.
        var color: Int?
        /// A color picked for the project (a hue from 0 to 1), over its place in the palette.
        var hue: Double?
        /// A routine: in the day's list, but not a dot on the week or the month.
        var routine: Bool?

        var timeLabel: String { start.map(Self.clock) ?? "" }
        static func clock(_ minutes: Int) -> String { String(format: "%d:%02d", minutes / 60, minutes % 60) }
    }

    /// Where a tap on a schedule widget goes: Horme's calendar.
    static let openURL = URL(string: "horme://calendar")!

    var made = Date()
    /// Day keys ("2026-12-01") to that day's things, timed ones first.
    var days: [String: [Item]] = [:]

    func items(on day: Date, calendar: Calendar = .current) -> [Item] {
        days[Self.key(day, calendar: calendar)] ?? []
    }

    static func key(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    // MARK: Keychain

    private static let service: String = ((Bundle.main.object(forInfoDictionaryKey: "HormeIDBase") as? String)
        .flatMap { $0.isEmpty || $0.contains("$(") ? nil : $0 } ?? defaultBase) + ".schedule"
    #if HORME_STORE
    private static let defaultBase = "com.hormeapp.ios"
    #else
    private static let defaultBase = "io.github.reiji55.threedays"
    #endif

    private static var group: String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "HormeInboxGroup") as? String,
              !value.isEmpty, !value.contains("$(") else { return nil }
        return value
    }

    private static func query() -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: "schedule"]
        if let group { query[kSecAttrAccessGroup as String] = group }
        return query
    }

    static func read() -> ScheduleSnapshot? {
        var request = query()
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? decoder.decode(ScheduleSnapshot.self, from: data)
    }

    @discardableResult
    static func write(_ snapshot: ScheduleSnapshot) -> Bool {
        guard let data = try? encoder.encode(snapshot) else { return false }
        let status = SecItemUpdate(query() as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var item = query()
        item[kSecValueData as String] = data
        // Widgets are drawn while the phone is locked too.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; return encoder
    }()
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601; return decoder
    }()
}

/// The project colors, shared by the app and the widgets.
enum ProjectPalette {
    static let light: [UInt32] = [0x3b6fd4, 0xc2571f, 0x2f8f6b, 0x8a4fbf, 0xb0345c, 0x5c7a1e, 0x1f7f9c, 0x8a6a1f]
    static let dark: [UInt32] = [0x7fa9ff, 0xff9d5c, 0x4fd3a0, 0xc48cf5, 0xff7f9f, 0xb8d858, 0x5ccbe8, 0xe8b85c]

    /// Horme's green, a little lighter in dark mode.
    static let green = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.44, green: 0.7, blue: 0.62, alpha: 1)
            : UIColor(red: 0.2, green: 0.37, blue: 0.34, alpha: 1)
    })

    /// A picked hue as a color as bright and as strong as the palette's, for light or dark mode. Greens and
    /// yellows are taken a little darker in light mode, so white text and thin lines stay readable.
    static func rgb(hue: Double, dark: Bool) -> UIColor {
        let h = hue - floor(hue)
        let angle = (h * 360 - 100) * .pi / 180
        let bump = max(0, cos(angle))
        return dark ? UIColor(hue: h, saturation: 0.52, brightness: 0.98, alpha: 1)
                    : UIColor(hue: h, saturation: 0.72, brightness: 0.8 - 0.22 * bump, alpha: 1)
    }

    static func color(hue: Double) -> Color {
        Color(uiColor: UIColor { traits in rgb(hue: hue, dark: traits.userInterfaceStyle == .dark) })
    }

    static func color(_ index: Int?, hue: Double?) -> Color {
        if let hue { return color(hue: hue) }
        return color(index)
    }

    static func color(_ index: Int?) -> Color {
        guard let index, light.indices.contains(index) else { return green }
        return Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark[index] : light[index]
            return UIColor(red: CGFloat((rgb >> 16) & 0xff) / 255, green: CGFloat((rgb >> 8) & 0xff) / 255,
                           blue: CGFloat(rgb & 0xff) / 255, alpha: 1)
        })
    }
}
