import AVFoundation
import CoreMedia
import ScreenCaptureKit
import Speech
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
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let speaker = AVSpeechSynthesizer()
    private var stream: SCStream?
    private var translator: TranslationSession?
    private var sessionID = UUID()
    private var observingPicker = false
    private var ownsAudioSession = false
    private var totalAudio: Double = 0
    private var nextSegment = 0
    private var captureOnly = false
    private var active: Segment?
    private var bufferedAudio: [(buffer: CMSampleBuffer, seconds: Double)] = []
    private var bufferedSeconds: Double = 0
    private var translationWork: Task<Void, Never>?
    private var pendingSpeech: String?
    private var pendingTranslation: String?

    private final class Segment {
        let number: Int
        let request = SFSpeechAudioBufferRecognitionRequest()
        var task: SFSpeechRecognitionTask?
        var timeout: Task<Void, Never>?
        var duration: Double = 0
        var inputEnded = false
        var latestText = ""

        init(number: Int) {
            self.number = number
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true
            request.addsPunctuation = true
        }

        func cancel() {
            timeout?.cancel()
            task?.cancel()
        }
    }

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
            status = "Đang kiểm tra quyền nhận dạng giọng nói…"
            let authorization = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
            guard id == sessionID else { return }

            guard authorization == .authorized else {
                await stop("Hãy cấp quyền Nhận dạng giọng nói trong Cài đặt.")
                return
            }
            guard recognizer?.supportsOnDeviceRecognition == true else {
                await stop("Nhận dạng tiếng Anh trên thiết bị chưa khả dụng.")
                return
            }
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
        configuration.captureMicrophone = false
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
        active?.cancel()
        active = nil
        bufferedAudio.removeAll()
        bufferedSeconds = 0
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
        nextSegment = 0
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
        if totalAudio - receivedSeconds >= 0.25 {
            receivedSeconds = totalAudio
            if let peak = peakLevel(of: buffer) {
                audioLevel = max(audioLevel ?? -80, peak)
            }
        }

        guard !captureOnly else { return }

        bufferedAudio.append((buffer, seconds))
        bufferedSeconds += seconds
        if bufferedSeconds > 5, let oldest = bufferedAudio.first {
            bufferedSeconds -= oldest.seconds
            bufferedAudio.removeFirst()
        }
        feedRecognition()
    }

    private func peakLevel(of buffer: CMSampleBuffer) -> Double? {
        guard let description = CMSampleBufferGetFormatDescription(buffer),
              let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              let format = AVAudioFormat(streamDescription: streamDescription),
              format.channelCount == 1 else { return nil }
        let frames = CMSampleBufferGetNumSamples(buffer)
        guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else {
            return nil
        }
        pcm.frameLength = AVAudioFrameCount(frames)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
            buffer, at: 0, frameCount: Int32(frames), into: pcm.mutableAudioBufferList
        ) == 0 else { return nil }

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

    private func feedRecognition() {
        guard !bufferedAudio.isEmpty else { return }
        if active == nil { beginSegment() }
        guard let segment = active, !segment.inputEnded else { return }

        let audio = bufferedAudio
        bufferedAudio.removeAll(keepingCapacity: true)
        bufferedSeconds = 0
        for sample in audio {
            segment.request.appendAudioSampleBuffer(sample.buffer)
            segment.duration += sample.seconds
        }
        if segment.duration >= 4.5 { finishInput(segment) }
    }

    private func beginSegment() {
        guard let recognizer, recognizer.isAvailable else {
            detail = "Nhận dạng tiếng Anh đang tạm thời không khả dụng."
            return
        }

        let segment = Segment(number: nextSegment)
        nextSegment += 1
        active = segment
        let id = sessionID
        let number = segment.number
        segment.task = recognizer.recognitionTask(with: segment.request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let finished = result?.isFinal == true || error != nil
            let errorDescription = error?.localizedDescription
            Task { @MainActor in
                guard let self, self.sessionID == id else { return }
                self.handleRecognition(number: number, text: text, finished: finished, error: errorDescription)
            }
        }
    }

    private func finishInput(_ segment: Segment) {
        segment.inputEnded = true
        segment.request.endAudio()
        segment.task?.finish()
        let id = sessionID
        let number = segment.number
        segment.timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.sessionID == id else { return }
            self.handleRecognition(number: number, text: nil, finished: true, error: nil)
        }
    }

    private func handleRecognition(number: Int, text: String?, finished: Bool, error: String?) {
        guard let segment = active, segment.number == number else { return }
        if let text, !text.isEmpty { segment.latestText = text }
        guard finished else { return }

        active = nil
        segment.cancel()
        let line = segment.latestText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !line.isEmpty {
            detail = ""
            englishText = line
            pendingTranslation = line
            translatePending()
        } else if let error, englishText.isEmpty {
            detail = "Chưa nhận dạng được lời nói: " + error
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
