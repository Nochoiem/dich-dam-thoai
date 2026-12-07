import SwiftUI
import Translation
import MoonshineVoice

/// Phần "Offline" trong Cài đặt: trạng thái + tải các mô hình chạy trên máy.
@available(iOS 26.0, *)
struct OfflineSetupView: View {
    @EnvironmentObject var settings: AppSettings

    @State private var sttReady: [String: Bool] = [:]
    @State private var accReady: [String: Bool] = [:]
    @State private var whisperReady = false
    @State private var gemmaReady = false
    @State private var appleReady = false
    @State private var progress: [String: Double] = [:]   // khoá: "stt-vi", "whisper", "gemma"
    @State private var message: String?
    @State private var appleConfig: TranslationSession.Configuration?

    private var pair: [String] { [settings.langA, settings.langB] }

    var body: some View {
        Group {
            Section {
                if let reason = OfflineEngine.unsupportedReason(langA: settings.langA, langB: settings.langB) {
                    Text(reason).foregroundStyle(.red).font(.footnote)
                }
                ForEach(pair, id: \.self) { l in
                    modelRow(title: "Nhận dạng chính xác \(Lang.name(l))",
                             detail: "\(OfflineCatalog.accurateNames[l] ?? ""), ~540 MB",
                             ready: accReady[l] ?? false,
                             key: "acc-\(l)",
                             enabled: OfflineCatalog.accurateURLs[l] != nil) {
                        if let url = OfflineCatalog.accurateURLs[l] {
                            await downloadFile(url, to: OfflineCatalog.accuratePath(l), key: "acc-\(l)")
                        }
                    }
                    modelRow(title: "Chữ chạy khi đang nói \(Lang.name(l))",
                             detail: "Moonshine, ~30–250 MB",
                             ready: sttReady[l] ?? false,
                             key: "stt-\(l)",
                             enabled: OfflineCatalog.moonshineArch(for: l) != nil) {
                        await downloadStt(l)
                    }
                }
                modelRow(title: "Nhận biết đang nói tiếng gì", detail: "whisper base, ~148 MB",
                         ready: whisperReady, key: "whisper", enabled: true) {
                    await downloadFile(OfflineCatalog.whisperURL, to: OfflineCatalog.whisperPath, key: "whisper")
                }
            } header: {
                Text("Mô hình offline Việt ⇄ Nhật (tải 1 lần, nên dùng Wi-Fi)")
            }

            Section {
                Picker("Mức nhận dạng", selection: $settings.offlineQuality) {
                    Text("Chính xác").tag("accurate")
                    Text("Cân bằng").tag("balanced")
                    Text("Nhanh").tag("fast")
                }
                .pickerStyle(.segmented)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Từ khoá riêng (tên người, thuật ngữ)")
                    TextField("vd: Sakamaki, 旋盤, máy phay, 図面", text: $settings.customTerms, axis: .vertical)
                        .lineLimit(2...5)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            } header: {
                Text("Nhận dạng giọng nói")
            } footer: {
                Text("Chính xác: kỹ nhất, chậm nhất. Cân bằng: gần như chính xác bằng, nhanh hơn (khuyên dùng). Nhanh: phản hồi nhanh nhất, đôi khi sai từ hơn. Từ khoá cách nhau bởi dấu phẩy hoặc xuống dòng — giúp nhận đúng tên riêng và từ chuyên ngành.")
            }

            Section {
                Picker("Bộ dịch", selection: $settings.offlineTranslator) {
                    Text("Apple").tag("apple")
                    Text("Gemma").tag("gemma")
                    Text("Kết hợp").tag("hybrid")
                }
                .pickerStyle(.segmented)

                if settings.offlineTranslator != "gemma" {
                    HStack {
                        VStack(alignment: .leading) {
                            Text("Gói dịch Apple \(Lang.name(settings.langA)) ⇄ \(Lang.name(settings.langB))")
                            Text("Có sẵn trong iOS, tải gói ngôn ngữ ~50–100 MB").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if appleReady {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        } else {
                            Button("Tải") {
                                appleConfig = .init(source: Locale.Language(identifier: settings.langA),
                                                    target: Locale.Language(identifier: settings.langB))
                            }
                        }
                    }
                }
                if settings.offlineTranslator != "apple" {
                    modelRow(title: "TranslateGemma 4B", detail: "~2,5 GB, chạy CPU, mỗi câu ~3–6 giây",
                             ready: gemmaReady, key: "gemma", enabled: true) {
                        await downloadFile(OfflineCatalog.gemmaURL, to: OfflineCatalog.gemmaPath, key: "gemma")
                    }
                    if gemmaReady {
                        Button("Xoá TranslateGemma (giải phóng 2,5 GB)", role: .destructive) {
                            try? FileManager.default.removeItem(at: OfflineCatalog.gemmaPath)
                            Task { await refresh() }
                        }
                    }
                }
            } header: {
                Text("Dịch offline")
            } footer: {
                Text("Apple: nhanh nhất (~0,2 giây). Gemma: sát nghĩa hơn, chữ dịch hiện dần (chạy CPU để không hết RAM). Kết hợp: Apple hiện ngay bản tạm (chữ mờ), rồi Gemma thay bằng bản sát nghĩa — nhanh + chuẩn, cần tải cả hai. Nếu app nhận nhầm ngôn ngữ, nhấn giữ câu đó → \"Đổi ngôn ngữ câu này\".")
            }

            if let message {
                Section { Text(message).font(.footnote).foregroundStyle(.red) }
            }
        }
        .task(id: "\(settings.langA)|\(settings.langB)|\(settings.offlineTranslator)") { await refresh() }
        .translationTask(appleConfig) { session in
            do {
                try await session.prepareTranslation()
            } catch {
                await MainActor.run { message = "Không tải được gói dịch Apple: \(error.localizedDescription)" }
            }
            await refresh()
        }
    }

    @ViewBuilder
    private func modelRow(title: String, detail: String, ready: Bool, key: String, enabled: Bool,
                          action: @escaping () async -> Void) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
                if let p = progress[key] {
                    ProgressView(value: p)
                }
            }
            Spacer()
            if ready {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            } else if progress[key] != nil {
                Text("\(Int((progress[key] ?? 0) * 100))%").font(.caption.monospacedDigit())
            } else {
                Button("Tải") { Task { await action() } }.disabled(!enabled)
            }
        }
    }

    private func refresh() async {
        let langs = pair
        let stt = await Task.detached { Dictionary(uniqueKeysWithValues: langs.map { ($0, OfflineCatalog.isSttPresent($0)) }) }.value
        let acc = Dictionary(uniqueKeysWithValues: langs.map { ($0, OfflineCatalog.accuratePresent($0)) })
        let w = OfflineCatalog.whisperPresent
        let g = OfflineCatalog.gemmaPresent
        let a = await AppleOfflineTranslator.isInstalled(from: settings.langA, to: settings.langB)
        await MainActor.run {
            sttReady = stt
            accReady = acc
            whisperReady = w
            gemmaReady = g
            appleReady = a
        }
    }

    private func setProgress(_ key: String, _ value: Double?) {
        Task { @MainActor in progress[key] = value }
    }

    private func downloadStt(_ lang: String) async {
        guard let spec = OfflineCatalog.sttSpec(lang) else { return }
        let key = "stt-\(lang)"
        setProgress(key, 0)
        do {
            try await Moonshine.prepareModels([spec]) { p in
                let file = p.bytesTotal > 0 ? Double(p.bytesDownloaded) / Double(p.bytesTotal) : 0
                let overall = (Double(p.fileIndex - 1) + file) / Double(max(p.totalFiles, 1))
                Task { @MainActor in progress[key] = overall }
            }
        } catch {
            await MainActor.run { message = "Tải mô hình \(Lang.name(lang)) lỗi: \(error.localizedDescription)" }
        }
        setProgress(key, nil)
        await refresh()
    }

    private func downloadFile(_ url: URL, to dest: URL, key: String) async {
        setProgress(key, 0)
        do {
            try await FileDownloader().download(url, to: dest) { p in
                Task { @MainActor in progress[key] = p }
            }
        } catch {
            await MainActor.run { message = "Tải lỗi: \(error.localizedDescription)" }
        }
        setProgress(key, nil)
        await refresh()
    }
}
