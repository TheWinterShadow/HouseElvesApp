import AVFoundation
import Foundation
import Observation
import Speech

/// Hands-free voice. On the phone, Apple's on-device speech recognition follows what you say
/// live and notices when you stop, and the best installed system voice reads replies. When
/// your server has Whisper and a neural voice (see the backend's docs/VOICE.md), each thing
/// you say is also recorded and transcribed there, which is far more accurate, and replies
/// are spoken in the server's voice. Anything the server can't do, the phone does.
///
/// The loop: listen until you pause, send what you said, wait for the agents, speak their
/// replies, listen again. You can talk over a reply to interrupt it, and answer approval
/// requests with "yes" or "no".
@Observable
final class VoiceSession {
    enum Phase: Equatable {
        case starting, listening, thinking, speaking
        case unavailable(String)
    }

    private(set) var phase: Phase = .starting
    /// What you're saying right now, live.
    private(set) var transcript = ""
    /// The last thing the agents said.
    private(set) var lastReply = ""
    /// True when replies come from a basic system voice because no better one is installed.
    private(set) var usingBasicVoice = false

    @ObservationIgnored private weak var store: AppStore?
    @ObservationIgnored private var threadID: UUID?
    @ObservationIgnored private var active = false

    @ObservationIgnored private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let requestBox = RequestBox()
    @ObservationIgnored private var recognitionTask: SFSpeechRecognitionTask?
    /// Bumped for every new recognition task, so late callbacks from an old one are ignored.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var silenceTimer: Task<Void, Never>?
    @ObservationIgnored private var thinkingTimeout: Task<Void, Never>?

    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private let speechDelegate = SpeechDelegate()
    @ObservationIgnored private var server = VoiceCapabilities()
    @ObservationIgnored private var recordingURL: URL?
    @ObservationIgnored private var inputFormat: AVAudioFormat?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private let playerDelegate = PlayerDelegate()
    /// Replies waiting to be spoken in the server's voice, in order.
    @ObservationIgnored private var speechQueue: [String] = []
    @ObservationIgnored private var fetchingSpeech = false
    /// Words in what's being said aloud right now. The mic picks some of them up from the
    /// speaker; those are the elf hearing itself, not you, so they never count as you talking.
    @ObservationIgnored private var spokenWords: Set<String> = []
    /// You talked over a reply: the start of what was heard may still be the reply's echo.
    @ObservationIgnored private var trimEcho = false
    @ObservationIgnored private var heardMessageIDs: Set<UUID> = []
    @ObservationIgnored private var announcedApprovalIDs: Set<UUID> = []

    /// How long a pause ends what you're saying.
    private let endOfTurnSilence: Duration = .seconds(1.2)

    // MARK: Lifecycle

    func start(store: AppStore, threadID: UUID) async {
        guard !active else { return }
        self.store = store
        self.threadID = threadID
        active = true
        // Only speak what arrives from now on.
        heardMessageIDs = Set(store.messages(in: threadID).map(\.id))

        guard await Self.requestPermissions() else {
            phase = .unavailable("House Elves needs microphone and speech recognition access to talk with you. You can turn them on in Settings.")
            return
        }
        guard let recognizer, recognizer.isAvailable else {
            phase = .unavailable("Speech recognition isn't available right now. Try again in a moment.")
            return
        }
        do {
            try configureAudio()
        } catch {
            phase = .unavailable("The microphone couldn't start. Check that no other app is using it.")
            return
        }

        speechDelegate.onFinish = { [weak self] in self?.speechFinished() }
        synthesizer.delegate = speechDelegate
        playerDelegate.onFinish = { [weak self] in self?.serverSpeechFinished() }
        server = await store.voiceCapabilities()
        usingBasicVoice = !server.speak && (Self.bestVoice?.quality ?? .default) == .default

        announce(store.approvals(in: threadID))
        if phase != .speaking {
            beginListening()
        }
    }

    func stop() {
        active = false
        silenceTimer?.cancel()
        thinkingTimeout?.cancel()
        endRecognition()
        synthesizer.stopSpeaking(at: .immediate)
        stopServerSpeech()
        stopRecording(keep: false)
        if engine.isRunning {
            engine.stop()
        }
        engine.inputNode.removeTap(onBus: 0)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: Updates from the chat

    /// New messages in this chat: speak the agents' replies.
    func receive(_ messages: [ChatMessage]) {
        guard active else { return }
        for message in messages where !heardMessageIDs.contains(message.id) {
            heardMessageIDs.insert(message.id)
            if case .agent = message.sender {
                // Read the words, not the asterisks.
                speak(MarkdownText.plain(message.text))
            }
        }
    }

    /// New approval requests: read them out and wait for a yes or no.
    func announce(_ approvals: [Approval]) {
        guard active, let store else { return }
        for approval in approvals where !announcedApprovalIDs.contains(approval.id) {
            announcedApprovalIDs.insert(approval.id)
            let asker = store.agent(approval.agentID)?.persona.name ?? "An agent"
            if let proposed = approval.proposedAgent {
                speak("\(asker) wants to create \(proposed.persona.name), a \(proposed.role.title.lowercased()) agent. Say yes or no.")
            } else if approval.requiresFaceID {
                speak("\(asker) wants to \(approval.action.lowercased()). That one needs Face ID, so approve it on the screen.")
            } else {
                speak("\(asker) wants to \(approval.action.lowercased()). \(approval.detail). Say yes or no.")
            }
        }
    }

    // MARK: Listening

    private func beginListening() {
        guard active else { return }
        spokenWords = []
        trimEcho = false
        transcript = ""
        phase = .listening
        startRecording()
        startRecognition()
    }

    /// Records what you say, for the server's Whisper. Only when the server has it.
    private func startRecording() {
        stopRecording(keep: false)
        guard server.transcribe, let format = inputFormat else { return }
        let url = FileManager.default.temporaryDirectory.appending(path: "turn-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        guard let file = try? AVAudioFile(forWriting: url, settings: settings,
                                          commonFormat: format.commonFormat, interleaved: format.isInterleaved) else { return }
        requestBox.setRecording(file)
        recordingURL = url
    }

    /// Stops recording. Returns the recording when `keep` is true and there is one.
    @discardableResult
    private func stopRecording(keep: Bool) -> Data? {
        requestBox.setRecording(nil)  // Closes the file.
        guard let url = recordingURL else { return nil }
        recordingURL = nil
        defer { try? FileManager.default.removeItem(at: url) }
        return keep ? try? Data(contentsOf: url) : nil
    }

    private func startRecognition() {
        guard let recognizer else { return }
        endRecognition()
        generation += 1
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        requestBox.set(request)
        recognitionTask = recognizer.recognitionTask(
            with: request,
            resultHandler: Self.makeResultHandler(session: self, generation: generation)
        )
    }

    private func endRecognition() {
        requestBox.current()?.endAudio()
        requestBox.set(nil)
        recognitionTask?.cancel()
        recognitionTask = nil
    }

    fileprivate func handleRecognition(text: String?, isFinal: Bool, failed: Bool, generation: Int) {
        guard active, generation == self.generation else { return }

        if let text, !text.isEmpty {
            if phase == .speaking {
                // Talking over a reply interrupts it, but only with words of your own: at least
                // three that aren't in the reply, and not mostly the reply itself coming back
                // through the mic.
                let heard = Self.words(in: text)
                let fresh = heard.filter { !spokenWords.contains($0) }
                guard fresh.count >= 3, Double(fresh.count) >= Double(heard.count) * 0.5 else { return }
                synthesizer.stopSpeaking(at: .word)
                stopServerSpeech()
                phase = .listening
                trimEcho = true
            }
            guard phase == .listening else { return }
            transcript = trimEcho ? withoutLeadingEcho(text) : text
            if isFinal {
                finishTurn()
            } else {
                restartSilenceTimer()
            }
        } else if failed, phase == .listening || phase == .speaking {
            // The recognizer gave up (usually a long silence). Keep listening.
            startRecognition()
        }
    }

    private func restartSilenceTimer() {
        silenceTimer?.cancel()
        silenceTimer = Task { [weak self, endOfTurnSilence] in
            try? await Task.sleep(for: endOfTurnSilence)
            guard !Task.isCancelled else { return }
            self?.finishTurn()
        }
    }

    /// You stopped talking: act on what you said.
    private func finishTurn() {
        silenceTimer?.cancel()
        let heard = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        endRecognition()
        let recording = stopRecording(keep: !heard.isEmpty)
        guard active else { return }
        guard !heard.isEmpty else {
            beginListening()
            return
        }
        guard let recording, server.transcribe, let store else {
            act(on: heard)
            return
        }
        // The server's Whisper gets the final word; the phone's guess is the fallback.
        phase = .thinking
        Task {
            let better = try? await withThrowingTaskGroup(of: String.self) { group in
                group.addTask { try await store.transcribe(recording, mimeType: "audio/mp4") }
                group.addTask {
                    try await Task.sleep(for: .seconds(12))
                    throw CancellationError()
                }
                let first = try await group.next() ?? ""
                group.cancelAll()
                return first
            }
            let text = better?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !text.isEmpty { transcript = text }
            act(on: text.isEmpty ? heard : text)
        }
    }

    private func act(on said: String) {
        guard active, let store, let threadID else { return }

        if let approval = store.approvals(in: threadID).first {
            answer(approval, with: said)
            return
        }

        phase = .thinking
        store.send(said, in: threadID)
        // If nothing comes back, don't hang on "Thinking".
        thinkingTimeout?.cancel()
        thinkingTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(25))
            guard !Task.isCancelled, let self, self.phase == .thinking else { return }
            self.beginListening()
        }
    }

    private func answer(_ approval: Approval, with said: String) {
        guard let store else { return }
        let words = Set(said.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" }).map(String.init))
        let lower = said.lowercased()
        let no = !words.isDisjoint(with: ["no", "nope", "deny", "cancel", "don't", "stop"])
            || lower.contains("not now") || lower.contains("do not")
        let yes = !words.isDisjoint(with: ["yes", "yeah", "yep", "sure", "approve", "approved", "create", "ok", "okay"])
            || lower.contains("go ahead") || lower.contains("do it")

        if no {
            phase = .thinking
            store.resolve(approval, approved: false)
        } else if yes {
            if approval.requiresFaceID {
                speak("That one needs Face ID. Approve it on the screen.")
            } else {
                phase = .thinking
                store.resolve(approval, approved: true)
            }
        } else {
            speak("Should I go ahead? Say yes or no.")
        }
    }

    // MARK: Speaking

    private func speak(_ text: String) {
        guard active else { return }
        thinkingTimeout?.cancel()
        lastReply = text
        phase = .speaking
        spokenWords.formUnion(Self.words(in: text))
        stopRecording(keep: false)
        if server.speak {
            speechQueue.append(text)
            playNextServerSpeech()
        } else {
            speakOnPhone(text)
        }
        // Keep listening underneath, so you can interrupt.
        if recognitionTask == nil {
            startRecognition()
        }
    }

    private func speakOnPhone(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.bestVoice
        utterance.prefersAssistiveTechnologySettings = false
        synthesizer.speak(utterance)
    }

    /// Speaks queued replies one after another in the server's voice.
    private func playNextServerSpeech() {
        guard active, !fetchingSpeech, player?.isPlaying != true, !speechQueue.isEmpty, let store else { return }
        let text = speechQueue.removeFirst()
        fetchingSpeech = true
        Task {
            let audio = try? await store.speech(for: text)
            fetchingSpeech = false
            guard active, phase == .speaking else { return }
            guard let audio, let player = try? AVAudioPlayer(data: audio) else {
                // The server's voice failed: say this one on the phone, then carry on.
                speakOnPhone(text)
                playNextServerSpeech()
                return
            }
            player.delegate = playerDelegate
            self.player = player
            player.play()
        }
    }

    private func serverSpeechFinished() {
        player = nil
        if speechQueue.isEmpty {
            speechFinished()
        } else {
            playNextServerSpeech()
        }
    }

    private func stopServerSpeech() {
        speechQueue.removeAll()
        player?.stop()
        player = nil
    }

    private func speechFinished() {
        guard active, phase == .speaking, !synthesizer.isSpeaking, player?.isPlaying != true, !fetchingSpeech,
              speechQueue.isEmpty else { return }
        beginListening()
    }

    // MARK: Setup

    private func configureAudio() throws {
        let session = AVAudioSession.sharedInstance()
        // Voice chat mode turns on echo cancellation, so the mic doesn't hear the replies.
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)

        let input = engine.inputNode
        // Echo cancellation on the mic itself, so it hears much less of the speaker.
        // Must come before reading the format: it changes it.
        try? input.setVoiceProcessingEnabled(true)
        let format = input.outputFormat(forBus: 0)
        inputFormat = format
        input.removeTap(onBus: 0)
        // iOS 27's version reports a bad format as an error instead of crashing.
        try input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.makeTap(requestBox))
        engine.prepare()
        try engine.start()
    }

    /// What you said after talking over a reply, minus the reply's own words heard first.
    private func withoutLeadingEcho(_ text: String) -> String {
        var words = text.split(separator: " ").map(String.init)
        while let first = words.first, spokenWords.contains(Self.normalized(first)) {
            words.removeFirst()
        }
        return words.joined(separator: " ")
    }

    nonisolated private static func words(in text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map { normalized(String($0)) }.filter { !$0.isEmpty }
    }

    nonisolated private static func normalized(_ word: String) -> String {
        word.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "'" }
    }

    private static var bestVoice: AVSpeechSynthesisVoice? {
        let english = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "en-US" }
        return english.first { $0.quality == .premium }
            ?? english.first { $0.quality == .enhanced }
            ?? AVSpeechSynthesisVoice(language: "en-US")
    }

    // These run on audio and speech threads, so they must not be tied to the main actor.

    nonisolated private static func requestPermissions() async -> Bool {
        let speech = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
        guard speech else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }

    nonisolated private static func makeTap(_ box: RequestBox) -> AVAudioNodeTapBlock {
        { buffer, _ in box.feed(buffer) }
    }

    nonisolated private static func makeResultHandler(session: VoiceSession, generation: Int)
        -> (SFSpeechRecognitionResult?, Error?) -> Void {
        { result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failed = error != nil
            Task { @MainActor in
                session.handleRecognition(text: text, isFinal: isFinal, failed: failed, generation: generation)
            }
        }
    }
}

/// Hands the current recognition request, and the recording for the server, to the audio thread.
nonisolated private final class RequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recording: AVAudioFile?

    func setRecording(_ file: AVAudioFile?) {
        lock.lock()
        recording = file
        lock.unlock()
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        request?.append(buffer)
        try? recording?.write(from: buffer)
    }

    func set(_ request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        self.request = request
        lock.unlock()
    }

    func current() -> SFSpeechAudioBufferRecognitionRequest? {
        lock.lock()
        defer { lock.unlock() }
        return request
    }
}

private final class PlayerDelegate: NSObject, AVAudioPlayerDelegate {
    var onFinish: (() -> Void)?

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.onFinish?() }
    }
}

private final class SpeechDelegate: NSObject, AVSpeechSynthesizerDelegate {
    var onFinish: (() -> Void)?

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.onFinish?() }
    }
}
