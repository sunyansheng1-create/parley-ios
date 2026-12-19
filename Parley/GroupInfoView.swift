import SwiftUI
import MatrixRustSDK

/// Group details: current members, and a friend picker to add people with one tap.
struct GroupInfoView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let room: Room
    let title: String
    var tl: TimelineModel? = nil

    struct Member: Identifiable {
        let id: String
        let name: String
        let avatarUrl: String?
        let invited: Bool
    }

    @State private var members: [Member] = []
    @State private var loading = true
    @State private var added: Set<String> = []
    @State private var busyId: String?
    @State private var term = ""
    @State private var results: [Person] = []
    @State private var error: String?

    private var memberIds: Set<String> { Set(members.map(\.id)).union(added) }

    var body: some View {
        NavigationStack {
            List {
                let friends = model.friends.filter {
                    term.isEmpty || ($0.displayName ?? "").localizedCaseInsensitiveContains(term)
                        || $0.userId.localizedCaseInsensitiveContains(term)
                }
                Section("添加成员（点击好友即可邀请）") {
                    if friends.isEmpty {
                        Text(term.isEmpty ? "你还没有好友，先去“添加朋友”吧。" : "没有匹配的好友").foregroundStyle(.secondary)
                    }
                    ForEach(friends, id: \.userId) { u in row(u) }
                }
                if !results.isEmpty {
                    Section("搜索结果") {
                        ForEach(results.filter { r in !friends.contains(where: { $0.userId == r.userId }) }, id: \.userId) { u in row(u) }
                    }
                }
                Section("群成员（\(members.count)）") {
                    if loading { ProgressView() }
                    ForEach(members) { m in
                        HStack {
                            AvatarView(url: m.avatarUrl, name: m.name, size: 34)
                            Text(m.name)
                            Spacer()
                            if m.invited { Text("已邀请").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
                if let tl { ChatClearSection(tl: tl) }
                if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            }
            .searchable(text: $term, prompt: "搜索好友或输入用户名")
            .onChange(of: term) { t in
                Task {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    guard t == term else { return }
                    results = t.isEmpty ? [] : await model.searchUsers(t).map(Person.init)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .task { await loadMembers() }
        }
    }

    @ViewBuilder private func row(_ u: Person) -> some View {
        let name = u.displayName ?? Config.shortName(u.userId)
        let isIn = memberIds.contains(u.userId)
        Button {
            Task { await add(u) }
        } label: {
            HStack {
                AvatarView(url: u.avatarUrl, name: name, size: 36)
                VStack(alignment: .leading) {
                    Text(name).foregroundStyle(.primary)
                    Text(Config.shortName(u.userId)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if busyId == u.userId {
                    ProgressView()
                } else if isIn {
                    Text(added.contains(u.userId) ? "已邀请" : "已在群里").font(.caption).foregroundStyle(.secondary)
                } else {
                    Image(systemName: "plus.circle.fill").foregroundStyle(Color.accentColor).font(.title3)
                }
            }
        }
        .disabled(isIn || busyId != nil)
    }

    private func add(_ u: Person) async {
        busyId = u.userId
        defer { busyId = nil }
        do {
            try await model.invite(userId: u.userId, to: room)
            added.insert(u.userId)
            error = nil
        } catch {
            self.error = "邀请失败：\(error.localizedDescription)"
        }
    }

    private func loadMembers() async {
        defer { loading = false }
        guard let it = try? await room.members() else { return }
        var out: [Member] = []
        while let chunk = it.nextChunk(chunkSize: 100) {
            for m in chunk {
                switch m.membership {
                case .join, .invite:
                    out.append(Member(id: m.userId, name: m.displayName ?? Config.shortName(m.userId),
                                      avatarUrl: m.avatarUrl, invited: m.membership == .invite))
                default: break
                }
            }
        }
        members = out
    }
}
