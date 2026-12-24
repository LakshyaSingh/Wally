import Foundation
import ImageIO

/// What Wally needs to know about a library file beyond its size: whether it uses colors outside sRGB, and
/// whether it is a macOS dynamic wallpaper. Read from the file itself, so it also works for older imports.
struct SourceInfo {
    var wideColor = false
    var dynamic: DynamicWallpaper?

    private static var cache: [String: SourceInfo] = [:]
    private static let lock = NSLock()

    static func of(_ url: URL) -> SourceInfo {
        let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        let key = "\(url.path)|\(date?.timeIntervalSince1970 ?? 0)"
        lock.lock(); defer { lock.unlock() }
        if let hit = cache[key] { return hit }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return SourceInfo() }
        let info = SourceInfo(wideColor: CGImageSourceCreateImageAtIndex(src, 0, nil)?.colorSpace?.isWideGamutRGB ?? false,
                              dynamic: DynamicWallpaper(src))
        cache[key] = info
        return info
    }
}

/// A macOS dynamic wallpaper: one HEIC with several pictures, plus a property list saying when to show each.
/// Apple stores the list in the first picture's metadata, under `apple_desktop:`
///   `apr`    light and dark mode           {l: picture, d: picture}
///   `h24`    time of day                   {ti: [{t: 0…1, i: picture}]}
///   `solar`  position of the sun           {si: [{a: altitude, z: azimuth, i: picture}]}
struct DynamicWallpaper: Equatable {
    struct TimeItem: Equatable { let time: Double; let index: Int }
    struct SunItem: Equatable { let altitude: Double; let azimuth: Double; let index: Int }
    enum Kind: Equatable {
        case appearance(light: Int, dark: Int)
        case time([TimeItem])
        case sun([SunItem])
    }

    let kind: Kind
    let frameCount: Int

    var changesWithTime: Bool { if case .appearance = kind { return false } else { return true } }

    init(kind: Kind, frameCount: Int) { self.kind = kind; self.frameCount = frameCount }

    init?(_ src: CGImageSource) {
        let count = CGImageSourceGetCount(src)
        guard count > 1, let meta = CGImageSourceCopyMetadataAtIndex(src, 0, nil),
              let tags = CGImageMetadataCopyTags(meta) as? [CGImageMetadataTag] else { return nil }
        var lists: [String: [String: Any]] = [:]
        for tag in tags where CGImageMetadataTagCopyPrefix(tag) as String? == "apple_desktop" {
            guard let name = CGImageMetadataTagCopyName(tag) as String?,
                  let text = CGImageMetadataTagCopyValue(tag) as? String,
                  let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters),
                  let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { continue }
            lists[name] = list
        }
        func number(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        func index(_ v: Any?) -> Int? { (v as? NSNumber).map(\.intValue).flatMap { (0..<count).contains($0) ? $0 : nil } }

        if let items = lists["solar"]?["si"] as? [[String: Any]] {
            let sun = items.compactMap { d -> SunItem? in
                guard let a = number(d["a"]), let z = number(d["z"]), let i = index(d["i"]) else { return nil }
                return SunItem(altitude: a, azimuth: z, index: i)
            }
            if !sun.isEmpty { self.init(kind: .sun(sun), frameCount: count); return }
        }
        if let items = lists["h24"]?["ti"] as? [[String: Any]] {
            let times = items.compactMap { d -> TimeItem? in
                guard let t = number(d["t"]), let i = index(d["i"]) else { return nil }
                return TimeItem(time: t, index: i)
            }.sorted { $0.time < $1.time }
            if !times.isEmpty { self.init(kind: .time(times), frameCount: count); return }
        }
        if let apr = lists["apr"], let l = index(apr["l"]), let d = index(apr["d"]) {
            self.init(kind: .appearance(light: l, dark: d), frameCount: count); return
        }
        return nil
    }

    /// The picture to show right now.
    func frame(dark: Bool, at date: Date = Date(), calendar: Calendar = .current, place: Sun.Place = .current) -> Int {
        switch kind {
        case .appearance(let l, let d):
            return dark ? d : l
        case .time(let items):
            let c = calendar.dateComponents([.hour, .minute, .second], from: date)
            let now = Double((c.hour ?? 0) * 3600 + (c.minute ?? 0) * 60 + (c.second ?? 0)) / 86400
            return (items.last { $0.time <= now } ?? items[items.count - 1]).index   // before the first: still last night's
        case .sun(let items):
            let sun = Sun.position(at: date, place: place)
            // These files describe the northern sky. South of the equator the sun crosses the north instead.
            let azimuth = place.latitude < 0 ? 180 - sun.azimuth : sun.azimuth
            func closeness(_ i: SunItem) -> Double {
                let r = Double.pi / 180
                return sin(i.altitude * r) * sin(sun.altitude * r)
                    + cos(i.altitude * r) * cos(sun.altitude * r) * cos((i.azimuth - azimuth) * r)
            }
            return items.max { closeness($0) < closeness($1) }!.index
        }
    }
}

/// Where the sun is, to about half a degree. The place comes from the Mac's time zone, so Wally never needs
/// location access.
enum Sun {
    struct Place: Equatable {
        let latitude: Double
        let longitude: Double

        private static var known: (zone: String, place: Place)?

        /// The main city of the Mac's time zone (macOS ships the list), or a guess from its offset.
        static var current: Place {
            let zone = TimeZone.current
            if let known, known.zone == zone.identifier { return known.place }
            let place = inZoneList(zone.identifier)
                ?? Place(latitude: 40, longitude: Double(zone.secondsFromGMT()) / 3600 * 15)
            known = (zone.identifier, place)
            return place
        }

        static func inZoneList(_ id: String) -> Place? {
            guard let list = try? String(contentsOfFile: "/usr/share/zoneinfo/zone.tab", encoding: .utf8) else { return nil }
            for line in list.split(separator: "\n") where !line.hasPrefix("#") {
                let f = line.split(separator: "\t")
                if f.count > 2, f[2] == id { return parse(String(f[1])) }
            }
            return nil
        }

        /// "+340308-1181434" or "+2232+08822": degrees, minutes and maybe seconds.
        static func parse(_ s: String) -> Place? {
            guard let split = s.dropFirst().firstIndex(where: { $0 == "+" || $0 == "-" }) else { return nil }
            func degrees(_ part: Substring, _ width: Int) -> Double? {
                let digits = part.dropFirst()
                guard digits.count >= width + 2, let d = Double(digits.prefix(width)),
                      let m = Double(digits.dropFirst(width).prefix(2)) else { return nil }
                let sec = Double(digits.dropFirst(width + 2)) ?? 0
                return (part.first == "-" ? -1 : 1) * (d + m / 60 + sec / 3600)
            }
            guard let lat = degrees(s[..<split], 2), let lon = degrees(s[split...], 3) else { return nil }
            return Place(latitude: lat, longitude: lon)
        }
    }

    /// Altitude above the horizon, and azimuth clockwise from north, in degrees.
    static func position(at date: Date, place: Place) -> (altitude: Double, azimuth: Double) {
        let r = Double.pi / 180
        let d = date.timeIntervalSince1970 / 86400 + 2440587.5 - 2451545.0   // days since J2000
        let g = (357.529 + 0.98560028 * d) * r
        let q = 280.459 + 0.98564736 * d
        let l = (q + 1.915 * sin(g) + 0.020 * sin(2 * g)) * r
        let e = (23.439 - 0.00000036 * d) * r
        let ra = atan2(cos(e) * sin(l), cos(l)), dec = asin(sin(e) * sin(l))
        let sidereal = (18.697374558 + 24.06570982441908 * d) * 15 + place.longitude
        let h = sidereal * r - ra, lat = place.latitude * r
        let alt = asin(sin(lat) * sin(dec) + cos(lat) * cos(dec) * cos(h))
        let az = atan2(-sin(h) * cos(dec), sin(dec) * cos(lat) - cos(dec) * cos(h) * sin(lat)) / r
        return (alt / r, az < 0 ? az + 360 : az)
    }
}
