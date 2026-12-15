import Foundation

// Meshtastic Perf (perf branch of wangzang/Meshtastic-Apple only; never sent upstream). Ported unchanged
// from BoatPuck's PHONE-PERF-01 meter (BoatPuck docs/PHONE-PERF.md): while a page scrolls, a
// display link reports each frame; a frame that arrives much later than the display's own frame
// time is a hitch, and its lateness is hitch time. Per page this keeps Apple's hitch-time ratio
// (ms of hitch per s of scrolling: under 5 smooth, 5-10 noticeable, over 10 bad), what recomputed
// and what app work ran, and the worst frames with what ran just before them. Reports are names
// and numbers only. Foundation only.

/// What the phone was doing during a frame, so a slow page is not blamed for a hot phone or a
/// download running beside it.
struct PhonePerfConditions: Equatable {
    var hot = false
    var lowPower = false
    var transfer = false
    var live = false
}

struct PhonePerfWork: Codable, Equatable {
    var n = 0
    var ms = 0.0
    var max = 0.0
}

/// One late frame and what ran since the frame before it.
struct PhonePerfFrame: Codable, Equatable {
    /// Seconds since the report began.
    var t: Double
    /// How late the frame was, ms.
    var ms: Double
    var bodies: [String: Int]?
    var work: [String]?
}

struct PhonePerfPage: Codable, Equatable {
    var page: String
    var scrolls = 0
    var frames = 0
    var hitches = 0
    var over33 = 0
    var over100 = 0
    var scrollSeconds = 0.0
    var hitchMs = 0.0
    var worstMs = 0.0
    var hotSeconds = 0.0
    var lowPowerSeconds = 0.0
    var transferSeconds = 0.0
    var liveSeconds = 0.0
    var size: [String: Int] = [:]
    var bodies: [String: Int] = [:]
    var work: [String: PhonePerfWork] = [:]
    var worst: [PhonePerfFrame] = []

    init(page: String) { self.page = page }

    /// Hitch time per second of scrolling (Apple's hitch-time ratio), ms/s.
    var msPerSecond: Double { scrollSeconds > 0 ? hitchMs / scrollSeconds : 0 }

    enum CodingKeys: String, CodingKey {
        case page, scrolls, frames, hitches, over33, over100, size, bodies, work, worst
        case scrollSeconds = "scroll_s", hitchMs = "hitch_ms", worstMs = "worst_ms", hotSeconds = "hot_s"
        case lowPowerSeconds = "low_power_s", transferSeconds = "transfer_s", liveSeconds = "live_s"
    }
}

/// One day of MetricKit's own measurements (Apple delivers them about daily).
struct PhonePerfMetricKit: Codable, Equatable {
    struct HangStack: Codable, Equatable {
        var ms: Double?
        /// MXCallStackTree's JSON, as Apple wrote it (symbolicate with the build's dSYMs).
        var tree: String
    }
    var fromUTC: String?
    var toUTC: String?
    var scrollHitchMsPerSecond: Double?
    var hangs: Int?
    var hangSeconds: Double?
    var hangStacks: [HangStack]?
    // Battery (Meshtastic Perf only): the day's inputs to iOS's per-app battery figure, in
    // seconds. Location time is split by the accuracy the app asked Core Location for.
    var foregroundSeconds: Double?
    var backgroundSeconds: Double?
    var backgroundLocationSeconds: Double?
    var cpuSeconds: Double?
    var locationNavigationSeconds: Double?
    var locationBestSeconds: Double?
    var location10mSeconds: Double?
    var location100mSeconds: Double?
    var location1kmSeconds: Double?
    var location3kmSeconds: Double?
    /// Times iOS flagged this app for using too much CPU (MXCPUExceptionDiagnostic).
    var cpuExceptions: Int?

    enum CodingKeys: String, CodingKey {
        case fromUTC = "from_utc", toUTC = "to_utc", scrollHitchMsPerSecond = "scroll_hitch_ms_per_s"
        case hangs, hangSeconds = "hang_s", hangStacks = "hang_stacks"
        case foregroundSeconds = "foreground_s", backgroundSeconds = "background_s"
        case backgroundLocationSeconds = "background_location_s", cpuSeconds = "cpu_s"
        case locationNavigationSeconds = "location_navigation_s", locationBestSeconds = "location_best_s"
        case location10mSeconds = "location_10m_s", location100mSeconds = "location_100m_s"
        case location1kmSeconds = "location_1km_s", location3kmSeconds = "location_3km_s"
        case cpuExceptions = "cpu_exceptions"
    }
}

/// What the app sends (POST /api/perf on the Crew Replay server, crew/server/crew_server.py).
struct PhonePerfReport: Codable, Equatable {
    struct App: Codable, Equatable { var version: String?; var build: String?; var commit: String?; var branch: String? }
    struct Device: Codable, Equatable { var model: String?; var os: String?; var fps: Int? }
    var schema = PhonePerfReport.schemaName
    var v = 1
    var id: String
    var install: String
    var app: App
    var device: Device
    var fromUTC: String
    var toUTC: String
    var pages: [PhonePerfPage]
    var metrickit: [PhonePerfMetricKit]?

    static let schemaName = "boatpuck-phone-perf"
    /// The server refuses bodies over 60 KB; stay clear of it.
    static let maxBytes = 56 * 1024

    enum CodingKeys: String, CodingKey {
        case schema, v, id, install, app, device, pages, metrickit
        case fromUTC = "from_utc", toUTC = "to_utc"
    }

    var scrollSeconds: Double { pages.reduce(0) { $0 + $1.scrollSeconds } }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    /// The report as JSON within `maxBytes`: worst frames go first, then hang stacks, then the
    /// least-scrolled pages, until it fits.
    func encodedWithinLimit(_ limit: Int = PhonePerfReport.maxBytes) throws -> Data {
        var copy = self
        var data = try copy.encoded()
        if data.count <= limit { return data }
        copy.pages = copy.pages.map { var p = $0; p.worst = Array(p.worst.prefix(2)); return p }
        data = try copy.encoded()
        if data.count <= limit { return data }
        copy.metrickit = copy.metrickit?.map { var m = $0; m.hangStacks = nil; return m }
        data = try copy.encoded()
        copy.pages.sort { $0.scrollSeconds > $1.scrollSeconds }
        while data.count > limit, !copy.pages.isEmpty {
            copy.pages.removeLast()
            data = try copy.encoded()
        }
        return data
    }

    static func utc(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }

    /// 16 URL-safe characters (report and install ids).
    static func randomID() -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
        return String((0..<16).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] })
    }
}

/// The accounting for one report: frames in, per-page totals out. Not thread-safe; the meter
/// drives it from the main thread.
struct PhonePerfLedger {
    /// A frame is a hitch when it came at least this many frame times after the one before.
    static let hitchFactor = 1.5
    /// A gap this long is a suspension or a stall the display link did not see through, not scrolling.
    static let maxFrameGap = 1.0
    static let worstKept = 8
    static let frameNamesKept = 12

    private(set) var pages: [String: PhonePerfPage] = [:]
    private(set) var activePage: String?
    private var lastTimestamp: Double?
    private var sinceFrameBodies: [String: Int] = [:]
    private var sinceFrameWork: [String] = []

    var isEmpty: Bool { pages.isEmpty }
    var scrolling: Bool { activePage != nil }

    mutating func beginScroll(page: String, size: [String: Int] = [:]) {
        activePage = page
        lastTimestamp = nil
        sinceFrameBodies = [:]; sinceFrameWork = []
        var stats = pages[page] ?? PhonePerfPage(page: page)
        stats.scrolls += 1
        for (key, value) in size { stats.size[key] = max(stats.size[key] ?? 0, value) }
        pages[page] = stats
    }

    mutating func endScroll() {
        activePage = nil
        lastTimestamp = nil
    }

    /// A view body ran while scrolling.
    mutating func body(_ name: String) {
        guard let page = activePage else { return }
        pages[page]?.bodies[name, default: 0] += 1
        sinceFrameBodies[name, default: 0] += 1
    }

    /// App work on the main thread while scrolling, `ms` long.
    mutating func work(_ name: String, ms: Double) {
        guard let page = activePage else { return }
        var stat = pages[page]?.work[name] ?? PhonePerfWork()
        stat.n += 1; stat.ms += ms; stat.max = max(stat.max, ms)
        pages[page]?.work[name] = stat
        if !sinceFrameWork.contains(name) { sinceFrameWork.append(name) }
    }

    /// One display-link frame: `timestamp` (s) of this frame, `frameDuration` (s) the display's
    /// own frame time now (120 Hz: 8.3 ms; Low Power Mode: 16.7 ms), `reportTime` (s) since the
    /// report began. Returns the frame's hitch time in ms (0 for an on-time frame).
    @discardableResult
    mutating func frame(timestamp: Double, frameDuration: Double, reportTime: Double, conditions: PhonePerfConditions) -> Double {
        guard let page = activePage, var stats = pages[page] else { return 0 }
        defer { sinceFrameBodies = [:]; sinceFrameWork = [] }
        guard let last = lastTimestamp else { lastTimestamp = timestamp; return 0 }
        lastTimestamp = timestamp
        let gap = timestamp - last
        guard gap > 0, gap < Self.maxFrameGap else { return 0 }
        let expected = frameDuration > 0.001 ? frameDuration : 1.0 / 60
        stats.frames += 1
        stats.scrollSeconds += gap
        if conditions.hot { stats.hotSeconds += gap }
        if conditions.lowPower { stats.lowPowerSeconds += gap }
        if conditions.transfer { stats.transferSeconds += gap }
        if conditions.live { stats.liveSeconds += gap }
        var lateMs = 0.0
        if gap >= expected * Self.hitchFactor {
            lateMs = (gap - expected) * 1000
            stats.hitches += 1
            stats.hitchMs += lateMs
            stats.worstMs = max(stats.worstMs, lateMs)
            if lateMs >= 33 { stats.over33 += 1 }
            if lateMs >= 100 { stats.over100 += 1 }
            let bodies = sinceFrameBodies.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .prefix(Self.frameNamesKept)
            let note = PhonePerfFrame(t: (reportTime * 1000).rounded() / 1000, ms: (lateMs * 10).rounded() / 10,
                                      bodies: bodies.isEmpty ? nil : Dictionary(uniqueKeysWithValues: Array(bodies)),
                                      work: sinceFrameWork.isEmpty ? nil : Array(sinceFrameWork.prefix(Self.frameNamesKept)))
            if stats.worst.count < Self.worstKept {
                stats.worst.append(note)
            } else if let least = stats.worst.indices.min(by: { stats.worst[$0].ms < stats.worst[$1].ms }),
                      stats.worst[least].ms < note.ms {
                stats.worst[least] = note
            }
        }
        pages[page] = stats
        return lateMs
    }

    /// The pages worth sending: anything that scrolled for at least a frame, sorted by name.
    func reportPages() -> [PhonePerfPage] {
        pages.values.filter { $0.frames > 0 }.map { page in
            var p = page
            p.scrollSeconds = (p.scrollSeconds * 1000).rounded() / 1000
            p.hitchMs = (p.hitchMs * 10).rounded() / 10
            p.worstMs = (p.worstMs * 10).rounded() / 10
            p.worst.sort { $0.ms > $1.ms }
            return p
        }.sorted { $0.page < $1.page }
    }
}

/// Reports waiting to be sent, one JSON file each, at most `limit` (the oldest go first).
/// Kept in Application Support so a report made at sea goes out once the phone is online.
struct PhonePerfOutbox {
    let folder: URL
    var limit = 20

    init(folder: URL, limit: Int = 20) {
        self.folder = folder; self.limit = limit
    }

    func add(_ data: Data, id: String, now: Date = Date()) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = String(format: "%013lld", Int64(now.timeIntervalSince1970 * 1000)) + "-\(id).json"
        try data.write(to: folder.appendingPathComponent(name), options: .atomic)
        let files = pending()
        if files.count > limit {
            for old in files.prefix(files.count - limit) { try? FileManager.default.removeItem(at: old) }
        }
    }

    /// Oldest first.
    func pending() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasSuffix(".json") }.sorted().map { folder.appendingPathComponent($0) }
    }

    func remove(_ url: URL) { try? FileManager.default.removeItem(at: url) }
}

/// When to try sending: on leaving the app at most every `interval`, at once on Send now, and
/// after a failure not before `retry` has passed.
struct PhonePerfSendPolicy {
    var interval: TimeInterval = 30 * 60
    var retry: TimeInterval = 5 * 60

    func shouldSend(now: Date, lastSent: Date?, lastFailure: Date?, force: Bool) -> Bool {
        if force { return true }
        if let lastFailure, now.timeIntervalSince(lastFailure) < retry { return false }
        guard let lastSent else { return true }
        return now.timeIntervalSince(lastSent) >= interval
    }
}

/// What the server says about this phone's reports (GET /api/perf/status, and with each upload):
/// the flag, and whether anyone has checked them. Boat → Smoothness reports turns orange when
/// reports have waited over a day and a half unchecked: the daily check has stopped.
struct PhonePerfServerStatus: Codable, Equatable {
    var flag: String
    var headline: String
    var unchecked: Int
    var lastCheckedUTC: String?
    var oldestUncheckedUTC: String?
    var overdue: Bool

    enum CodingKeys: String, CodingKey {
        case flag, headline, unchecked, overdue
        case lastCheckedUTC = "last_checked_utc", oldestUncheckedUTC = "oldest_unchecked_utc"
    }

    var needsAttention: Bool { overdue }

    /// The Boat row's second line.
    func rowDetail(timeZone: TimeZone = .current) -> String {
        if overdue {
            let since = Self.short(oldestUncheckedUTC, timeZone: timeZone).map { " since \($0)" } ?? ""
            return "\(unchecked) report\(unchecked == 1 ? "" : "s") waiting for a check\(since)"
        }
        let checked = Self.short(lastCheckedUTC, timeZone: timeZone).map { "checked \($0)" } ?? "not checked yet"
        switch flag {
        case "look": return "Rough pages flagged · \(checked)"
        case "watch": return "A page to watch · \(checked)"
        default: return "How smoothly each page scrolls · \(checked)"
        }
    }

    /// "Tue 07:58" in the phone's time zone.
    static func short(_ utc: String?, timeZone: TimeZone = .current) -> String? {
        guard let utc else { return nil }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime]
        guard let date = parser.date(from: utc) else { return nil }
        let out = DateFormatter()
        out.locale = Locale(identifier: "en_US_POSIX")
        out.timeZone = timeZone
        out.dateFormat = "EEE HH:mm"
        return out.string(from: date)
    }
}
