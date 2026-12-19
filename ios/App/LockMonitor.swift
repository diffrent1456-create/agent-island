import Foundation
import UIKit
import notify

/// Tracks whether the iPhone is locked, even while the app runs in the background.
///
/// Primary signal: SpringBoard's "com.apple.springboard.lockstate" Darwin notification
/// (state 1 = locked, 0 = unlocked). Backup: the protected-data notifications, which
/// fire when a passcode-protected device locks/unlocks. The app coming to the
/// foreground always counts as unlocked.
final class LockMonitor {
    static let shared = LockMonitor()

    private(set) var isLocked = false
    var onChange: ((Bool) -> Void)?

    private var token: Int32 = NOTIFY_TOKEN_INVALID
    private var started = false

    func start() {
        guard !started else { return }
        started = true

        let status = notify_register_dispatch("com.apple.springboard.lockstate", &token, DispatchQueue.main) { [weak self] t in
            var state: UInt64 = 0
            notify_get_state(t, &state)
            self?.set(locked: state != 0)
        }
        if status == NOTIFY_STATUS_OK {
            var state: UInt64 = 0
            notify_get_state(token, &state)
            isLocked = state != 0
        }

        let nc = NotificationCenter.default
        nc.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main) { [weak self] _ in
            self?.set(locked: true)
        }
        nc.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak self] _ in
            self?.set(locked: false)
        }
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.set(locked: false)
        }
    }

    private func set(locked: Bool) {
        guard locked != isLocked else { return }
        isLocked = locked
        onChange?(locked)
    }
}
