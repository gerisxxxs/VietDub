import SwiftUI
import Translation

@main
struct VietDubApp: App {
    var body: some Scene {
        WindowGroup { DubView() }
    }
}

private struct DubView: View {
    @StateObject private var controller = DubController()
    @State private var languageSetup: TranslationSession.Configuration?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Ngôn ngữ", value: "Anh → Việt")
                    Text(controller.status)
                        .accessibilityLabel("Trạng thái: \(controller.status)")

                    if controller.modelsReady {
                        Button("Nghe thử giọng Việt") { controller.previewVoice() }
                            .disabled(controller.busy)
                    } else {
                        Button("Chuẩn bị ngôn ngữ") {
                            if languageSetup == nil {
                                languageSetup = .init(source: DubController.english, target: DubController.vietnamese)
                            } else {
                                languageSetup?.invalidate()
                            }
                        }
                        .disabled(controller.preparing || controller.busy)
                    }

                    if controller.running {
                        Button("Mở YouTube", systemImage: "play.rectangle") {
                            controller.openYouTube()
                        }
                    }
                    if controller.busy {
                        Button("Dừng phiên", role: .destructive) {
                            Task { await controller.stop() }
                        }
                        .disabled(controller.stopping)
                    } else {
                        Button("Bắt đầu dịch", systemImage: "waveform") {
                            Task { await controller.begin() }
                        }
                        .disabled(!controller.modelsReady)
                        Button("Kiểm tra thu âm", systemImage: "waveform.badge.magnifyingglass") {
                            Task { await controller.begin(captureOnly: true) }
                        }
                    }
                } footer: {
                    Text("Chọn chia sẻ toàn màn hình trong hộp thoại iOS, rồi mở YouTube. Bạn cũng có thể dừng chia sẻ bằng nút ghi màn hình của iOS.")
                }

                Section("Kiểm tra phiên") {
                    LabeledContent("Thời lượng âm thanh nhận được",
                                   value: controller.receivedSeconds.formatted(.number.precision(.fractionLength(1))) + " giây")
                    if let peak = controller.audioLevel {
                        LabeledContent("Đỉnh tín hiệu",
                                       value: peak.formatted(.number.precision(.fractionLength(1))) + " dBFS")
                    }
                    if !controller.englishText.isEmpty {
                        LabeledContent("Lời gốc") { Text(controller.englishText) }
                    }
                    if !controller.vietnameseText.isEmpty {
                        LabeledContent("Bản dịch") { Text(controller.vietnameseText) }
                    }
                    if !controller.detail.isEmpty {
                        Text(controller.detail).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("VietDub")
            .translationTask(languageSetup) { session in
                await controller.prepareLanguages(using: session)
            }
        }
    }
}
