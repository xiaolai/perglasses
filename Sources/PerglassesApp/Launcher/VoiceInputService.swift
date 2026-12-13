import AVFoundation
import Foundation
import Observation
import Speech

/// Locale options for on-device Voice-to-Workflow dictation.
enum VoiceDictationLocale: String, CaseIterable, Identifiable {
    case auto = "auto"
    case english = "en-US"
    case chinese = "zh-CN"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: L10n.tr("System Default")
        case .english: "English"
        case .chinese: "中文"
        }
    }

    var resolvedLocale: Locale {
        switch self {
        case .auto:
            let preferred = Locale.preferredLanguages.first ?? "en-US"
            return preferred.hasPrefix("zh") ? Locale(identifier: "zh-CN") : Locale(identifier: "en-US")
        case .english:
            return Locale(identifier: "en-US")
        case .chinese:
            return Locale(identifier: "zh-CN")
        }
    }
}

/// On-device Voice-to-Workflow dictation service (`Speech.framework` + `AVAudioEngine`, 100% local).
@MainActor
@Observable
final class VoiceInputService {
    private(set) var isListening = false
    private(set) var transcript = ""
    private(set) var statusNote: String?
    var localeChoice: VoiceDictationLocale = .auto

    @ObservationIgnored private var audioEngine: AVAudioEngine?
    @ObservationIgnored private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var recognitionTask: SFSpeechRecognitionTask?
    @ObservationIgnored private var onTranscript: ((String, Bool) -> Void)?

    static var microphoneStatusLabel: String {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: L10n.tr("Granted")
        case .denied, .restricted: L10n.tr("Denied")
        case .notDetermined: L10n.tr("Not Requested")
        @unknown default: L10n.tr("Unknown")
        }
    }

    static var microphoneGranted: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    static var speechStatusLabel: String {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: L10n.tr("Granted")
        case .denied, .restricted: L10n.tr("Denied")
        case .notDetermined: L10n.tr("Not Requested")
        @unknown default: L10n.tr("Unknown")
        }
    }

    static var speechGranted: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    func toggle(onTranscript: @escaping (String, Bool) -> Void) {
        if isListening {
            stop(deliverFinal: true)
        } else {
            start(onTranscript: onTranscript)
        }
    }

    func start(onTranscript: @escaping (String, Bool) -> Void) {
        stop(deliverFinal: false)
        self.onTranscript = onTranscript
        statusNote = nil
        transcript = ""

        Task {
            let speechOK = await Self.requestSpeechAuthorization()
            guard speechOK else {
                self.statusNote = "Speech Recognition permission is required in System Settings → Privacy & Security."
                return
            }
            let micOK = await Self.requestMicrophoneAuthorization()
            guard micOK else {
                self.statusNote = "Microphone permission is required in System Settings → Privacy & Security."
                return
            }
            self.beginRecognitionSession()
        }
    }

    func stop(deliverFinal: Bool) {
        let finalText = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let callback = onTranscript
        if let engine = audioEngine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        audioEngine = nil
        recognitionRequest = nil
        recognitionTask = nil
        isListening = false
        if deliverFinal, !finalText.isEmpty {
            callback?(finalText, true)
        }
        onTranscript = nil
    }

    private func beginRecognitionSession() {
        let locale = localeChoice.resolvedLocale
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            statusNote = "On-device speech recognizer is unavailable for \(locale.identifier)."
            return
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.channelCount > 0 else {
            statusNote = "No microphone input device available."
            return
        }

        Self.installAudioTap(on: inputNode, format: format, request: request)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            statusNote = "Could not start audio capture: \(error.localizedDescription)"
            return
        }

        self.audioEngine = engine
        self.recognitionRequest = request
        self.isListening = true
        self.statusNote = recognizer.supportsOnDeviceRecognition
            ? "Listening on-device (\(locale.identifier))…"
            : "Listening (\(locale.identifier))…"

        self.recognitionTask = Self.startRecognitionTask(recognizer: recognizer, request: request) { [weak self] text, isFinal, errorMsg in
            Task { @MainActor [weak self] in
                guard let self, self.isListening else { return }
                if let text, !text.isEmpty {
                    self.transcript = text
                    self.onTranscript?(text, isFinal)
                }
                if isFinal {
                    self.stop(deliverFinal: false)
                } else if let errorMsg, self.transcript.isEmpty {
                    self.statusNote = errorMsg
                    self.stop(deliverFinal: false)
                }
            }
        }
    }

    // MARK: Swift 6 Strict-Concurrency `nonisolated static` Bridges

    private nonisolated static func requestSpeechAuthorization() async -> Bool {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current == .authorized { return true }
        if current == .denied || current == .restricted { return false }
        return await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status == .authorized)
            }
        }
    }

    private nonisolated static func requestMicrophoneAuthorization() async -> Bool {
        let current = AVCaptureDevice.authorizationStatus(for: .audio)
        if current == .authorized { return true }
        if current == .denied || current == .restricted { return false }
        return await withCheckedContinuation { cont in
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                cont.resume(returning: granted)
            }
        }
    }

    private nonisolated static func installAudioTap(
        on inputNode: AVAudioInputNode,
        format: AVAudioFormat,
        request: SFSpeechAudioBufferRecognitionRequest
    ) {
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
    }

    private nonisolated static func startRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        handler: @escaping @Sendable (String?, Bool, String?) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            if let result {
                handler(result.bestTranscription.formattedString, result.isFinal, nil)
            } else if let error {
                handler(nil, false, error.localizedDescription)
            }
        }
    }
}
