import AVFoundation
import Foundation

/// Keeps the app running in the background by looping silent audio, so the
/// ntfy connection stays open and the Live Activity can be updated without push.
/// (Fine for a sideloaded personal app; the App Store would reject it.)
final class KeepAlive {
    static let shared = KeepAlive()

    private var player: AVAudioPlayer?
    private var observer: NSObjectProtocol?
    private var resetObserver: NSObjectProtocol?

    var isRunning: Bool { player?.isPlaying ?? false }

    func start() {
        guard !isRunning else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            if player == nil {
                let p = try AVAudioPlayer(data: Self.silentWAV())
                p.numberOfLoops = -1
                p.volume = 0
                player = p
            }
            player?.play()
        } catch {
            print("KeepAlive start failed: \(error)")
        }
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
            ) { [weak self] note in
                guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
                self?.player?.play()
            }
        }
        if resetObserver == nil {
            // The system audio daemon restarted: old players are dead, build a new one.
            resetObserver = NotificationCenter.default.addObserver(
                forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main
            ) { [weak self] _ in
                self?.player = nil
                self?.start()
            }
        }
    }

    func stop() {
        player?.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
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
