import SwiftUI

/// Search the messages of one chat. Searches what is loaded; "搜索更早的消息" pages back through the history first.
struct ChatSearchView: View {
    @ObservedObject var tl: TimelineModel
    var onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var term = ""
    @FocusState private var focused: Bool

    private func text(of i: ChatItem) -> String? {
        switch i.kind {
        case .text(let t), .emote(let t), .other(let t): return t
        case .file(_, let name, _, _): return name
        case .image(_, let cap, _, _): return cap
        default: return nil
        }
    }

    private var results: [ChatItem] {
        let t = term.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return [] }
        return tl.items.filter { text(of: $0)?.localizedCaseInsensitiveContains(t) == true }.reversed()
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("搜索聊天记录", text: $term)
                            .focused($focused)
                            .submitLabel(.search)
                        if !term.isEmpty {
                            Button { term = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                                .buttonStyle(.plain)
                        }
                    }
                }
                if !term.isEmpty {
                    Section("找到 \(results.count) 条") {
                        ForEach(results) { i in
                            Button {
                                dismiss()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { onPick(i.id) }
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(i.isOwn ? "我" : i.senderName).font(.caption.bold())
                                        Spacer()
                                        Text(i.time.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption2).foregroundStyle(.secondary)
                                    }
                                    Text(text(of: i) ?? "").lineLimit(3).foregroundStyle(.primary)
                                }
                            }
                        }
                    }
                }
                if !tl.historyComplete {
                    Section {
                        Button {
                            Task { await tl.loadAllHistory() }
                        } label: {
                            HStack {
                                if tl.loadingHistory { ProgressView(); Text("正在加载更早的消息…") }
                                else { Image(systemName: "clock.arrow.circlepath"); Text("搜索更早的消息") }
                            }
                        }
                        .disabled(tl.loadingHistory)
                    } footer: { Text("目前只搜索了已加载的消息。") }
                }
            }
            .navigationTitle("搜索聊天记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .onAppear { focused = true }
        }
    }
}
