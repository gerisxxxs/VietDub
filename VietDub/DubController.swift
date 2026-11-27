import AVFoundation
import CoreMedia
import ScreenCaptureKit
import SwiftUI
import Translation
import UIKit

@MainActor
final class DubController: NSObject, ObservableObject {
    static let english = Locale.Language(identifier: "en-US")
    static let vietnamese = Locale.Language(identifier: "vi")

    @Published private(set) var status = "Chuẩn bị Anh → Việt để bắt đầu."
    @Published private(set) var modelsReady = false
    @Published private(set) var preparing = false
    @Published private(set) var busy = false
    @Published private(set) var running = false
    @Published private(set) var stopping = false
    @Published private(set) var receivedSeconds: Double = 0
    @Published private(set) var audioLevel: Double?
    @Published private(set) var englishText = ""
    @Published private(set) var vietnameseText = ""
    @Published private(set) var detail = ""

    private let picker = SCContentSharingPicker.shared
    private let speaker = AVSpeechSynthesizer()
    private var stream: SCStream?
    private var translator: TranslationSession?
    private var sessionID = UUID()
    private var observingPicker = false
    private var ownsAudioSession = false
    private var totalAudio: Double = 0
    private var captureOnly = false
    private let recognizer = WhisperRecognizer()
    private let recognitionFormat = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    private var recognitionWork: Task<Void, Never>?
    private var collectedSamples: [Float] = []
    private var pendingSamples: [Float]?
    private var audioConverter: AVAudioConverter?
    private var translationWork: Task<Void, Never>?
    private var pendingSpeech: String?
    private var pendingTranslation: String?

    override init() {
        super.init()
        speaker.usesApplicationAudioSession = true
        speaker.delegate = self
    }

    func prepareLanguages(using session: TranslationSession) async {
        preparing = true
        detail = ""
        status = "Đang chuẩn bị ngôn ngữ…"
        defer { preparing = false }
        do {
            try await session.prepareTranslation()
            _ = try await session.translate("This is a translation test.")
            status = "Đang nạp mô hình nhận dạng tiếng Anh…"
            try await recognizer.prepare()
            try Task.checkCancellation()
            modelsReady = true
            status = "Sẵn sàng dịch Anh → Việt."
        } catch is CancellationError {
            status = "Bạn có thể chuẩn bị lại ngôn ngữ."
        } catch {
            status = "Chưa chuẩn bị được ngôn ngữ."
            detail = error.localizedDescription
        }
    }

    func begin(captureOnly: Bool = false) async {
        guard !busy, captureOnly || modelsReady else { return }
        resetPreview()
        self.captureOnly = captureOnly
        guard captureOnly || AVSpeechSynthesisVoice(language: "vi-VN") != nil else {
            status = "iPhone chưa có giọng đọc tiếng Việt."
            return
        }
        busy = true
        let id = UUID()
        sessionID = id
        if !captureOnly {
            translator = TranslationSession(installedSource: Self.english, target: Self.vietnamese)
        }

        var pickerConfiguration = SCContentSharingPickerConfiguration()
        pickerConfiguration.showsMicrophoneControl = false
        picker.defaultConfiguration = pickerConfiguration
        picker.add(self)
        observingPicker = true
        picker.isActive = true
        status = "Hãy chọn chia sẻ toàn màn hình."
        picker.present()
    }

    func openYouTube() {
        guard let url = URL(string: "youtube://") else { return }
        UIApplication.shared.open(url) { [weak self] opened in
            guard !opened else { return }
            Task { @MainActor in
                guard self?.running == true else { return }
                self?.detail = "Hãy mở YouTube từ màn hình chính."
            }
        }
    }

    func previewVoice() {
        guard !busy, !speaker.isSpeaking else { return }
        do {
            try configurePlayback()
            if !speak("Xin chào. Đây là giọng lồng tiếng Việt của VietDub.") {
                status = "iPhone chưa có giọng đọc tiếng Việt."
                releasePlayback()
            }
        } catch {
            detail = error.localizedDescription
        }
    }

    private func startStream(filter: SCContentFilter) async {
        guard busy, !stopping, stream == nil else { return }
        let id = sessionID
        status = "Đang kết nối âm thanh…"
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 16_000
        configuration.channelCount = 1

        let candidate = SCStream(filter: filter, configuration: configuration, delegate: self)
        stream = candidate
        do {
            if !captureOnly { try configurePlayback() }
            try candidate.addStreamOutput(self, type: .audio, sampleHandlerQueue: .main)
            try await candidate.startCapture()
            guard id == sessionID else {
                try? await candidate.stopCapture()
                return
            }
            running = true
            status = "Đang nghe. Bạn có thể mở YouTube."
        } catch {
            guard id == sessionID else { return }
            detail = error.localizedDescription
            await stop("Không bắt đầu được phiên chia sẻ âm thanh.")
        }
    }

    func stop(_ message: String = "Đã dừng. Bạn có thể bắt đầu phiên mới.") async {
        guard !stopping else { return }
        stopping = true
        sessionID = UUID()
        running = false
        status = message
        if observingPicker {
            picker.remove(self)
            picker.isActive = false
            observingPicker = false
        }

        let oldStream = stream
        stream = nil
        recognitionWork?.cancel()
        recognitionWork = nil
        collectedSamples.removeAll(keepingCapacity: true)
        pendingSamples = nil
        audioConverter = nil
        pendingSpeech = nil
        pendingTranslation = nil
        translationWork?.cancel()
        translationWork = nil
        translator = nil
        speaker.stopSpeaking(at: .immediate)
        releasePlayback()

        if let oldStream { try? await oldStream.stopCapture() }
        busy = false
        stopping = false
    }

    private func resetPreview() {
        speaker.stopSpeaking(at: .immediate)
        releasePlayback()
        totalAudio = 0
        receivedSeconds = 0
        audioLevel = nil
        englishText = ""
        vietnameseText = ""
        detail = ""
    }

    private func configurePlayback() throws {
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try audio.setActive(true)
        ownsAudioSession = true
    }

    private func releasePlayback() {
        guard ownsAudioSession else { return }
        try? AVAudioSession.sharedInstance().setActive(false)
        ownsAudioSession = false
    }

    private func receive(_ buffer: CMSampleBuffer, from source: SCStream) {
        guard running, stream === source, CMSampleBufferDataIsReady(buffer) else { return }
        let format = CMSampleBufferGetFormatDescription(buffer)
        let sampleRate = format.flatMap {
            CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mSampleRate
        } ?? 16_000
        guard sampleRate > 0 else { return }
        let seconds = Double(CMSampleBufferGetNumSamples(buffer)) / sampleRate
        guard seconds > 0 else { return }

        totalAudio += seconds
        let measureLevel = totalAudio - receivedSeconds >= 0.25
        if measureLevel { receivedSeconds = totalAudio }
        guard measureLevel || !captureOnly else { return }
        guard let pcm = makePCMBuffer(from: buffer) else {
            if !captureOnly { detail = "Không chuyển được định dạng âm thanh YouTube." }
            return
        }
        if measureLevel, let peak = peakLevel(of: pcm) {
            audioLevel = max(audioLevel ?? -80, peak)
        }
        if !captureOnly { sendForRecognition(pcm) }
    }

    private func makePCMBuffer(from buffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let description = CMSampleBufferGetFormatDescription(buffer),
              let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              let format = AVAudioFormat(streamDescription: streamDescription) else { return nil }
        let frames = CMSampleBufferGetNumSamples(buffer)
        guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else {
            return nil
        }
        pcm.frameLength = AVAudioFrameCount(frames)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
            buffer, at: 0, frameCount: Int32(frames), into: pcm.mutableAudioBufferList
        ) == 0 else { return nil }
        return pcm
    }

    private func peakLevel(of pcm: AVAudioPCMBuffer) -> Double? {
        guard pcm.format.channelCount == 1 else { return nil }
        let frames = Int(pcm.frameLength)
        let peak: Double
        if let samples = pcm.floatChannelData?[0] {
            peak = (0..<frames).reduce(0.0) { max($0, Double(abs(samples[$1]))) }
        } else if let samples = pcm.int16ChannelData?[0] {
            peak = (0..<frames).reduce(0.0) { max($0, abs(Double(samples[$1])) / 32_768) }
        } else {
            return nil
        }
        return 20 * log10(max(peak, 0.0001))
    }

    private func sendForRecognition(_ buffer: AVAudioPCMBuffer) {
        let pcm: AVAudioPCMBuffer
        if buffer.format == recognitionFormat {
            pcm = buffer
        } else {
            if audioConverter?.inputFormat != buffer.format {
                audioConverter = AVAudioConverter(from: buffer.format, to: recognitionFormat)
            }
            let ratio = recognitionFormat.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
            guard let audioConverter,
                  let output = AVAudioPCMBuffer(pcmFormat: recognitionFormat, frameCapacity: capacity) else {
                detail = "Không chuyển được định dạng âm thanh YouTube."
                return
            }
            var needsInput = true
            var error: NSError?
            let conversionStatus = audioConverter.convert(to: output, error: &error) { _, status in
                guard needsInput else {
                    status.pointee = .noDataNow
                    return nil
                }
                needsInput = false
                status.pointee = .haveData
                return buffer
            }
            guard conversionStatus != .error else {
                detail = "Lỗi xử lý âm thanh: " + (error?.localizedDescription ?? "Không rõ nguyên nhân.")
                return
            }
            pcm = output
        }
        guard let samples = pcm.floatChannelData?[0], pcm.frameLength > 0 else { return }
        collectedSamples.append(contentsOf: UnsafeBufferPointer(start: samples, count: Int(pcm.frameLength)))
        let clipSize = 72_000
        guard collectedSamples.count >= clipSize else { return }
        pendingSamples = Array(collectedSamples.prefix(clipSize))
        collectedSamples.removeFirst(clipSize)
        recognizePending()
    }

    private func recognizePending() {
        guard recognitionWork == nil, let samples = pendingSamples else { return }
        pendingSamples = nil
        let id = sessionID
        recognitionWork = Task { [weak self, recognizer] in
            defer {
                if let self, self.sessionID == id {
                    self.recognitionWork = nil
                    self.recognizePending()
                }
            }
            do {
                let line = try await recognizer.recognize(samples)
                guard let self, self.sessionID == id, !Task.isCancelled, !line.isEmpty else { return }
                self.detail = ""
                self.englishText = line
                self.pendingTranslation = line
                self.translatePending()
            } catch {
                guard let self, self.sessionID == id, !Task.isCancelled else { return }
                self.detail = "Lỗi nhận dạng: " + error.localizedDescription
            }
        }
    }

    private func translatePending() {
        guard translationWork == nil, let translator, let line = pendingTranslation else { return }
        pendingTranslation = nil
        let id = sessionID

        translationWork = Task { [weak self] in
            defer {
                if let self, self.sessionID == id {
                    self.translationWork = nil
                    self.translatePending()
                }
            }
            do {
                let response = try await translator.translate(line)
                guard let self, self.sessionID == id, !Task.isCancelled else { return }
                self.vietnameseText = response.targetText
                if self.speaker.isSpeaking {
                    self.pendingSpeech = response.targetText
                } else if !self.speak(response.targetText) {
                    self.detail = "Không phát được giọng đọc tiếng Việt."
                }
            } catch {
                guard let self, self.sessionID == id, !Task.isCancelled else { return }
                self.detail = "Lỗi dịch: " + error.localizedDescription
            }
        }
    }

    @discardableResult
    private func speak(_ line: String) -> Bool {
        guard let voice = AVSpeechSynthesisVoice(language: "vi-VN"), !line.isEmpty else { return false }
        let utterance = AVSpeechUtterance(string: line)
        utterance.voice = voice
        utterance.rate = 0.53
        speaker.speak(utterance)
        return true
    }
}

extension DubController: SCContentSharingPickerObserver, SCStreamDelegate, SCStreamOutput, AVSpeechSynthesizerDelegate {
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker,
                                          didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task { @MainActor in await self.startStream(filter: filter) }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in
            if self.busy && !self.running { await self.stop("Đã hủy chọn nguồn âm thanh.") }
        }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        Task { @MainActor in
            guard self.busy, !self.running else { return }
            self.detail = error.localizedDescription
            await self.stop("Không mở được hộp thoại chia sẻ của iOS.")
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Task { @MainActor in
            guard self.stream === stream else { return }
            self.detail = error.localizedDescription
            await self.stop("Phiên chia sẻ âm thanh đã kết thúc.")
        }
    }

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                            of type: SCStreamOutputType) {
        guard type == .audio else { return }
        // The stream output is explicitly registered with DispatchQueue.main.
        MainActor.assumeIsolated { self.receive(sampleBuffer, from: stream) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            if self.running, let next = self.pendingSpeech {
                self.pendingSpeech = nil
                self.speak(next)
            } else if !self.busy && !self.speaker.isSpeaking {
                self.releasePlayback()
            }
        }
    }
}


private actor WhisperRecognizer {
    private var model: OpaquePointer?

    private enum ModelError: LocalizedError {
        case missing
        case couldNotLoad
        case recognition(Int32)

        var errorDescription: String? {
            switch self {
            case .missing: "IPA thiếu mô hình nhận dạng Whisper."
            case .couldNotLoad: "Không nạp được mô hình nhận dạng Whisper."
            case .recognition(let code): "Whisper dừng với mã lỗi \(code)."
            }
        }
    }

    deinit {
        if let model { whisper_free(model) }
    }

    func prepare() throws {
        guard model == nil else { return }
        guard let url = Bundle.main.url(forResource: "ggml-tiny.en-q5_1", withExtension: "bin") else {
            throw ModelError.missing
        }
        var config = whisper_context_default_params()
        config.use_gpu = false
        guard model == nil, let context = url.path.withCString({
            whisper_init_from_file_with_params($0, config)
        }) else { throw ModelError.couldNotLoad }
        model = context
    }

    func recognize(_ samples: [Float]) throws -> String {
        try Task.checkCancellation()
        guard let model else { throw ModelError.couldNotLoad }
        guard samples.contains(where: { abs($0) > 0.006 }) else { return "" }

        var parameters = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        parameters.n_threads = 3
        parameters.no_context = true
        parameters.no_timestamps = true
        parameters.print_special = false
        parameters.print_progress = false
        parameters.print_realtime = false
        parameters.print_timestamps = false
        parameters.audio_ctx = 384

        let code = samples.withUnsafeBufferPointer {
            whisper_full(model, parameters, $0.baseAddress, Int32($0.count))
        }
        guard code == 0 else { throw ModelError.recognition(code) }
        try Task.checkCancellation()

        var parts: [String] = []
        for index in 0..<whisper_full_n_segments(model) {
            guard let text = whisper_full_get_segment_text(model, index) else { continue }
            let line = String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty, !line.hasPrefix("["), !line.hasPrefix("(") {
                parts.append(line)
            }
        }
        return parts.joined(separator: " ")
    }
}
