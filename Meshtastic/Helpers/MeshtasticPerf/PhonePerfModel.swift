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
    /// Meshtastic Perf: what location did since the last report (no positions).
    var location: PhonePerfLocation?

    static let schemaName = "boatpuck-phone-perf"
    /// The server refuses bodies over 60 KB; stay clear of it.
    static let maxBytes = 56 * 1024

    enum CodingKeys: String, CodingKey {
        case schema, v, id, install, app, device, pages, metrickit, location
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
        if data.count > limit, var location = copy.location {
            location.keepNewest(events: 40, slots: 96)
            copy.location = location
            data = try copy.encoded()
        }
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

/// Meshtastic Perf only: what the app's location updates did between two reports. Times in
/// seconds, no positions: when updates started and stopped and why, how many fixes iOS delivered
/// and how accurate they were, how many the app kept, and what it sent to the radio. `slots` cut
/// the window into 15 minutes (UTC) so a day shows when it happened.
struct PhonePerfLocation: Codable, Equatable {
    struct Slot: Codable, Equatable {
        /// Start of the 15 minutes, UTC.
        var t: String
        var foregroundSeconds = 0.0
        var backgroundSeconds = 0.0
        var locationSeconds = 0.0
        var fixes = 0
        var kept = 0
        var sent = 0

        init(t: String) { self.t = t }

        enum CodingKeys: String, CodingKey {
            case t, fixes, kept, sent
            case foregroundSeconds = "fg_s", backgroundSeconds = "bg_s", locationSeconds = "loc_s"
        }
    }

    /// Something that happened: `e` a name (launch, start, stop, background, ...), `d` a few words.
    struct Event: Codable, Equatable {
        var t: String
        var e: String
        var d: String?
    }

    var fromUTC: String
    var toUTC: String
    /// The app running in the foreground, and awake in the background.
    var foregroundSeconds = 0.0
    var backgroundSeconds = 0.0
    /// Location updates on while the app ran, by where the app was.
    var locationForegroundSeconds = 0.0
    var locationBackgroundSeconds = 0.0
    /// Silences too long for an awake app: iOS had suspended it.
    var asleepSeconds = 0.0
    var fixesForeground = 0
    var fixesBackground = 0
    var kept = 0
    /// Fixes the app threw away, by reason: accuracy (worse than Accurate Locations Only's 5 m),
    /// age (older than 10 s), invalid, stopped (arrived after updates were stopped).
    var dropped: [String: Int] = [:]
    /// Delivered fixes by horizontal accuracy: le5, le20, le65, le200, gt200, none.
    var accuracy: [String: Int] = [:]
    /// Share Location's timer: sent, no_fix (nothing to send), failed, off (Share Location off).
    var sends: [String: Int] = [:]
    var slots: [Slot] = []
    var events: [Event] = []
    var droppedSlots = 0
    var droppedEvents = 0

    init(fromUTC: String, toUTC: String) {
        self.fromUTC = fromUTC; self.toUTC = toUTC
    }

    enum CodingKeys: String, CodingKey {
        case kept, dropped, accuracy, sends, slots, events
        case fromUTC = "from_utc", toUTC = "to_utc"
        case foregroundSeconds = "fg_s", backgroundSeconds = "bg_s"
        case locationForegroundSeconds = "loc_fg_s", locationBackgroundSeconds = "loc_bg_s", asleepSeconds = "asleep_s"
        case fixesForeground = "fixes_fg", fixesBackground = "fixes_bg"
        case droppedSlots = "dropped_slots", droppedEvents = "dropped_events"
    }

    var fixes: Int { fixesForeground + fixesBackground }

    /// Only the newest events and slots, for a report that would not fit otherwise.
    mutating func keepNewest(events: Int, slots: Int) {
        if self.events.count > events {
            droppedEvents += self.events.count - events
            self.events.removeFirst(self.events.count - events)
        }
        if self.slots.count > slots {
            droppedSlots += self.slots.count - slots
            self.slots.removeFirst(self.slots.count - slots)
        }
    }
}

/// Meshtastic Perf only: the running account behind PhonePerfLocation. The meter feeds it from the
/// app's location code and keeps it in a file, so what happened before the app was killed goes out
/// with the next report. Times are seconds since 1970. Not thread-safe; the meter drives it from
/// the main thread.
struct PhonePerfLocationLog: Codable, Equatable {
    static let slotSeconds = 900.0
    static let slotsKept = 192
    static let eventsKept = 200
    /// The meter marks the time at least this often while the app runs.
    static let heartbeat = 60.0
    /// A longer silence means iOS suspended the app: only one heartbeat of it counts as running.
    static let maxSilence = 180.0
    /// A window with something in it goes into a report once it is this old.
    static let reportAfter = 30 * 60.0

    private(set) var window: PhonePerfLocation
    private(set) var windowStart: Double
    /// Location updates started (by the app) and paused (by iOS).
    private(set) var started = false
    private(set) var paused = false
    private(set) var foreground = false
    private(set) var markedAt: Double
    /// When this process last marked the time; after a relaunch, the last sign of the run before.
    private(set) var lastSeen: Double
    /// The run said goodbye (applicationWillTerminate).
    private(set) var goodbye = false
    /// The build that wrote this log (nil in logs from before build 28). A new build that finds
    /// an older build's window on disk reports it under that build: build 24 sent build 20's
    /// night as its own.
    var writtenBy: PhonePerfReport.App?

    init(now: Double) {
        window = PhonePerfLocation(fromUTC: Self.utc(now), toUTC: Self.utc(now))
        windowStart = now; markedAt = now; lastSeen = now
    }

    var on: Bool { started && !paused }

    var hasData: Bool {
        !window.events.isEmpty || window.fixes > 0 || !window.sends.isEmpty
            || window.locationForegroundSeconds + window.locationBackgroundSeconds > 0
    }

    func isDue(now: Double) -> Bool { hasData && now - windowStart >= Self.reportAfter }

    /// Count the time since the last mark under the current state. A silence longer than
    /// `maxSilence` was a suspension: one heartbeat of it counts, the rest is asleep.
    mutating func mark(now: Double) {
        let gap = now - markedAt
        if gap > 0 {
            let counted = gap > Self.maxSilence ? Self.heartbeat : gap
            account(from: markedAt, seconds: counted)
            if gap > Self.maxSilence {
                window.asleepSeconds += gap - counted
                event("asleep", Self.span(gap - counted), at: markedAt + counted)
            }
        }
        // A time before the last mark (a late hop to the main thread, or the clock set back) counts nothing.
        markedAt = max(markedAt, now)
        lastSeen = markedAt
    }

    mutating func note(_ name: String, _ detail: String? = nil, now: Double) {
        mark(now: now)
        event(name, detail, at: now)
    }

    mutating func setStarted(_ value: Bool, reason: String? = nil, now: Double) {
        mark(now: now)
        started = value
        if value { paused = false }
        event(value ? "start" : "stop", reason, at: now)
    }

    mutating func setPaused(_ value: Bool, now: Double) {
        mark(now: now)
        paused = value
        event(value ? "paused" : "resumed", nil, at: now)
    }

    mutating func setForeground(_ value: Bool, now: Double) {
        guard value != foreground else { return }
        mark(now: now)
        foreground = value
        event(value ? "foreground" : "background", nil, at: now)
    }

    /// iOS delivered a fix; `dropped` is why the app threw it away, nil when kept.
    mutating func fix(accuracy: Double, dropped: String?, now: Double) {
        mark(now: now)
        if foreground { window.fixesForeground += 1 } else { window.fixesBackground += 1 }
        window.accuracy[Self.accuracyBucket(accuracy), default: 0] += 1
        let i = slotIndex(at: markedAt)
        window.slots[i].fixes += 1
        if let dropped {
            window.dropped[dropped, default: 0] += 1
        } else {
            window.kept += 1
            window.slots[i].kept += 1
        }
    }

    /// Share Location's timer ran: sent, no_fix, failed or off.
    mutating func send(_ outcome: String, now: Double) {
        mark(now: now)
        window.sends[outcome, default: 0] += 1
        if outcome == "sent" { window.slots[slotIndex(at: markedAt)].sent += 1 }
    }

    mutating func terminating(now: Double) {
        note("terminate", now: now)
        goodbye = true
    }

    /// A new launch found this log on disk. The run before was last seen at `lastSeen`; nothing
    /// after that is known, so nothing more is counted for it.
    mutating func relaunched(now: Double) {
        event("ended", goodbye ? "after terminate" : "no goodbye", at: lastSeen)
        started = false; paused = false; foreground = false; goodbye = false
        markedAt = now; lastSeen = now
    }

    /// The window so far, rounded for a report, and a fresh one from `now`.
    mutating func close(now: Double) -> PhonePerfLocation {
        mark(now: now)
        var out = window
        out.toUTC = Self.utc(now)
        func r(_ x: Double) -> Double { (x * 10).rounded() / 10 }
        out.foregroundSeconds = r(out.foregroundSeconds); out.backgroundSeconds = r(out.backgroundSeconds)
        out.locationForegroundSeconds = r(out.locationForegroundSeconds)
        out.locationBackgroundSeconds = r(out.locationBackgroundSeconds)
        out.asleepSeconds = r(out.asleepSeconds)
        out.slots = out.slots.map { slot in
            var s = slot
            s.foregroundSeconds = r(s.foregroundSeconds); s.backgroundSeconds = r(s.backgroundSeconds)
            s.locationSeconds = r(s.locationSeconds)
            return s
        }
        window = PhonePerfLocation(fromUTC: Self.utc(now), toUTC: Self.utc(now))
        windowStart = now
        return out
    }

    private mutating func account(from start: Double, seconds: Double) {
        var t = start
        var left = seconds
        while left > 0.0005 {
            let slotStart = (t / Self.slotSeconds).rounded(.down) * Self.slotSeconds
            let piece = min(left, slotStart + Self.slotSeconds - t)
            let i = slotIndex(at: t)
            if foreground {
                window.slots[i].foregroundSeconds += piece
                window.foregroundSeconds += piece
                if on { window.locationForegroundSeconds += piece }
            } else {
                window.slots[i].backgroundSeconds += piece
                window.backgroundSeconds += piece
                if on { window.locationBackgroundSeconds += piece }
            }
            if on { window.slots[i].locationSeconds += piece }
            t += piece
            left -= piece
        }
    }

    private mutating func slotIndex(at time: Double) -> Int {
        let t = Self.utc((time / Self.slotSeconds).rounded(.down) * Self.slotSeconds)
        if let last = window.slots.indices.last, window.slots[last].t == t { return last }
        window.slots.append(PhonePerfLocation.Slot(t: t))
        if window.slots.count > Self.slotsKept {
            window.droppedSlots += window.slots.count - Self.slotsKept
            window.slots.removeFirst(window.slots.count - Self.slotsKept)
        }
        return window.slots.count - 1
    }

    private mutating func event(_ name: String, _ detail: String?, at time: Double) {
        window.events.append(PhonePerfLocation.Event(t: Self.utc(time), e: name, d: detail.flatMap(Self.words)))
        if window.events.count > Self.eventsKept {
            window.droppedEvents += window.events.count - Self.eventsKept
            window.events.removeFirst(window.events.count - Self.eventsKept)
        }
    }

    static func accuracyBucket(_ meters: Double) -> String {
        if meters < 0 || meters.isNaN { return "none" }
        if meters <= 5 { return "le5" }
        if meters <= 20 { return "le20" }
        if meters <= 65 { return "le65" }
        if meters <= 200 { return "le200" }
        return "gt200"
    }

    /// A detail the server keeps: letters, digits, space and . _ , ( ) + / -, at most 48.
    static func words(_ text: String) -> String? {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 ._,()+/-")
        let kept = String(text.map { allowed.contains($0) ? $0 : " " }.prefix(48)).trimmingCharacters(in: .whitespaces)
        return kept.isEmpty ? nil : kept
    }

    /// 40 s, 12 min, 2.5 h.
    static func span(_ seconds: Double) -> String {
        if seconds < 90 { return "\(Int(seconds.rounded())) s" }
        if seconds < 5400 { return "\(Int((seconds / 60).rounded())) min" }
        return String(format: "%.1f h", seconds / 3600)
    }

    static func utc(_ time: Double) -> String { PhonePerfReport.utc(Date(timeIntervalSince1970: time)) }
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
    /// The server refuses a page with more view or work names than this, and with it the report.
    static let pageNamesKept = 64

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
            if p.bodies.count > Self.pageNamesKept {
                p.bodies = Dictionary(uniqueKeysWithValues: p.bodies
                    .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                    .prefix(Self.pageNamesKept).map { ($0.key, $0.value) })
            }
            if p.work.count > Self.pageNamesKept {
                p.work = Dictionary(uniqueKeysWithValues: p.work
                    .sorted { $0.value.ms != $1.value.ms ? $0.value.ms > $1.value.ms : $0.key < $1.key }
                    .prefix(Self.pageNamesKept).map { ($0.key, $0.value) })
            }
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
