import SwiftUI

struct HistoryView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var sessions: [SessionSummary] = []

    var body: some View {
        NavigationStack {
            List {
                if sessions.isEmpty {
                    Text("Chưa có cuộc hội thoại nào.").foregroundStyle(.secondary)
                }
                ForEach(sessions, id: \.id) { s in
                    NavigationLink {
                        HistoryDetailView(summary: s)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(s.preview.isEmpty ? "(trống)" : s.preview).lineLimit(2)
                            HStack {
                                Text("\(Lang.flag(s.langA))⇄\(Lang.flag(s.langB))")
                                Text(Self.dateText(s.startedMs))
                                Text("· \(s.turnCount) câu · \(s.engine)")
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { idx in
                    for i in idx { try? deleteSession(dir: AppSettings.historyDir, id: sessions[i].id) }
                    reload()
                }
            }
            .navigationTitle("Lịch sử")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Đóng") { dismiss() } }
            }
            .onAppear(perform: reload)
        }
    }

    private func reload() {
        sessions = listSessions(dir: AppSettings.historyDir)
    }

    static func dateText(_ ms: UInt64) -> String {
        let d = Date(timeIntervalSince1970: Double(ms) / 1000)
        return d.formatted(date: .abbreviated, time: .shortened)
    }
}

struct HistoryDetailView: View {
    let summary: SessionSummary
    @State private var turns: [TurnView] = []
    @State private var exportText = ""

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(turns, id: \.id) { TurnBubble(turn: $0) }
            }
            .padding()
        }
        .navigationTitle(HistoryView.dateText(summary.startedMs))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !exportText.isEmpty {
                ShareLink(item: exportText) { Image(systemName: "square.and.arrow.up") }
            }
        }
        .onAppear {
            if let d = try? loadSession(dir: AppSettings.historyDir, id: summary.id) {
                turns = d.turns.filter { !$0.empty }
            }
            exportText = (try? exportSessionText(dir: AppSettings.historyDir, id: summary.id)) ?? ""
        }
    }
}
