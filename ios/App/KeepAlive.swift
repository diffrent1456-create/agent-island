import AVFoundation
import CoreLocation
import Foundation

/// Keeps the app running in the background by looping silent audio, so the
/// ntfy connection stays open and the Live Activity can be updated without push.
/// (Fine for a sideloaded personal app; the App Store would reject it.)
final class KeepAlive {
    static let shared = KeepAlive()

    private var player: AVAudioPlayer?
    private var observers: [NSObjectProtocol] = []
    private(set) var lastError: String?

    var isRunning: Bool { player?.isPlaying ?? false }

    func start() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            lastError = "Audio session: \(error.localizedDescription)"
        }
        if player == nil {
            do {
                let p = try AVAudioPlayer(data: Self.silentWAV(), fileTypeHint: AVFileType.wav.rawValue)
                p.numberOfLoops = -1
                // The samples are all zero, so this is inaudible. A muted (volume 0) player can be
                // treated by iOS as "not playing" and the app gets suspended — so keep volume at 1.
                p.volume = 1
                p.prepareToPlay()
                player = p
            } catch {
                lastError = "Audio player: \(error.localizedDescription)"
            }
        }
        if let player, !player.isPlaying {
            if player.play() { lastError = nil } else { lastError = "Audio player refused to play" }
        }
        addObserversOnce()
    }

    func stop() {
        player?.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    private func addObserversOnce() {
        guard observers.isEmpty else { return }
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
            self?.start()
        })
        observers.append(nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            // The system audio daemon restarted: old players are dead, build a new one.
            self?.player = nil
            self?.start()
        })
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            // Headphones unplugged etc. can pause playback.
            if self?.isRunning == false { self?.start() }
        })
    }

    /// 1 second of 8 kHz mono 16-bit silence as an in-memory WAV file.
    private static func silentWAV() -> Data {
        let sampleRate = 8000
        let dataSize = sampleRate * 2
        var d = Data()
        func ascii(_ s: String) { d.append(contentsOf: Array(s.utf8)) }
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        ascii("RIFF"); u32(36 + dataSize); ascii("WAVE")
        ascii("fmt "); u32(16); u16(1); u16(1); u32(sampleRate); u32(sampleRate * 2); u16(2); u16(16)
        ascii("data"); u32(dataSize)
        d.append(Data(count: dataSize))
        return d
    }
}

/// Backup keep-alive: low-accuracy (3 km) background location updates. iOS keeps apps that
/// receive background location running, which is far more reliable than audio alone.
/// Uses very little battery at this accuracy; the location itself is never used or stored.
final class LocationKeepAlive: NSObject, CLLocationManagerDelegate {
    static let shared = LocationKeepAlive()

    private let manager = CLLocationManager()
    private var wanted = false
    /// iOS 17's official "keep my background location session alive" object.
    private var backgroundSession: CLBackgroundActivitySession?

    var statusText: String {
        switch manager.authorizationStatus {
        case .authorizedAlways: return "Always (best)"
        case .authorizedWhenInUse: return "Off — set Location to Always in Settings"
        case .denied, .restricted: return "Denied — allow in Settings"
        case .notDetermined: return "Not asked yet"
        @unknown default: return "Unknown"
        }
    }

    func start() {
        wanted = true
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.distanceFilter = CLLocationDistanceMax
        manager.pausesLocationUpdatesAutomatically = false
        manager.activityType = .other
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestAlwaysAuthorization()
        case .authorizedWhenInUse:
            // With only "While Using", iOS shows a blue location pill in the Dynamic Island
            // whenever we run in the background — so don't use location until it's "Always".
            manager.requestAlwaysAuthorization()
            halt()
        case .authorizedAlways:
            begin()
        default:
            halt()
        }
    }

    private func halt() {
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
    }

    func stop() {
        wanted = false
        manager.stopUpdatingLocation()
        backgroundSession?.invalidate()
        backgroundSession = nil
    }

    private func begin() {
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = false
        manager.startUpdatingLocation()
        // Note: no CLBackgroundActivitySession — it forces a blue location pill into the
        // Dynamic Island. With "Always" permission the classic approach runs without it.
        backgroundSession?.invalidate()
        backgroundSession = nil
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard wanted else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways: begin()
        default: halt() // "While Using" would pin a blue pill in the island
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {}
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
