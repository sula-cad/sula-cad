import AVFoundation

/// Голосовые заметки: запись в файл приложения и прослушивание.
final class Voice {
    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?

    func record(to url: URL, done: @escaping (Bool) -> Void) {
        AVAudioSession.sharedInstance().requestRecordPermission { allowed in
            DispatchQueue.main.async {
                done(allowed && self.begin(url))
            }
        }
    }

    private func begin(_ url: URL) -> Bool {
        player?.stop()
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 1
        ]
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
            let r = try AVAudioRecorder(url: url, settings: settings)
            guard r.record() else { return false }
            recorder = r
            return true
        } catch {
            return false
        }
    }

    func stop() -> Bool {
        guard let r = recorder else { return false }
        r.stop()
        recorder = nil
        return true
    }

    func play(_ url: URL) -> Bool {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            let p = try AVAudioPlayer(contentsOf: url)
            player = p
            return p.play()
        } catch {
            return false
        }
    }
}
