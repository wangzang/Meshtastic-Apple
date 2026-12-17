import SwiftUI
import UIKit
import MetricKit

// Meshtastic Perf (perf branch of wangzang/Meshtastic-Apple only; never sent upstream): BoatPuck's
// PHONE-PERF-01 scroll hitch meter in the Meshtastic app. A page marks its scroll view with
// .perfScroll("name"); while it scrolls, a display link times every frame (PhonePerfLedger in
// PhonePerfModel.swift). View bodies and main-thread work say they ran (PhonePerf.body /
// PhonePerf.work), so a late frame names what ran before it. Reports go to Karl's Crew Replay
// server (POST /api/perf with this app's own write-only key, kept apart from BoatPuck's) when the
// app goes to the background, at most every 30 minutes, and on Send now; offline they wait in
// Application Support. Settings → Developers → Smoothness reports.
//
// Location (December 16, 2026): the app's location code reports to PerfLocation when updates start
// and stop, each fix iOS delivers (its accuracy and whether the app kept it) and each run of Share
// Location's timer. PhonePerfLocationLog counts it in 15-minute slots and is saved to a file, so a
// run that is killed still reports; each report carries what happened since the last one. No positions.

enum PhonePerf {
    /// A view body ran. Counted only while a page scrolls; otherwise one check and out.
    @MainActor static func body(_ name: String) {
        PhonePerfMeter.shared.body(name)
    }

    /// Time `run` when it runs on the main thread while a page scrolls.
    static func work<T>(_ name: String, _ run: () throws -> T) rethrows -> T {
        guard Thread.isMainThread else { return try run() }
        let start = CACurrentMediaTime()
        defer {
            let ms = (CACurrentMediaTime() - start) * 1000
            MainActor.assumeIsolated { PhonePerfMeter.shared.work(name, ms: ms) }
        }
        return try run()
    }
}

/// Meshtastic Perf: the app's location code reports here, from any thread. Each call takes the time
/// now and hands it to the meter on the main thread.
enum PerfLocation {
    /// Something happened: launch, settings, auth, recording, bg_session, error, sender_start, ...
    static func event(_ name: String, _ detail: String? = nil) {
        let now = Date().timeIntervalSince1970
        Task { @MainActor in PhonePerfMeter.shared.locationEvent(name, detail, at: now) }
    }

    /// The app started (`reason`: launch, compass) or stopped location updates.
    static func started(_ value: Bool, reason: String? = nil) {
        let now = Date().timeIntervalSince1970
        Task { @MainActor in PhonePerfMeter.shared.locationStarted(value, reason: reason, at: now) }
    }

    /// iOS paused or resumed the updates (pausesLocationUpdatesAutomatically).
    static func paused(_ value: Bool) {
        let now = Date().timeIntervalSince1970
        Task { @MainActor in PhonePerfMeter.shared.locationPaused(value, at: now) }
    }

    /// A fix arrived: its horizontal accuracy (m), and why the app threw it away (nil: kept).
    static func fix(accuracy: Double, dropped: String? = nil) {
        let now = Date().timeIntervalSince1970
        Task { @MainActor in PhonePerfMeter.shared.locationFix(accuracy: accuracy, dropped: dropped, at: now) }
    }

    /// Share Location's timer ran: sent, no_fix, failed or off.
    static func send(_ outcome: String) {
        let now = Date().timeIntervalSince1970
        Task { @MainActor in PhonePerfMeter.shared.locationSend(outcome, at: now) }
    }
}

extension View {
    /// Time this page's scrolling under `page` (lower case, digits, ._-). `size` says how much
    /// the page holds (rows, samples), so a slow page can be told from a big one. Scroll phases
    /// need iOS 18; on iOS 17 nothing is measured.
    @ViewBuilder
    func perfScroll(_ page: String, size: [String: Int] = [:]) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            modifier(PerfScrollModifier(page: page, size: size))
        } else {
            self
        }
    }
}

@available(iOS 18.0, macOS 15.0, *)
private struct PerfScrollModifier: ViewModifier {
    let page: String
    let size: [String: Int]
    /// A tab TabView keeps alive off screen still lays out: build 27 filed 3.9 s of Device
    /// Config, during a radio reboot, as Connect scrolling because the hidden Connect list
    /// shifted when its connection rows changed. Only an on-screen page's offset counts.
    @State private var onScreen = false

    func body(content: Content) -> some View {
        content.onScrollPhaseChange { old, new in
            if old == .idle, new != .idle {
                PhonePerfMeter.shared.scrollBegan(page: page, size: size)
            } else if new == .idle, old != .idle {
                PhonePerfMeter.shared.scrollEnded(page: page)
            }
        }
        // Fallback: the Map key and Offline charts sheets were scrolled on build 330 but never
        // appeared in a report, so their phases never arrived. The offset moving starts the
        // meter for a page that has not reported a phase; 0.3 s without movement ends it.
        .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y }) { old, new in
            if old != new, onScreen { PhonePerfMeter.shared.scrollMoved(page: page, size: size) }
        }
        .onAppear { onScreen = true }
        // A scroll view that leaves mid-scroll (a tab switch while it still glides) never says
        // idle; without this the meter kept "scrolling" Trim for 41 s of Recordings (build 326).
        .onDisappear {
            onScreen = false
            PhonePerfMeter.shared.scrollEnded(page: page)
        }
    }
}

@MainActor
final class PhonePerfMeter: NSObject, ObservableObject {
    static let shared = PhonePerfMeter()

    @Published private(set) var sending = false
    @Published private(set) var pendingCount = 0
    @Published private(set) var lastSentAt: Date?
    @Published private(set) var lastResult: String?
    /// The pages of the report being gathered, and of the last one closed (for the Smoothness page).
    @Published private(set) var current: [PhonePerfPage] = []
    @Published private(set) var lastReport: [PhonePerfPage] = []
    /// The server's flag and whether these reports have been checked (Boat row, Smoothness page).
    @Published private(set) var serverStatus: PhonePerfServerStatus?
    private var statusReadAt: Date?
    /// Location since the last report (for the Smoothness page).
    @Published private(set) var locationNow: PhonePerfLocation?

    let uploadURL: URL?
    private let uploadKey: String?
    var uploadsConfigured: Bool { uploadURL != nil && uploadKey != nil }

    private var ledger = PhonePerfLedger()
    private var reportStart = Date()
    private var reportStartTime = CACurrentMediaTime()
    private var link: CADisplayLink?
    private var scrollingPage: String?
    private var scrollStartedAt = 0.0
    /// Pages whose scroll view has reported a phase; the offset fallback leaves them alone.
    private var phasePages: Set<String> = []
    /// The open scroll came from the offset fallback; it ends 0.3 s after the last movement.
    private var moving = false
    private var movedAt = 0.0
    /// No real scroll lasts this long; past it the scroll is taken as over.
    private static let longestScroll: CFTimeInterval = 30
    private var metricKit: [PhonePerfMetricKit] = []
    private var appConditions: @MainActor () -> (live: Bool, transfer: Bool) = { (false, false) }
    private var conditions = PhonePerfConditions()
    private var conditionsReadAt = 0.0
    private var lastFailure: Date?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private let outbox: PhonePerfOutbox
    private let policy = PhonePerfSendPolicy()
    private let defaults = UserDefaults.standard
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 40
        config.waitsForConnectivity = false
        config.allowsConstrainedNetworkAccess = false   // Low Data Mode: wait for another network
        return URLSession(configuration: config)
    }()

    private var locationLog: PhonePerfLocationLog
    private let locationFile: URL
    private var locationSavedAt = 0.0
    private var heartbeatTimer: Timer?
    private var locationSettings: @MainActor () -> [(String, String)] = { [] }
    private var lastSettings: [String: String] = [:]

    private static let thisBuild: PhonePerfReport.App = {
        let app = MeshtasticPerfBuildIdentity.current
        return .init(version: app.version.isEmpty ? nil : app.version, build: app.build.isEmpty ? nil : app.build,
                     commit: app.commit.isEmpty ? nil : app.commit, branch: app.branch.isEmpty ? nil : app.branch)
    }()

    private static let lastSentKey = "MeshtasticPerf.perf.lastSent"
    private static let installKey = "MeshtasticPerf.perf.install"

    override private init() {
        let info = Bundle.main.infoDictionary ?? [:]
        func setting(_ key: String) -> String? {
            let text = (info[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty || text.hasPrefix("$(") ? nil : text   // an unexpanded build setting is not a value
        }
        uploadURL = setting("MeshtasticPerfUploadURL").flatMap(URL.init(string:))
        uploadKey = setting("MeshtasticPerfUploadKey")
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        outbox = PhonePerfOutbox(folder: support.appendingPathComponent("SmoothnessReports", isDirectory: true))
        // The log a run before this one left: it ended at its last mark, killed or not.
        locationFile = support.appendingPathComponent("MeshtasticPerf", isDirectory: true)
            .appendingPathComponent("location-log.json")
        let now = Date().timeIntervalSince1970
        var olderBuild: (window: PhonePerfLocation, app: PhonePerfReport.App)?
        if let data = try? Data(contentsOf: locationFile),
           var saved = try? JSONDecoder().decode(PhonePerfLocationLog.self, from: data) {
            saved.relaunched(now: now)
            if let app = saved.writtenBy, app != Self.thisBuild, saved.hasData {
                olderBuild = (saved.close(now: now), app)
            }
            locationLog = saved
        } else {
            locationLog = PhonePerfLocationLog(now: now)
        }
        locationLog.writtenBy = Self.thisBuild
        super.init()
        lastSentAt = defaults.object(forKey: Self.lastSentKey) as? Date
        if let olderBuild {
            let report = PhonePerfReport(
                id: PhonePerfReport.randomID(), install: installID, app: olderBuild.app,
                device: .init(model: Self.deviceModel, os: UIDevice.current.systemVersion, fps: nil),
                fromUTC: olderBuild.window.fromUTC, toUTC: olderBuild.window.toUTC, pages: [],
                metrickit: nil, location: olderBuild.window)
            if let data = try? report.encodedWithinLimit() {
                try? outbox.add(data, id: report.id)
            }
        }
        pendingCount = outbox.pending().count
        startHeartbeat()
        saveLocationLog(force: true)
    }

    // MARK: scrolling

    /// What the rest of the app is doing, read about twice a second. In Meshtastic Perf `live` is a
    /// radio connected and `transfer` is the app's own "high mesh traffic" state.
    func attach(_ conditions: @escaping @MainActor () -> (live: Bool, transfer: Bool)) {
        appConditions = conditions
    }

    /// A marked page is scrolling now.
    var isScrolling: Bool { scrollingPage != nil }

    func scrollBegan(page: String, size: [String: Int]) {
        phasePages.insert(page)
        begin(page: page, size: size)
    }

    /// The fallback for a scroll view that never reports a phase (seen in sheets, build 330).
    func scrollMoved(page: String, size: [String: Int]) {
        guard !phasePages.contains(page) else { return }
        movedAt = CACurrentMediaTime()
        if scrollingPage != page {
            begin(page: page, size: size)
            moving = true
        }
    }

    private func begin(page: String, size: [String: Int]) {
        moving = false
        scrollingPage = page
        scrollStartedAt = CACurrentMediaTime()
        ledger.beginScroll(page: page, size: size)
        if link == nil {
            let l = CADisplayLink(target: self, selector: #selector(step(_:)))
            // Scrolling already runs the display at its top rate; match it so 120 Hz hitches
            // show (Info.plist CADisableMinimumFrameDurationOnPhone allows above 60 Hz).
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            l.add(to: .main, forMode: .common)
            link = l
        }
    }

    func scrollEnded(page: String) {
        guard scrollingPage == page else { return }
        scrollingPage = nil
        moving = false
        ledger.endScroll()
        link?.invalidate(); link = nil
    }

    func body(_ name: String) {
        if ledger.scrolling { ledger.body(name) }
    }

    func work(_ name: String, ms: Double) {
        if ledger.scrolling { ledger.work(name, ms: ms) }
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = link.timestamp
        if let page = scrollingPage, CACurrentMediaTime() - scrollStartedAt > Self.longestScroll
            || (moving && CACurrentMediaTime() - movedAt > 0.3) {
            scrollEnded(page: page)
            return
        }
        if now - conditionsReadAt > 0.5 {
            conditionsReadAt = now
            let app = appConditions()
            let thermal = ProcessInfo.processInfo.thermalState
            conditions = PhonePerfConditions(hot: thermal == .serious || thermal == .critical,
                                             lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                                             transfer: app.transfer, live: app.live)
        }
        ledger.frame(timestamp: now, frameDuration: link.targetTimestamp - link.timestamp,
                     reportTime: now - reportStartTime, conditions: conditions)
    }

    // MARK: reports

    /// The pages gathered so far, for the Smoothness page.
    func refresh() {
        current = ledger.reportPages()
        pendingCount = outbox.pending().count
        locationNow = locationLog.hasData ? locationLog.window : nil
    }

    /// Close the report being gathered into the outbox. Under a second of scrolling (and no
    /// MetricKit) carries on into the next report unless `force`.
    private func closeReport(force: Bool) {
        let pages = ledger.reportPages()
        let scrolled = pages.reduce(0) { $0 + $1.scrollSeconds }
        let now = Date().timeIntervalSince1970
        // Location alone closes a report once its window is half an hour old (or on Send now).
        let locationDue = locationLog.isDue(now: now) || (force && locationLog.hasData)
        guard !pages.isEmpty || !metricKit.isEmpty || locationDue,
              force || scrolled >= 1 || !metricKit.isEmpty || locationDue else { return }
        let location = locationLog.hasData ? locationLog.close(now: now) : nil
        saveLocationLog(force: true)
        let report = PhonePerfReport(
            id: PhonePerfReport.randomID(), install: installID, app: Self.thisBuild,
            device: .init(model: Self.deviceModel, os: UIDevice.current.systemVersion, fps: Self.maximumFramesPerSecond),
            fromUTC: PhonePerfReport.utc(reportStart), toUTC: PhonePerfReport.utc(Date()), pages: pages,
            metrickit: metricKit.isEmpty ? nil : Array(metricKit.suffix(4)), location: location)
        if let data = try? report.encodedWithinLimit() {
            try? outbox.add(data, id: report.id)
        }
        lastReport = pages
        metricKit = []
        let page = scrollingPage
        ledger = PhonePerfLedger()
        if let page { ledger.beginScroll(page: page) }
        reportStart = Date(); reportStartTime = CACurrentMediaTime()
        refresh()
    }

    /// Leaving the app: close the report and send what is waiting, within a short background task.
    func appBackgrounded() {
        if let page = scrollingPage { scrollEnded(page: page) }
        locationLog.setForeground(false, now: Date().timeIntervalSince1970)
        saveLocationLog(force: true)
        closeReport(force: false)
        guard uploadsConfigured, !outbox.pending().isEmpty,
              policy.shouldSend(now: Date(), lastSent: lastSentAt, lastFailure: lastFailure, force: false) else { return }
        if backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Meshtastic Perf smoothness report") { [weak self] in
                MainActor.assumeIsolated { self?.endBackgroundTask() }
            }
        }
        Task { await send(); endBackgroundTask() }
    }

    /// Back in the app: retry reports that waited (a sail without internet), on the same schedule,
    /// and ask the server whether the earlier ones were checked (at most every 10 minutes).
    func appActive() {
        locationLog.setForeground(true, now: Date().timeIntervalSince1970)
        noteLocationSettings()
        saveLocationLog(force: true)
        Task { await refreshServerStatus(force: false) }
        guard uploadsConfigured, !outbox.pending().isEmpty,
              policy.shouldSend(now: Date(), lastSent: lastSentAt, lastFailure: lastFailure, force: false) else { return }
        Task { await send() }
    }

    /// GET /api/perf/status with the report key. Quiet on failure: the last answer stays.
    func refreshServerStatus(force: Bool) async {
        guard let uploadURL, let uploadKey else { return }
        if !force, let read = statusReadAt, Date().timeIntervalSince(read) < 600 { return }
        statusReadAt = Date()
        var request = URLRequest(url: uploadURL.appendingPathComponent("status"))
        request.setValue("Bearer \(uploadKey)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let status = try? JSONDecoder().decode(PhonePerfServerStatus.self, from: data) else { return }
        serverStatus = status
    }

    private struct UploadReply: Decodable { let status: PhonePerfServerStatus? }

    /// Send now (the Smoothness page): close the report whatever its length and send everything.
    func sendNow() {
        closeReport(force: true)
        Task { await send() }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func send() async {
        guard let uploadURL, let uploadKey else {
            lastResult = "This build has no report key, so reports stay on this phone."
            return
        }
        guard !sending else { return }
        sending = true
        defer { sending = false; pendingCount = outbox.pending().count }
        var sent = 0, failed = false
        files: for file in outbox.pending() {
            guard let data = try? Data(contentsOf: file) else { outbox.remove(file); continue }
            var request = URLRequest(url: uploadURL)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(uploadKey)", forHTTPHeaderField: "Authorization")
            do {
                let (reply, response) = try await session.upload(for: request, from: data)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                switch status {
                case 200:
                    outbox.remove(file); sent += 1
                    if let server = (try? JSONDecoder().decode(UploadReply.self, from: reply))?.status {
                        serverStatus = server; statusReadAt = Date()
                    }
                case 400, 413:
                    // The server will never take this one; keep the rest moving.
                    outbox.remove(file)
                    lastResult = "One report was refused by the server (\(status)) and dropped."
                default:
                    failed = true
                    lastFailure = Date()
                    lastResult = status == 401 ? "The server refused this build's report key." : "Not sent: the server answered \(status)."
                    break files
                }
            } catch {
                failed = true
                lastFailure = Date()
                lastResult = "Not sent: no internet connection here. It will go later."
                break files
            }
        }
        if sent > 0 {
            let now = Date()
            lastSentAt = now
            defaults.set(now, forKey: Self.lastSentKey)
        }
        if sent > 0, !failed {
            lastFailure = nil
            lastResult = sent == 1 ? "Sent 1 report." : "Sent \(sent) reports."
        }
    }

    private var installID: String {
        if let id = defaults.string(forKey: Self.installKey), id.count >= 8 { return id }
        let id = PhonePerfReport.randomID()
        defaults.set(id, forKey: Self.installKey)
        return id
    }

    private static var maximumFramesPerSecond: Int? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.maximumFramesPerSecond }.first
    }

    private static let deviceModel: String = {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }()

    // MARK: location (Meshtastic Perf)

    /// What the location settings are now, as (event, detail) pairs; recorded when they change.
    func attachLocationSettings(_ read: @escaping @MainActor () -> [(String, String)]) {
        locationSettings = read
    }

    /// A launch: why iOS started the app (its launch options), and the settings it runs with.
    func locationLaunch(reason: String) {
        locationLog.note("launch", reason, now: Date().timeIntervalSince1970)
        noteLocationSettings()
        saveLocationLog(force: true)
    }

    private func noteLocationSettings() {
        let now = Date().timeIntervalSince1970
        for (name, detail) in locationSettings() where lastSettings[name] != detail {
            lastSettings[name] = detail
            locationLog.note(name, detail, now: now)
        }
    }

    func locationEvent(_ name: String, _ detail: String?, at time: Double) {
        locationLog.note(name, detail, now: time)
        saveLocationLog(force: true)
    }

    func locationStarted(_ value: Bool, reason: String?, at time: Double) {
        locationLog.setStarted(value, reason: reason, now: time)
        saveLocationLog(force: true)
    }

    func locationPaused(_ value: Bool, at time: Double) {
        locationLog.setPaused(value, now: time)
        saveLocationLog(force: true)
    }

    func locationFix(accuracy: Double, dropped: String?, at time: Double) {
        locationLog.fix(accuracy: accuracy, dropped: dropped, now: time)
        saveLocationLog(force: false)
    }

    func locationSend(_ outcome: String, at time: Double) {
        locationLog.send(outcome, now: time)
        saveLocationLog(force: false)
    }

    /// applicationWillTerminate: iOS says goodbye only to an app that is running when it is
    /// killed, not to a suspended one.
    func appTerminating() {
        locationLog.terminating(now: Date().timeIntervalSince1970)
        saveLocationLog(force: true)
    }

    /// Marks the time every minute or so while the app runs, so a suspension shows as a gap and
    /// a killed run ends near its last mark. Runs only while the app does.
    private func startHeartbeat() {
        let timer = Timer(timeInterval: PhonePerfLocationLog.heartbeat, repeats: true) { _ in
            MainActor.assumeIsolated { PhonePerfMeter.shared.heartbeat() }
        }
        timer.tolerance = 30
        RunLoop.main.add(timer, forMode: .common)
        heartbeatTimer = timer
    }

    private func heartbeat() {
        locationLog.mark(now: Date().timeIntervalSince1970)
        saveLocationLog(force: false)
    }

    /// Writes the log at once for an event, otherwise at most every two minutes.
    private func saveLocationLog(force: Bool) {
        let now = Date().timeIntervalSince1970
        guard force || now - locationSavedAt >= 120 else { return }
        locationSavedAt = now
        guard let data = try? JSONEncoder().encode(locationLog) else { return }
        try? FileManager.default.createDirectory(at: locationFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: locationFile, options: .atomic)
    }

    // MARK: MetricKit

    /// Apple's own daily measurements: scroll hitch ratio, hang time, hang call stacks, and the
    /// battery inputs (time in the foreground and background, CPU time, location time).
    func startMetricKit() {
        MXMetricManager.shared.add(self)
        // What iOS delivered before, in case the run it went to was killed or updated before
        // its report closed. Payloads already reported are skipped in received.
        didReceive(MXMetricManager.shared.pastPayloads)
        didReceive(MXMetricManager.shared.pastDiagnosticPayloads)
    }

    private static let metricKitSeenKey = "MeshtasticPerf.perf.metricKitSeen"

    /// Each payload goes into a report at once: the outbox is on disk, this meter's memory isn't,
    /// and iOS delivers a payload only once (a day's battery numbers were lost to an app update).
    fileprivate func received(_ entries: [PhonePerfMetricKit]) {
        var seen = defaults.stringArray(forKey: Self.metricKitSeenKey) ?? []
        let fresh = entries.filter { !seen.contains($0.seenKey) }
        guard !fresh.isEmpty else { return }
        seen = Array((seen + fresh.map(\.seenKey)).suffix(40))
        defaults.set(seen, forKey: Self.metricKitSeenKey)
        metricKit = Array((metricKit + fresh).suffix(4))
        closeReport(force: false)
    }
}

private extension PhonePerfMetricKit {
    /// Which payload an entry came from: its time span.
    var seenKey: String { "\(fromUTC ?? "?") \(toUTC ?? "?")" }
}

extension PhonePerfMeter: MXMetricManagerSubscriber {
    nonisolated func didReceive(_ payloads: [MXMetricPayload]) {
        let entries = payloads.map { payload -> PhonePerfMetricKit in
            var hangs = 0
            var hangSeconds = 0.0
            if let histogram = payload.applicationResponsivenessMetrics?.histogrammedApplicationHangTime {
                let buckets = histogram.bucketEnumerator
                while let bucket = buckets.nextObject() as? MXHistogramBucket<UnitDuration> {
                    hangs += bucket.bucketCount
                    hangSeconds += Double(bucket.bucketCount) * bucket.bucketStart.converted(to: .seconds).value
                }
            }
            var entry = PhonePerfMetricKit(fromUTC: PhonePerfReport.utc(payload.timeStampBegin), toUTC: PhonePerfReport.utc(payload.timeStampEnd),
                                           scrollHitchMsPerSecond: payload.animationMetrics?.scrollHitchTimeRatio.value,
                                           hangs: hangs, hangSeconds: hangSeconds, hangStacks: nil)
            func seconds(_ time: Measurement<UnitDuration>?) -> Double? { time?.converted(to: .seconds).value }
            entry.foregroundSeconds = seconds(payload.applicationTimeMetrics?.cumulativeForegroundTime)
            entry.backgroundSeconds = seconds(payload.applicationTimeMetrics?.cumulativeBackgroundTime)
            entry.backgroundLocationSeconds = seconds(payload.applicationTimeMetrics?.cumulativeBackgroundLocationTime)
            entry.cpuSeconds = seconds(payload.cpuMetrics?.cumulativeCPUTime)
            if let location = payload.locationActivityMetrics {
                entry.locationNavigationSeconds = seconds(location.cumulativeBestAccuracyForNavigationTime)
                entry.locationBestSeconds = seconds(location.cumulativeBestAccuracyTime)
                entry.location10mSeconds = seconds(location.cumulativeNearestTenMetersAccuracyTime)
                entry.location100mSeconds = seconds(location.cumulativeHundredMetersAccuracyTime)
                entry.location1kmSeconds = seconds(location.cumulativeKilometerAccuracyTime)
                entry.location3kmSeconds = seconds(location.cumulativeThreeKilometersAccuracyTime)
            }
            return entry
        }
        Task { @MainActor in PhonePerfMeter.shared.received(entries) }
    }

    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let entries = payloads.compactMap { payload -> PhonePerfMetricKit? in
            let stacks = (payload.hangDiagnostics ?? []).compactMap { hang -> PhonePerfMetricKit.HangStack? in
                let tree = String(decoding: hang.callStackTree.jsonRepresentation(), as: UTF8.self)
                guard tree.count <= 24_000 else { return nil }
                return .init(ms: hang.hangDuration.converted(to: .milliseconds).value, tree: tree)
            }
            let cpuExceptions = payload.cpuExceptionDiagnostics?.count ?? 0
            guard !stacks.isEmpty || cpuExceptions > 0 else { return nil }
            var entry = PhonePerfMetricKit(fromUTC: PhonePerfReport.utc(payload.timeStampBegin), toUTC: PhonePerfReport.utc(payload.timeStampEnd),
                                           scrollHitchMsPerSecond: nil, hangs: stacks.isEmpty ? nil : stacks.count, hangSeconds: nil,
                                           hangStacks: stacks.isEmpty ? nil : Array(stacks.prefix(2)))
            entry.cpuExceptions = cpuExceptions > 0 ? cpuExceptions : nil
            return entry
        }
        guard !entries.isEmpty else { return }
        Task { @MainActor in PhonePerfMeter.shared.received(entries) }
    }
}

/// Settings → Developers → Smoothness reports: what the meter has seen and whether it has been sent.
struct PhonePerfView: View {
    @ObservedObject private var meter = PhonePerfMeter.shared

    var body: some View {
        let _ = PhonePerf.body("PhonePerfView")
        List {
            checks
            Section {
                if !meter.uploadsConfigured {
                    Label("This build has no report key, so reports stay on this phone.", systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.orange)
                }
                LabeledContent("Waiting to send", value: "\(meter.pendingCount)")
                LabeledContent("Last sent", value: meter.lastSentAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "not yet")
                if let result = meter.lastResult {
                    Text(result).font(.footnote).foregroundStyle(Color.secondary)
                }
                Button(meter.sending ? "Sending…" : "Send now") { meter.sendNow() }.buttonStyle(.bordered)
                    .disabled(meter.sending || !meter.uploadsConfigured)
                    .accessibilityIdentifier("perf-send-now")
            } header: { Text("Reports") } footer: {
                Text("Sent by themselves when you leave the app (at most every 30 minutes). Without internet they wait and go later.")
            }
            location
            pages("Since the last report", meter.current, empty: "Nothing measured yet. Scroll a page and come back.")
            if !meter.lastReport.isEmpty { pages("Last report", meter.lastReport, empty: "") }
            Section("What is measured") {
                Text("Only while a page scrolls: how late each frame is, which views recomputed and what work ran. Location: when updates start and stop, how many fixes arrive, how accurate they are and what goes to the radio. Page names and numbers only; no messages, node names or numbers, positions or anything typed. They go to Karl's own server, never to Meshtastic.")
                    .font(.footnote).foregroundStyle(Color.secondary)
            }
        }
        .perfScroll("smoothness")
        .navigationTitle("Smoothness reports").navigationBarTitleDisplayMode(.inline)
        .onAppear { meter.refresh() }
        .task { await meter.refreshServerStatus(force: true) }
    }

    /// The server's flag and the daily check: when it last read the reports, and what waits.
    @ViewBuilder private var checks: some View {
        Section {
            if let status = meter.serverStatus {
                Text("\(status.flag.uppercased()): \(status.headline)").font(.subheadline.weight(.semibold))
                    .foregroundStyle(status.flag == "look" ? Color.red : status.flag == "watch" ? Color.orange : Color.primary)
                LabeledContent("Last checked", value: PhonePerfServerStatus.short(status.lastCheckedUTC) ?? "not yet")
                LabeledContent("Waiting for a check", value: "\(status.unchecked)")
                if status.overdue {
                    Label("Reports have waited over a day and a half: nobody has read them. Ask Claude to read them (crew_usage.py perf --app meshtastic).",
                          systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.orange)
                }
            } else {
                Text(meter.uploadsConfigured ? "Not read from the server yet." : "This build cannot reach the server.")
                    .font(.footnote).foregroundStyle(Color.secondary)
            }
        } header: { Text("Checks") } footer: {
            Text("Claude reads these reports and works out which views to fix.")
        }
    }

    /// Location since the last report, as the next report will carry it.
    @ViewBuilder private var location: some View {
        if let loc = meter.locationNow {
            Section {
                LabeledContent("Updates on", value: "\(PhonePerfLocationLog.span(loc.locationForegroundSeconds)) in the app, \(PhonePerfLocationLog.span(loc.locationBackgroundSeconds)) in the background")
                LabeledContent("Fixes", value: "\(loc.fixes), \(loc.kept) kept")
                if !loc.dropped.isEmpty {
                    LabeledContent("Thrown away", value: loc.dropped.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
                }
                if !loc.sends.isEmpty {
                    LabeledContent("Share Location", value: loc.sends.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
                }
                if let last = loc.events.last {
                    LabeledContent("Last", value: [last.e, last.d].compactMap { $0 }.joined(separator: ": "))
                }
            } header: { Text("Location since the last report") } footer: {
                Text("Counts only, never the positions. Kept on this phone until a report takes them, even if the app is closed.")
            }
        }
    }

    @ViewBuilder private func pages(_ title: String, _ pages: [PhonePerfPage], empty: String) -> some View {
        Section {
            if pages.isEmpty {
                Text(empty).font(.footnote).foregroundStyle(Color.secondary)
            }
            ForEach(pages.sorted { $0.msPerSecond > $1.msPerSecond }, id: \.page) { page in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(page.page).font(.subheadline.weight(.semibold))
                        Text("\(Int(page.scrollSeconds.rounded())) s scrolled · \(page.hitches) hitches · worst \(Int(page.worstMs.rounded())) ms")
                            .font(.caption).foregroundStyle(Color.secondary)
                    }
                    Spacer()
                    Text(String(format: "%.1f ms/s", page.msPerSecond)).font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundStyle(page.msPerSecond >= 10 ? Color.red : page.msPerSecond >= 5 ? Color.orange : Color.green)
                }
            }
        } header: { Text(title) } footer: {
            if !pages.isEmpty { Text("Hitch time per second of scrolling: under 5 smooth, 5–10 noticeable, over 10 rough.") }
        }
    }
}
