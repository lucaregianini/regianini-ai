import AVFoundation
import SwiftUI

/// Speaking a message. The sound then goes to your own PC (`writeDown` in ChatStore), where Whisper writes it down, and isn't kept.
@Observable
final class Dictation {
    static let languages = [("auto", "Any Language"), ("en", "English"), ("pt", "Português"), ("it", "Italiano"), ("es", "Español")]
    static let longest: TimeInterval = 175 // the server takes up to three minutes

    private(set) var isListening = false
    private(set) var levels = [CGFloat](repeating: 0, count: 48) // 0...1, the last few seconds
    private(set) var started = Date.now
    private(set) var problem: String?
    private(set) var needsPermission = false

    private var microphone: Microphone?
    private var work: Task<Void, Never>?

    private var sends = false
    var level: CGFloat { levels.last ?? 0 }

    /// `done` gets the recording, and whether to send it.
    func start(done: @escaping (Data, Bool) -> Void) {
        guard work == nil else { return }
        sends = false
        problem = nil
        needsPermission = false
        isDone = false
        work = Task {
            do {
                let recording = try await listen()
                try Task.checkCancellation()
                done(recording, sends)
            } catch is CancellationError {} catch let error as Problem { problem = error.text } catch { problem = error.localizedDescription }
            microphone?.stop()
            microphone = nil
            work = nil
            levels = levels.map { _ in 0 }
            isListening = false
        }
    }

    /// Done talking: now it's written down, and sent if you want.
    func stop(sending: Bool = false) {
        guard isListening else { return }
        sends = sending
        isDone = true
        microphone?.stop()
    }
    private var isDone = false

    /// Throws the recording away.
    func cancel() {
        guard !isDone else { return } // it's already on its way
        work?.cancel()
        microphone?.stop()
    }

    func clearProblem() { problem = nil }

    private struct Problem: Error { let text: String }

    private func listen() async throws -> Data {
        guard await Microphone.isAllowed() else {
            needsPermission = true
            throw Problem(text: "The microphone is off for \(Brand.name).")
        }
        try Task.checkCancellation()
        let microphone = Microphone()
        self.microphone = microphone
        let (loudness, meter) = AsyncStream.makeStream(of: Float.self, bufferingPolicy: .bufferingNewest(4))
        do { try microphone.start(meter: meter) } catch { throw Problem(text: "No microphone is available right now.") }
        started = .now
        isListening = true
        for await value in loudness {
            levels.removeFirst()
            levels.append(CGFloat(value))
            if Date.now.timeIntervalSince(started) > Self.longest { microphone.stop() }
        }
        return microphone.recording
    }
}

/// Records what Whisper wants: 16 kHz, one channel. The audio thread calls into this.
private nonisolated final class Microphone: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var samples = Data()
    private var meter: AsyncStream<Float>.Continuation?

    struct Unavailable: Error {}

    static func isAllowed() async -> Bool {
        if testFile != nil { return true }
        return await AVAudioApplication.requestRecordPermission()
    }

    /// -speech-file PATH plays a recording into the app instead of the microphone, for testing without a sound.
    static var testFile: AVAudioFile? {
        #if DEBUG
        UserDefaults.standard.string(forKey: "speech-file").flatMap { try? AVAudioFile(forReading: URL(filePath: $0)) }
        #else
        nil
        #endif
    }

    /// Everything so far, as a WAV file.
    var recording: Data {
        lock.withLock {
            func number<N: FixedWidthInteger>(_ n: N) -> Data { withUnsafeBytes(of: n.littleEndian) { Data($0) } }
            var wav = Data("RIFF".utf8) + number(UInt32(36 + samples.count)) + Data("WAVEfmt ".utf8)
            wav += number(UInt32(16)) + number(UInt16(1)) + number(UInt16(1)) + number(UInt32(16000)) + number(UInt32(32000)) + number(UInt16(2)) + number(UInt16(16))
            return wav + Data("data".utf8) + number(UInt32(samples.count)) + samples
        }
    }

    func start(meter: AsyncStream<Float>.Continuation) throws {
        self.meter = meter
        let test = Self.testFile
        #if os(iOS)
        if test == nil {
            try AVAudioSession.sharedInstance().setCategory(.record, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
        }
        #endif
        let native = test?.processingFormat ?? engine.inputNode.outputFormat(forBus: 0)
        guard native.sampleRate > 0, native.channelCount > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: native, to: format) else { throw Unavailable() }
        converter.primeMethod = .none
        let take: @Sendable (AVAudioPCMBuffer) -> Void = { [weak self] buffer in
            let size = AVAudioFrameCount((Double(buffer.frameLength) * format.sampleRate / native.sampleRate).rounded(.up)) + 16
            guard let self, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: size) else { return }
            nonisolated(unsafe) var next: AVAudioPCMBuffer? = buffer
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                defer { next = nil }
                status.pointee = next == nil ? .noDataNow : .haveData
                return next
            }
            guard error == nil, out.frameLength > 0, let data = out.int16ChannelData?[0] else { return }
            lock.withLock { self.samples.append(UnsafeBufferPointer(start: data, count: Int(out.frameLength))) }
            meter.yield(Self.loudness(data, Int(out.frameLength)))
        }
        if let test {
            Task.detached {
                while let buffer = AVAudioPCMBuffer(pcmFormat: native, frameCapacity: 2048), (try? test.read(into: buffer)) != nil, buffer.frameLength > 0 {
                    take(buffer)
                    try? await Task.sleep(for: .seconds(Double(buffer.frameLength) / native.sampleRate))
                }
                self.stop()
            }
            return
        }
        engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: native) { buffer, _ in take(buffer) }
        engine.prepare()
        do { try engine.start() } catch { stop(); throw error }
    }

    func stop() {
        let meter = lock.withLock { () -> AsyncStream<Float>.Continuation? in defer { self.meter = nil }; return self.meter }
        guard let meter else { return }
        if engine.isRunning {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        meter.finish()
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    private static func loudness(_ samples: UnsafePointer<Int16>, _ count: Int) -> Float {
        var sum: Float = 0
        for i in 0..<count { let s = Float(samples[i]) / 32768; sum += s * s }
        return min(1, (sum / Float(max(1, count))).squareRoot() * 8)
    }
}
