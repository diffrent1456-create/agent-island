import ActivityKit
import CryptoKit
import Foundation
import SwiftUI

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
    @Published var pairing: Pairing? = Pairing.load()
    @Published var connection = "Not connected"
    @Published var sessions: [String: SessionInfo] = [:]
    @Published var activityStatus = "Not started"
    @Published var log: [String] = []
    @Published var keepAliveEnabled: Bool = UserDefaults.standard.object(forKey: "keepAlive") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(keepAliveEnabled, forKey: "keepAlive")
            keepAliveEnabled ? KeepAlive.shared.start() : KeepAlive.shared.stop()
        }
    }

    /// How long "Done" stays in the island once the phone is unlocked.
    private let doneDisplaySeconds: UInt64 = 15

    private var streamTask: Task<Void, Never>?
    private var doneTimer: Task<Void, Never>?
    private var waitingForUnlock = false
    private var doneKey: Date?
    private var hub: Activity<AgentActivityAttributes>?
    private var lastShown: AgentActivityAttributes.ContentState?
    private var lastMessageId: String? {
        get { UserDefaults.standard.string(forKey: "lastMessageId") }
        set { UserDefaults.standard.set(newValue, forKey: "lastMessageId") }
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
    }

    func didBecomeActive() {
        lockChanged(false)
        if keepAliveEnabled { KeepAlive.shared.start() }
        ensureHubActivity()
        startStreamIfNeeded()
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

    func ensureHubActivity() {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            activityStatus = "Live Activities are off — enable them in Settings › Agent Island"
            return
        }
        let existing = Activity<AgentActivityAttributes>.activities
        let live = existing.filter { $0.activityState == .active || $0.activityState == .stale }
        if let keep = live.first {
            hub = keep
            for extra in live.dropFirst() { Task { await extra.end(nil, dismissalPolicy: .immediate) } }
            activityStatus = "Running"
            Task { await refreshActivity(alert: false, force: true) }
            return
        }
        // Starting requires the app to be in the foreground (iOS rule) — this runs on open.
        do {
            let state = currentState()
            hub = try Activity.request(
                attributes: AgentActivityAttributes(title: "Claude Code"),
                content: ActivityContent(state: state, staleDate: nil),
                pushType: nil
            )
            lastShown = state
            activityStatus = "Running"
            addLog("Live Activity started")
        } catch {
            activityStatus = "Couldn't start: \(error.localizedDescription)"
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
        guard let hub, hub.activityState == .active || hub.activityState == .stale else {
            activityStatus = "Stopped — open the app to restart it"
            return
        }
        if !force, let last = lastShown, last == state { return }

        var alertConfig: AlertConfiguration?
        let phaseChanged = lastShown?.phase != state.phase || lastShown?.project != state.project
        if alert, phaseChanged, state.phase == .attention || state.phase == .done {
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
    // Unlocked: "Done" stays 15 s, then the island clears.
    // Locked:   "Done" stays until the phone is unlocked, then 15 s more.
    // Locking again before the 15 s are up pauses it until the next unlock.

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
            // Phone locked before the 15 s ran out: keep "Done" until the next unlock.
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
