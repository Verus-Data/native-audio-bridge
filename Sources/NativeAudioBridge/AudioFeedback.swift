import AVFoundation
import Foundation

public final class AudioFeedback {
    private static let feedbackQueue = DispatchQueue(label: "com.nativeaudiobridge.audiofeedback", qos: .userInitiated)
    private static let engine = AVAudioEngine()
    private static let playerNode = AVAudioPlayerNode()
    private static var isInitialized = false
    private static let initLock = NSLock()

    private static func initialize() {
        initLock.lock()
        defer { initLock.unlock() }
        guard !isInitialized else { return }
        engine.attach(playerNode)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        engine.connect(playerNode, to: engine.mainMixerNode, format: format)
        isInitialized = true
    }

    private static func startEngine() {
        if !engine.isRunning {
            try? engine.start()
        }
    }

    private static func generateSineBuffer(frequency: Double, duration: TimeInterval, sampleRate: Double = 44100) -> AVAudioPCMBuffer {
        let frameCount = AVAudioFrameCount(duration * sampleRate)
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
        buffer.frameLength = frameCount

        let channelData = buffer.floatChannelData![0]
        let phaseIncrement = 2.0 * Double.pi * frequency / sampleRate
        var phase: Double = 0

        for i in 0..<Int(frameCount) {
            channelData[i] = Float(sin(phase))
            phase += phaseIncrement
            if phase >= 2.0 * Double.pi {
                phase -= 2.0 * Double.pi
            }
        }

        return buffer
    }

    private static func scheduleAndPlay(buffers: [AVAudioPCMBuffer]) {
        initialize()
        startEngine()
        playerNode.stop()
        for buffer in buffers {
            playerNode.scheduleBuffer(buffer, at: nil, options: [])
        }
        playerNode.play()
    }

    public static func playHotWordDetected() {
        let buffer1 = generateSineBuffer(frequency: 800, duration: 0.1)
        let buffer2 = generateSineBuffer(frequency: 1200, duration: 0.1)
        feedbackQueue.async {
            scheduleAndPlay(buffers: [buffer1, buffer2])
        }
    }

    public static func playCommandDispatched() {
        let buffer1 = generateSineBuffer(frequency: 1200, duration: 0.1)
        let buffer2 = generateSineBuffer(frequency: 800, duration: 0.1)
        feedbackQueue.async {
            scheduleAndPlay(buffers: [buffer1, buffer2])
        }
    }
}