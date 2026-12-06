import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Cặp ngôn ngữ") {
                    Picker("Người A nói", selection: $settings.langA) {
                        ForEach(Lang.all, id: \.code) { Text("\(Lang.flag($0.code)) \($0.name)").tag($0.code) }
                    }
                    Picker("Người B nói", selection: $settings.langB) {
                        ForEach(Lang.all, id: \.code) { Text("\(Lang.flag($0.code)) \($0.name)").tag($0.code) }
                    }
                    if settings.langA == settings.langB {
                        Text("Hai ngôn ngữ phải khác nhau").foregroundStyle(.red)
                    }
                    Button {
                        let a = settings.langA
                        settings.langA = settings.langB
                        settings.langB = a
                    } label: {
                        Label("Đổi chỗ A ⇄ B", systemImage: "arrow.left.arrow.right")
                    }
                }

                Section {
                    Picker("Dịch vụ", selection: $settings.engineRaw) {
                        Text("Soniox").tag("soniox")
                        Text("Qwen").tag("qwen")
                        Text("Offline").tag("offline")
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Dịch vụ nhận dạng + dịch")
                } footer: {
                    Text(settings.engine == .soniox
                         ? "Soniox stt-rt-v5, chế độ dịch 2 chiều có sẵn: nhanh, rẻ (~0,12 USD/giờ)."
                         : settings.engine == .qwen
                         ? "Qwen: qwen3-asr-flash-realtime nhận dạng + tự nhận diện ngôn ngữ, sau đó model chat dịch từng câu."
                         : "Offline: nhận dạng, nhận biết ngôn ngữ và dịch đều chạy trên iPhone, không cần mạng, không cần API key.")
                }

                if settings.engine == .local {
                    if #available(iOS 26.0, *) {
                        OfflineSetupView()
                    } else {
                        Section { Text("Chế độ offline cần iOS 26 trở lên.").foregroundStyle(.red) }
                    }
                } else if settings.engine == .soniox {
                    Section {
                        SecureField("Dán API key Soniox", text: $settings.sonioxKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Link("Lấy key tại console.soniox.com", destination: URL(string: "https://console.soniox.com")!)
                    } header: {
                        Text("API key Soniox")
                    }
                } else {
                    Section {
                        SecureField("Dán API key DashScope (sk-…)", text: $settings.qwenKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Picker("Khu vực", selection: $settings.qwenRegionRaw) {
                            Text("Quốc tế (Singapore)").tag("intl")
                            Text("Trung Quốc (Bắc Kinh)").tag("cn")
                        }
                        HStack {
                            Text("Model dịch")
                            TextField("qwen3.7-plus", text: $settings.qwenModel)
                                .multilineTextAlignment(.trailing)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        Link("Lấy key tại Model Studio", destination: URL(string: "https://modelstudio.console.alibabacloud.com")!)
                    } header: {
                        Text("API key Qwen")
                    } footer: {
                        Text("Key phải cùng khu vực đã chọn. Nếu model báo không tồn tại, đổi thành \"qwen-plus\".")
                    }
                }

                Section("Hiển thị tiếng Nhật") {
                    Toggle("Furigana trên chữ Kanji", isOn: $settings.showFurigana)
                    Toggle("Thêm dòng Hiragana đầy đủ", isOn: $settings.showHiraganaLine)
                    VStack(alignment: .leading) {
                        Text("Cỡ chữ: \(Int(settings.textScale * 100))%")
                        Slider(value: $settings.textScale, in: 0.8...1.8, step: 0.1)
                    }
                }

                Section {
                    Text("Key lưu trong Keychain của iPhone. Âm thanh gửi thẳng tới dịch vụ bạn chọn, không qua máy chủ trung gian. Lịch sử chỉ lưu trên máy.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Cài đặt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { dismiss() }
                        .disabled(settings.langA == settings.langB)
                }
            }
        }
    }
}
