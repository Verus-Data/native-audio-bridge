import AVFoundation

public final class AudioFeedbackPlayer {
    private let queue = DispatchQueue(label: "com.nativeaudiobridge.feedback")
    private var enabled: Bool

    public init(enabled: Bool = true) {
        self.enabled = enabled
    }

    public func setEnabled(_ enabled: Bool) {
        queue.sync { self.enabled = enabled }
    }

    public func playHotWordBeep() {
        queue.async { [weak self] in
            guard let self = self, self.enabled else { return }
            self.playTone(frequency: 800, durationMs: 150)
        }
    }

    public func playDispatchTone() {
        queue.async { [weak self] in
            guard let self = self, self.enabled else { return }
            self.playTone(frequency: 600, durationMs: 100)
        }
    }

    private func playTone(frequency: Double, durationMs: Int) {
        let sampleRate: Double = 44100
        let totalSamples = Int(sampleRate * Double(durationMs) / 1000.0)

        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(totalSamples))
        else { return }

        buffer.frameLength = AVAudioFrameCount(totalSamples)

        let data = buffer.floatChannelData![0]
        let twoPi: Double = 2 * .pi
        let fadeSamples = min(totalSamples / 10, 100)

        for i in 0..<totalSamples {
            var amplitude: Float = 0.5
            if i < fadeSamples {
                amplitude *= Float(i) / Float(fadeSamples)
            }
            if i >= totalSamples - fadeSamples {
                amplitude *= Float(totalSamples - i) / Float(fadeSamples)
            }
            data[i] = amplitude * Float(sin(twoPi * frequency * Double(i) / sampleRate))
        }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("audio_bridge_beep_\(UUID().uuidString).wav")

        do {
            let wavFile = try AVAudioFile(forWriting: tempURL, settings: format.settings)
            try wavFile.write(from: buffer)

            DispatchQueue.main.async {
                do {
                    let player = try AVAudioPlayer(contentsOf: tempURL)
                    player.volume = 0.5
                    player.play()
                    DispatchQueue.global().asyncAfter(deadline: .now() + Double(durationMs + 500) / 1000.0) {
                        try? FileManager.default.removeItem(at: tempURL)
                    }
                } catch {
                    try? FileManager.default.removeItem(at: tempURL)
                }
            }
        } catch {
            // Silently fail — audio feedback is non-critical
        }
    }
}