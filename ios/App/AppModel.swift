import ActivityKit
import BackgroundTasks
import CryptoKit
import Foundation
import SwiftUI
import UIKit
import UserNotifications

struct SessionInfo: Identifiable, Equatable {
    let id: String
    var project: String
    var phase: AgentPhase
    var detail: String
    var prompt: String
    var startedAt: Date
    var updatedAt: Date
    /// "Done" was shown long enough and has been cleared from the island.
    var dismissed = false
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()
    static let refreshTaskId = "com.agentisland.refresh"

    @Published var pairing: Pairing? = Pairing.load()
    @Published var openClaudeOnTap: Bool = UserDefaults.standard.object(forKey: "openClaudeOnTap") as? Bool ?? true {
        didSet { UserDefaults.standard.set(openClaudeOnTap, forKey: "openClaudeOnTap") }
    }
    @Published var connection = "Not connected"
    @Published var sessions: [String: SessionInfo] = [:]
    @Published var activityStatus = "Not started"
    @Published var log: [String] = []
    @Published var keepAliveEnabled: Bool = UserDefaults.standard.object(forKey: "keepAlive") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(keepAliveEnabled, forKey: "keepAlive")
            keepAliveEnabled ? KeepAlive.shared.start() : KeepAlive.shared.stop()
            refreshKeepAliveStatus()
        }
    }
    @Published var locationKeepAliveEnabled: Bool = UserDefaults.standard.object(forKey: "locationKeepAlive") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(locationKeepAliveEnabled, forKey: "locationKeepAlive")
            locationKeepAliveEnabled ? LocationKeepAlive.shared.start() : LocationKeepAlive.shared.stop()
            refreshKeepAliveStatus()
        }
    }
    @Published var keepAliveStatus = ""
    /// End the Live Activity when nothing is running (so the island is truly empty) and start a
    /// new one when Claude starts working. Turned off automatically if iOS refuses to start one
    /// from the background on this phone.
    @Published var hideWhenIdle: Bool = UserDefaults.standard.object(forKey: "hideWhenIdle.v2") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(hideWhenIdle, forKey: "hideWhenIdle.v2")
            if hideWhenIdle { bgStartFailures = 0 }
            Task { await refreshActivity(alert: false, force: true) }
        }
    }

    func refreshKeepAliveStatus() {
        var parts: [String] = []
        if keepAliveEnabled {
            parts.append(KeepAlive.shared.isRunning ? "Audio ✓" : "Audio ✗ \(KeepAlive.shared.lastError ?? "")")
        }
        if locationKeepAliveEnabled {
            parts.append("Location: \(LocationKeepAlive.shared.statusText)")
        }
        keepAliveStatus = parts.isEmpty ? "Off" : parts.joined(separator: " · ")
    }

    private func startKeepAlives() {
        if keepAliveEnabled { KeepAlive.shared.start() }
        if locationKeepAliveEnabled { LocationKeepAlive.shared.start() }
        refreshKeepAliveStatus()
    }

    /// When the phone last received a status update from the PC (shown in the app).
    @Published var lastEventAt: Date?
    private var lastStreamActivity = Date()

    // Suspension detector: a heartbeat every 10 s; a big gap means iOS froze the app.
    private var heartbeatTask: Task<Void, Never>?
    private var lastBeat = Date()

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        lastBeat = Date()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10 * 1_000_000_000)
                guard let self else { return }
                let now = Date()
                let gap = now.timeIntervalSince(self.lastBeat)
                if gap > 40 {
                    let f = DateFormatter()
                    f.dateFormat = "HH:mm:ss"
                    self.addLog("⚠︎ iOS suspended the app for \(Int(gap)) s (from \(f.string(from: self.lastBeat)))")
                }
                self.lastBeat = now
                // Watchdog: ntfy sends a keepalive every ~45 s. Silence for 100 s means the
                // connection died quietly (common on Wi-Fi while locked) — reconnect now.
                if self.pairing != nil, self.connection == "Connected",
                   now.timeIntervalSince(self.lastStreamActivity) > 100 {
                    self.addLog("Connection went quiet — reconnecting")
                    self.restartStream()
                }
            }
        }
    }

    /// How long "Done" stays in the island once the phone is unlocked.
    private let doneDisplaySeconds: UInt64 = 5

    private var streamTask: Task<Void, Never>?
    private var doneTimer: Task<Void, Never>?
    private var waitingForUnlock = false
    private var doneKey: Date?
    private var hub: Activity<AgentActivityAttributes>?
    private var lastShown: AgentActivityAttributes.ContentState?
    private var maintenanceTask: Task<Void, Never>?
    private var lastRestartNotice: Date?
    private var lastMessageId: String? {
        get { UserDefaults.standard.string(forKey: "lastMessageId") }
        set { UserDefaults.standard.set(newValue, forKey: "lastMessageId") }
    }
    /// When the current hub Live Activity was started (iOS ends them after ~8 h).
    private var hubStartedAt: Date? {
        get { UserDefaults.standard.object(forKey: "hubStartedAt") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "hubStartedAt") }
    }

    private lazy var urlSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 120 // ntfy sends a keepalive every ~45 s
        cfg.timeoutIntervalForResource = 60 * 60 * 24 * 7
        cfg.waitsForConnectivity = true
        return URLSession(configuration: cfg)
    }()

    var sortedSessions: [SessionInfo] {
        sessions.values.sorted { $0.updatedAt > $1.updatedAt }
    }

    // MARK: lifecycle

    init() {
        LockMonitor.shared.onChange = { [weak self] locked in
            Task { @MainActor in self?.lockChanged(locked) }
        }
        LockMonitor.shared.start()
        startMaintenance()
        startHeartbeat()
    }

    func didBecomeActive() {
        lockChanged(false)
        startKeepAlives()
        ensureHubActivity()
        startStreamIfNeeded()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func didEnterBackground() {
        startKeepAlives()
        AppModel.scheduleBackgroundRefresh()
        addLog("Went to background — \(keepAliveStatus)")
    }

    /// Tapping the Live Activity lands here; hand off to the Claude app.
    func openClaude() {
        guard openClaudeOnTap else { return }
        let app = UIApplication.shared
        guard let scheme = URL(string: "claude://"), let web = URL(string: "https://claude.ai/code") else { return }
        app.open(scheme, options: [:]) { ok in
            // No custom scheme? The claude.ai universal link opens the Claude app if it's installed.
            if !ok { app.open(web, options: [:], completionHandler: nil) }
        }
    }

    // MARK: staying live without opening the app

    /// Every 2 minutes while running: keep audio alive, keep the stream connected,
    /// and keep a Live Activity running (replacing it before iOS's ~8 h limit).
    private func startMaintenance() {
        maintenanceTask?.cancel()
        maintenanceTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 120 * 1_000_000_000)
                guard let self else { return }
                if self.keepAliveEnabled, !KeepAlive.shared.isRunning { KeepAlive.shared.start() }
                self.refreshKeepAliveStatus()
                self.startStreamIfNeeded()
                await self.rotateHubIfOld()
                if self.liveActivities().isEmpty { _ = self.ensureHubActivity() }
            }
        }
    }

    /// Background App Refresh: if iOS suspended us, catch up on missed events and restart everything.
    func backgroundCatchUp() async {
        addLog("Background refresh woke the app")
        startKeepAlives()
        startStreamIfNeeded()
        guard let p = pairing, let key = p.symmetricKey,
              var comps = URLComponents(string: "\(p.server)/\(p.topic)/json") else { return }
        comps.queryItems = [
            URLQueryItem(name: "poll", value: "1"),
            URLQueryItem(name: "since", value: lastMessageId ?? "20m"),
        ]
        guard let url = comps.url,
              let result = try? await URLSession.shared.data(from: url) else { return }
        for line in String(decoding: result.0, as: UTF8.self).split(separator: "\n") {
            handleLine(String(line), key: key)
        }
        if liveActivities().isEmpty { _ = ensureHubActivity() }
        await refreshActivity(alert: false)
    }

    static func scheduleBackgroundRefresh() {
        let req = BGAppRefreshTaskRequest(identifier: refreshTaskId)
        req.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(req)
    }

    private func notifyRestartNeeded() {
        if let last = lastRestartNotice, Date().timeIntervalSince(last) < 3600 { return }
        lastRestartNotice = Date()
        let content = UNMutableNotificationContent()
        content.title = "Agent Island paused"
        content.body = "iOS stopped the Live Activity. Tap to turn it back on."
        let req = UNNotificationRequest(identifier: "restart-needed", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    func pair(with link: String) -> Bool {
        guard let p = Pairing(link: link) else { return false }
        pairing = p
        Pairing.save(p)
        lastMessageId = nil
        restartStream()
        ensureHubActivity()
        addLog("Paired with topic \(p.topic.prefix(8))…")
        return true
    }

    func unpair() {
        streamTask?.cancel()
        streamTask = nil
        pairing = nil
        Pairing.save(nil)
        lastMessageId = nil
        connection = "Not connected"
        sessions = [:]
        Task { await refreshActivity(alert: false) }
    }

    // MARK: ntfy stream

    func restartStream() {
        streamTask?.cancel()
        streamTask = nil
        startStreamIfNeeded()
    }

    private func startStreamIfNeeded() {
        guard streamTask == nil, pairing != nil else { return }
        streamTask = Task { [weak self] in await self?.runStream() }
    }

    private func runStream() async {
        var backoff: UInt64 = 1
        while !Task.isCancelled {
            guard let p = pairing, let key = p.symmetricKey,
                  let url = p.streamURL(since: lastMessageId) else { return }
            connection = "Connecting…"
            do {
                let (bytes, response) = try await urlSession.bytes(from: url)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    throw URLError(.badServerResponse)
                }
                connection = "Connected"
                lastStreamActivity = Date()
                backoff = 1
                for try await line in bytes.lines {
                    if Task.isCancelled { return }
                    handleLine(line, key: key)
                }
            } catch {
                if Task.isCancelled { return }
                addLog("Connection dropped: \(error.localizedDescription)")
            }
            connection = "Reconnecting…"
            try? await Task.sleep(nanoseconds: backoff * 1_000_000_000)
            backoff = min(backoff * 2, 30)
        }
    }

    private func handleLine(_ line: String, key: SymmetricKey) {
        lastStreamActivity = Date() // any line, including ntfy's 45 s keepalives
        guard let data = line.data(using: .utf8),
              let msg = try? JSONDecoder().decode(NtfyMessage.self, from: data),
              msg.event == "message", let body = msg.message else { return }
        lastMessageId = msg.id
        guard let event = AgentEvent.decrypt(body, key: key) else {
            addLog("Ignored a message that couldn't be decrypted")
            return
        }
        // Replayed history after a reconnect: skip anything stale.
        if Date().timeIntervalSince(event.date) > 20 * 60 { return }
        apply(event)
    }

    // MARK: session state

    func apply(_ e: AgentEvent) {
        lastEventAt = Date()
        let now = e.date
        var s = sessions[e.sid] ?? SessionInfo(
            id: e.sid, project: e.project ?? "Claude Code", phase: .idle,
            detail: "", prompt: "", startedAt: now, updatedAt: now
        )
        if let p = e.project, !p.isEmpty { s.project = p }

        switch e.ev {
        case "working":
            s.phase = .working
            s.startedAt = now
            s.detail = e.detail ?? "Thinking…"
            s.prompt = e.prompt ?? ""
        case "tool":
            if s.phase != .working { s.phase = .working; s.startedAt = now }
            s.detail = e.detail ?? s.detail
        case "attention":
            s.phase = .attention
            s.detail = e.detail ?? "Needs you"
        case "done":
            s.phase = .done
            s.detail = "Done"
            s.dismissed = false
        case "end":
            sessions[e.sid] = nil
            addLog("\(s.project): session ended")
            Task { await refreshActivity(alert: false) }
            return
        default:
            return
        }
        s.updatedAt = now
        sessions[e.sid] = s
        addLog("\(s.project): \(s.phase.label)\(s.detail.isEmpty || s.detail == "Done" ? "" : " · \(s.detail)")")
        Task { await refreshActivity(alert: true) }
    }

    /// The single state the Dynamic Island shows: who needs you > who's working > who just finished.
    private func currentState() -> AgentActivityAttributes.ContentState {
        let now = Date()
        // forget sessions nobody has touched for 12 h
        sessions = sessions.filter { now.timeIntervalSince($0.value.updatedAt) < 12 * 3600 }
        let all = Array(sessions.values)
        let working = all.filter { $0.phase == .working }
        let pick: SessionInfo? =
            all.filter { $0.phase == .attention }.max(by: { $0.updatedAt < $1.updatedAt })
            ?? working.max(by: { $0.updatedAt < $1.updatedAt })
            ?? all.filter { $0.phase == .done && !$0.dismissed }
                .max(by: { $0.updatedAt < $1.updatedAt })

        guard let s = pick else { return .idle(sessionCount: all.count) }
        return .init(
            phase: s.phase, project: s.project, detail: s.detail, prompt: s.prompt,
            startedAt: s.startedAt, updatedAt: s.updatedAt,
            workingCount: working.count, sessionCount: all.count
        )
    }

    // MARK: Live Activity

    private func liveActivities() -> [Activity<AgentActivityAttributes>] {
        Activity<AgentActivityAttributes>.activities.filter {
            $0.activityState == .active || $0.activityState == .stale
        }
    }

    /// Makes sure exactly one hub Live Activity is running. Returns false if none could be started.
    @discardableResult
    func ensureHubActivity() -> Bool {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            activityStatus = "Live Activities are off — enable them in Settings › Agent Island"
            return false
        }
        let live = liveActivities()
        if let keep = live.first(where: { $0.id == hub?.id }) ?? live.first {
            hub = keep
            for extra in live where extra.id != keep.id {
                Task { await extra.end(nil, dismissalPolicy: .immediate) }
            }
            activityStatus = "Running"
            if hubStartedAt == nil { hubStartedAt = Date() }
            Task { await refreshActivity(alert: false, force: true) }
            return true
        }
        if hideWhenIdle, currentState().phase == .idle {
            activityStatus = "Hidden until Claude works"
            return true
        }
        return startNewHub()
    }

    /// iOS normally only allows this in the foreground; we also try from the background
    /// (the app is kept alive), and fall back to a notification asking for one tap.
    private func startNewHub() -> Bool {
        let state = currentState()
        do {
            hub = try Activity.request(
                attributes: AgentActivityAttributes(title: "Claude Code"),
                content: ActivityContent(state: state, staleDate: nil),
                pushType: nil
            )
            lastShown = state
            hubStartedAt = Date()
            activityStatus = "Running"
            let bg = UIApplication.shared.applicationState != .active
            addLog(bg ? "Live Activity started from background ✓" : "Live Activity started")
            bgStartFailures = 0
            retryTask?.cancel()
            retryTask = nil
            return true
        } catch {
            activityStatus = "Stopped — retrying…"
            addLog("Couldn't start Live Activity: \(String(describing: error))")
            if UIApplication.shared.applicationState != .active {
                bgStartFailures += 1
                if hideWhenIdle, bgStartFailures >= maxBackgroundFailures {
                    // Several background starts in a row failed: this phone (right now) won't
                    // allow them, so keep one running permanently instead of hiding it.
                    hideWhenIdle = false
                    addLog("Background starts keep failing — keeping the Live Activity always on (turn \"Hide the island when idle\" back on to retry)")
                    notifyRestartNeeded()
                } else {
                    scheduleStartRetry()
                }
            }
            return false
        }
    }

    // Background start retries: a single failure is often transient (e.g. the phone was
    // mid-transition), so retry a few times before giving up on hiding.
    private let maxBackgroundFailures = 4
    private var retryTask: Task<Void, Never>?
    private var bgStartFailures: Int {
        get { UserDefaults.standard.integer(forKey: "bgStartFailures") }
        set { UserDefaults.standard.set(newValue, forKey: "bgStartFailures") }
    }

    private func scheduleStartRetry() {
        guard retryTask == nil else { return }
        let delays: [UInt64] = [3, 10, 30]
        let delay = delays[min(max(bgStartFailures - 1, 0), delays.count - 1)]
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.retryTask = nil
            await self.refreshActivity(alert: false, force: true)
        }
    }

    /// Replace the hub before iOS's ~8 h cutoff — preferably while nothing is running.
    private func rotateHubIfOld() async {
        guard let old = hub, let started = hubStartedAt else { return }
        let age = Date().timeIntervalSince(started)
        guard age > 7 * 3600, currentState().phase == .idle || age > 7.75 * 3600 else { return }
        if startNewHub() {
            await old.end(nil, dismissalPolicy: .immediate)
            addLog("Live Activity renewed")
        }
    }

    func restartHubActivity() async {
        for a in Activity<AgentActivityAttributes>.activities {
            await a.end(nil, dismissalPolicy: .immediate)
        }
        hub = nil
        ensureHubActivity()
    }

    private func refreshActivity(alert: Bool, force: Bool = false) async {
        let state = currentState()
        updateDoneTimer(for: state)
        if hideWhenIdle, state.phase == .idle {
            // Nothing running: end the Live Activity so the Dynamic Island is truly empty.
            let live = liveActivities()
            for a in live {
                await a.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .immediate)
            }
            if !live.isEmpty { addLog("Island cleared") }
            hub = nil
            lastShown = nil
            activityStatus = "Hidden until Claude works"
            return
        }
        if hub == nil || !(hub!.activityState == .active || hub!.activityState == .stale) {
            // iOS ended it (8 h limit, user swiped it away…) — try to bring it back right away.
            hub = nil
            guard ensureHubActivity() else { return }
        }
        guard let hub else { return }
        if !force, let last = lastShown, last == state { return }

        var alertConfig: AlertConfiguration?
        let phaseChanged = lastShown?.phase != state.phase || lastShown?.project != state.project
        // Only "Needs you" pops the island open; "Done" just switches to ✓ quietly.
        if alert, phaseChanged, state.phase == .attention {
            let title = state.phase == .attention ? "\(state.project) needs you" : "\(state.project) is done"
            alertConfig = AlertConfiguration(
                title: "\(title)",
                body: "\(state.detail)",
                sound: .default
            )
        }
        lastShown = state
        await hub.update(ActivityContent(state: state, staleDate: nil), alertConfiguration: alertConfig)
    }

    // MARK: "Done" timing
    //
    // Unlocked: "Done" stays 5 s, then the island clears.
    // Locked:   "Done" stays until the phone is unlocked, then 5 s more.
    // Locking again before the 5 s are up pauses it until the next unlock.

    private func updateDoneTimer(for state: AgentActivityAttributes.ContentState) {
        guard state.phase == .done else {
            doneTimer?.cancel()
            doneTimer = nil
            waitingForUnlock = false
            doneKey = nil
            return
        }
        // Same "Done" we're already handling — leave its timer alone.
        if doneKey == state.updatedAt, doneTimer != nil || waitingForUnlock { return }
        doneKey = state.updatedAt
        doneTimer?.cancel()
        doneTimer = nil
        if LockMonitor.shared.isLocked {
            waitingForUnlock = true
        } else {
            startDoneTimer()
        }
    }

    private func startDoneTimer() {
        waitingForUnlock = false
        doneTimer?.cancel()
        doneTimer = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: self.doneDisplaySeconds * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self.doneTimer = nil
            self.doneKey = nil
            for (id, s) in self.sessions where s.phase == .done {
                self.sessions[id]?.dismissed = true
            }
            await self.refreshActivity(alert: false)
        }
    }

    private func lockChanged(_ locked: Bool) {
        if locked {
            // Phone locked before the 5 s ran out: keep "Done" until the next unlock.
            if doneTimer != nil {
                doneTimer?.cancel()
                doneTimer = nil
                waitingForUnlock = true
            }
        } else if waitingForUnlock {
            startDoneTimer()
        }
    }

    // MARK: test & log

    func runLocalTest() {
        let sid = "local-test"
        let base = Date().timeIntervalSince1970 * 1000
        apply(AgentEvent(v: 1, sid: sid, ev: "working", project: "local-test", detail: "Thinking…", prompt: "Test from the app", ts: base))
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            apply(AgentEvent(v: 1, sid: sid, ev: "tool", project: "local-test", detail: "Bash: swift build", prompt: nil, ts: base + 4000))
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            apply(AgentEvent(v: 1, sid: sid, ev: "done", project: "local-test", detail: nil, prompt: nil, ts: base + 8000))
        }
    }

    private func addLog(_ s: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        log.insert("\(f.string(from: Date()))  \(s)", at: 0)
        if log.count > 40 { log.removeLast(log.count - 40) }
    }
}
