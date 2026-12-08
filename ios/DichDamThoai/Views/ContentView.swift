import SwiftUI

struct ContentView: View {
    @EnvironmentObject var settings: AppSettings
    @StateObject private var model = ConversationModel()
    @State private var showSettings = false
    @State private var showHistory = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                pairHeader
                Divider()
                conversation
                micBar
            }
            .navigationTitle("Dịch Đàm Thoại")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showHistory = true } label: { Image(systemName: "clock.arrow.circlepath") }
                        .disabled(model.isActive)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { model.newConversation() } label: { Image(systemName: "square.and.pencil") }
                        .disabled(model.isActive || model.turns.isEmpty)
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                        .disabled(model.isActive)
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView().environmentObject(settings) }
            .sheet(isPresented: $showHistory) { HistoryView().environmentObject(settings) }
            .alert("Thông báo", isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
            .onAppear {
                if !settings.hasKeyForEngine { showSettings = true }
                model.preloadOffline(settings: settings)
            }
            .onChange(of: showSettings) {
                if !showSettings { model.preloadOffline(settings: settings) }
            }
        }
    }

    private var pairHeader: some View {
        HStack {
            Label(Lang.name(settings.langA), systemImage: "person.fill")
                .foregroundStyle(.blue)
            Spacer()
            Image(systemName: "arrow.left.arrow.right")
                .foregroundStyle(.secondary)
            Spacer()
            Label(Lang.name(settings.langB), systemImage: "person.fill")
                .foregroundStyle(.green)
                .labelStyle(TrailingIconLabelStyle())
        }
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    if model.visibleTurns.isEmpty {
                        emptyHint
                    }
                    ForEach(model.visibleTurns, id: \.id) { turn in
                        TurnBubble(turn: turn).id(turn.id)
                            .contextMenu {
                                Button {
                                    UIPasteboard.general.string = turn.original + "\n" + turn.translation
                                } label: { Label("Sao chép", systemImage: "doc.on.doc") }
                                if model.isOffline && turn.closed {
                                    Button {
                                        model.swapLanguage(turn)
                                    } label: {
                                        Label("Đổi ngôn ngữ câu này", systemImage: "arrow.left.arrow.right")
                                    }
                                }
                            }
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding()
            }
            .onChange(of: model.turns) {
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    private var emptyHint: some View {
        VStack(spacing: 10) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text("Bấm nút micro rồi cứ nói tự nhiên.\nApp tự nhận ra \(Lang.name(settings.langA)) hay \(Lang.name(settings.langB)) và dịch sang tiếng còn lại — không cần đổi chiều.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 80)
    }

    private var statusText: String {
        switch model.status {
        case .idle:
            if model.preparing { return "Đang nạp mô hình offline…" }
            return model.turns.isEmpty ? "Bấm để bắt đầu" : "Bấm để nói tiếp"
        case .connecting: return "Đang kết nối…"
        case .listening:
            let name = settings.engine == .soniox ? "Soniox" : settings.engine == .qwen ? "Qwen" : "Offline"
            return "Đang nghe — \(name)"
        case .reconnecting: return "Mất mạng, đang kết nối lại…"
        case .stopping: return "Đang chốt câu cuối…"
        }
    }

    private var micBar: some View {
        VStack(spacing: 6) {
            Button {
                Task { await model.toggle(settings: settings) }
            } label: {
                ZStack {
                    Circle()
                        .fill(model.isActive ? Color.red : Color.accentColor)
                        .frame(width: 76, height: 76)
                        .shadow(radius: model.status == .listening ? 8 : 2)
                    Image(systemName: model.isActive ? "stop.fill" : "mic.fill")
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .disabled(model.status == .stopping || model.status == .connecting || model.preparing)
            .accessibilityLabel(model.isActive ? "Dừng" : "Bắt đầu nghe")

            Text(statusText)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }
}

struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.title
            configuration.icon
        }
    }
}
