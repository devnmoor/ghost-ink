import AVFoundation
import Speech

/// Records a lecture and transcribes it live, on device when the iPad supports it.
/// The transcript feeds the ghost ("−70 mV" right after the professor says it) and the study tools.
@MainActor
final class LectureRecorder: ObservableObject {
    struct Finished {
        var fileURL: URL?
        var startedAt: Date
        var duration: Double
        var transcript: String
    }

    @Published private(set) var isRecording = false
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var transcript = ""
    @Published private(set) var partial = ""
    @Published var errorMessage: String?

    private var engine: AVAudioEngine?
    private var fileURL: URL?
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var startedAt: Date?
    private var timer: Timer?
    private var transcribe = true
    private let requestBox = RequestBox()

    /// The last few hundred characters the lecturer said.
    var recentText: String {
        let full = (transcript + " " + partial).trimmingCharacters(in: .whitespaces)
        return String(full.suffix(600))
    }

    func start(saveAudio: Bool, liveTranscription: Bool) async {
        guard !isRecording else { return }
        errorMessage = nil
        transcribe = liveTranscription

        guard await AVAudioApplication.requestRecordPermission() else {
            errorMessage = "Ghost Ink needs microphone access to record lectures. You can allow it in Settings."
            return
        }
        if liveTranscription {
            let status = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
            if status != .authorized { transcribe = false }
        }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .spokenAudio, options: [.defaultToSpeaker])
            try session.setActive(true)

            let engine = AVAudioEngine()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0 else {
                errorMessage = "No microphone is available."
                return
            }

            let file: AVAudioFile?
            if saveAudio {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("lecture-\(UUID().uuidString).m4a")
                let settings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: format.sampleRate,
                    AVNumberOfChannelsKey: format.channelCount,
                    AVEncoderBitRateKey: 48_000,
                ]
                file = try AVAudioFile(forWriting: url, settings: settings,
                                       commonFormat: .pcmFormatFloat32, interleaved: false)
                fileURL = url
            } else {
                file = nil
            }

            if transcribe { startRecognitionSegment() }
            Self.installTap(on: input, format: format, file: file, box: requestBox)
            engine.prepare()
            try engine.start()
            self.engine = engine
            startedAt = Date()
            isRecording = true
            elapsed = 0
            transcript = ""
            partial = ""
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let start = self.startedAt else { return }
                    self.elapsed = Date().timeIntervalSince(start)
                }
            }
        } catch {
            errorMessage = "Couldn't start recording: \(error.localizedDescription)"
            stopEngine()
        }
    }

    func stop() -> Finished? {
        guard isRecording, let start = startedAt else { return nil }
        stopEngine()
        let finished = Finished(fileURL: fileURL, startedAt: start, duration: Date().timeIntervalSince(start),
                                transcript: (transcript + " " + partial).trimmingCharacters(in: .whitespaces))
        isRecording = false
        startedAt = nil
        fileURL = nil
        return finished
    }

    private func stopEngine() {
        timer?.invalidate()
        timer = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        requestBox.set(nil)
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Speech recognition runs in segments; each final result is appended and a new segment begins.
    private func startRecognitionSegment() {
        let recognizer = self.recognizer ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        self.recognizer = recognizer
        guard let recognizer, recognizer.isAvailable else { transcribe = false; return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        self.request = request
        requestBox.set(request)
        task = Self.recognitionTask(recognizer: recognizer, request: request) { [weak self] text, finished in
            guard let self else { return }
            if let text { self.partial = text }
            if finished {
                if !self.partial.isEmpty {
                    self.transcript += (self.transcript.isEmpty ? "" : " ") + self.partial
                    self.partial = ""
                }
                if self.isRecording && self.transcribe { self.startRecognitionSegment() }
            }
        }
    }

    // These run their closures on audio / speech threads, so they're kept out of the main actor.
    private nonisolated static func installTap(on input: AVAudioInputNode, format: AVAudioFormat,
                                               file: AVAudioFile?, box: RequestBox) {
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            try? file?.write(from: buffer)
            box.append(buffer)
        }
    }

    private nonisolated static func recognitionTask(recognizer: SFSpeechRecognizer,
                                                    request: SFSpeechAudioBufferRecognitionRequest,
                                                    update: @escaping @MainActor (String?, Bool) -> Void) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            let text = result?.bestTranscription.formattedString
            let finished = (result?.isFinal ?? false) || error != nil
            Task { @MainActor in update(text, finished) }
        }
    }
}

/// Hands audio buffers from the real-time audio thread to the current recognition request.
private final class RequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?

    func set(_ r: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock(); request = r; lock.unlock()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); let r = request; lock.unlock()
        r?.append(buffer)
    }
}

/// Plays back a recording and maps ink to moments in it.
@MainActor
final class LecturePlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var isPlaying = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var recording: LectureRecording?

    private var player: AVAudioPlayer?
    private var timer: Timer?

    func load(_ recording: LectureRecording) {
        stop()
        self.recording = recording
        guard let data = recording.audioData else { return }
        player = try? AVAudioPlayer(data: data)
        player?.delegate = self
        player?.prepareToPlay()
        duration = player?.duration ?? recording.duration
        currentTime = 0
    }

    func toggle() {
        guard let player else { return }
        if player.isPlaying { pause() } else { play() }
    }

    func play() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        player?.play()
        isPlaying = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.currentTime = self?.player?.currentTime ?? 0 }
        }
    }

    func pause() {
        player?.pause()
        isPlaying = false
        timer?.invalidate()
    }

    func stop() {
        pause()
        player = nil
        recording = nil
    }

    func seek(to time: TimeInterval) {
        guard let player else { return }
        player.currentTime = max(0, min(time, player.duration))
        currentTime = player.currentTime
    }

    /// Jumps to a few seconds before a stroke was written, if it was written during this recording.
    @discardableResult
    func seek(toInkCreatedAt date: Date) -> Bool {
        guard let recording else { return false }
        let offset = date.timeIntervalSince(recording.startedAt)
        guard offset >= -2, offset <= recording.duration + 2 else { return false }
        seek(to: offset - 3)
        if !isPlaying { play() }
        return true
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.isPlaying = false
            self.timer?.invalidate()
        }
    }
}
