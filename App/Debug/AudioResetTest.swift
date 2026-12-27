#if DEBUG && os(iOS)
import AVFoundation

/// UI tests with the fake recorder: passes on "the audio system restarted" when the test sends it, as iOS would.
enum AudioResetTest {
    /// Listens once per launch.
    static let listen: Void = {
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
            }
        }, "com.nairsh.margin.test.audioReset" as CFString, nil, .deliverImmediately)
    }()
}
#endif
