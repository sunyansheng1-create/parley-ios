import SwiftUI
import PhotosUI
import QuickLook
import UniformTypeIdentifiers
import MatrixRustSDK

// MARK: - Root

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        switch model.phase {
        case .launching:
            ProgressView("Parley").progressViewStyle(.circular)
        case .loggedOut:
            LoginView()
        case .loggedIn:
            RoomListView()
        }
    }
}

// MARK: - Login

struct LoginView: View {
    @EnvironmentObject var model: AppModel
    @State private var username = ""
    @State private var password = ""

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .font(.system(size: 64))
                .foregroundStyle(.tint)
            Text("Parley").font(.largeTitle.bold())
            Text("内部沟通").foregroundStyle(.secondary)
            VStack(spacing: 12) {
                TextField("用户名", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.username)
                    .padding().background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                SecureField("密码", text: $password)
                    .textContentType(.password)
                    .padding().background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            }
            if let e = model.loginError {
                Text(e).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
            }
            Button {
                Task { await model.login(username: username, password: password) }
            } label: {
                Group {
                    if model.isBusy { ProgressView() } else { Text("登录").bold() }
                }
                .frame(maxWidth: .infinity).padding()
            }
            .buttonStyle(.borderedProminent)
            .disabled(username.isEmpty || password.isEmpty || model.isBusy)
            Spacer()
        }
        .padding(28)
    }
}

// MARK: - Room list

struct RoomListView: View {
    @EnvironmentObject var model: AppModel
    @State private var path: [String] = []
    @State private var showNew = false
    @State private var showSettings = false

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if !model.syncState.isEmpty && model.syncState != "running" && model.rooms.isEmpty {
                    HStack { ProgressView(); Text("正在同步…").foregroundStyle(.secondary) }
                }
                ForEach(model.rooms) { r in
                    if r.isInvite {
                        InviteRow(room: r)
                    } else {
                        NavigationLink(value: r.id) { RoomRow(room: r) }
                            .swipeActions {
                                Button(role: .destructive) {
                                    Task { await model.leaveRoom(roomId: r.id) }
                                } label: { Label("退出", systemImage: "rectangle.portrait.and.arrow.right") }
                            }
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle("Parley")
            .navigationDestination(for: String.self) { id in
                ChatView(roomId: id)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showNew = true } label: { Image(systemName: "square.and.pencil") }
                }
            }
            .sheet(isPresented: $showNew) {
                NewChatView { id in
                    showNew = false
                    path = [id]
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .onReceive(NotificationCenter.default.publisher(for: .openRoom)) { n in
                if let id = n.object as? String { path = [id] }
            }
        }
    }
}

struct RoomRow: View {
    let room: RoomSummary
    var body: some View {
        HStack(spacing: 12) {
            AvatarView(url: room.avatarUrl, name: room.name, size: 48)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(room.name).font(.headline).lineLimit(1)
                    Spacer()
                    if let t = room.timestamp {
                        Text(shortTime(t)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Text(room.lastMessage).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    if room.unread > 0 {
                        Text("\(room.unread)").font(.caption2.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Color.accentColor, in: Capsule())
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct InviteRow: View {
    @EnvironmentObject var model: AppModel
    let room: RoomSummary
    var body: some View {
        HStack(spacing: 12) {
            AvatarView(url: room.avatarUrl, name: room.name, size: 48)
            VStack(alignment: .leading) {
                Text(room.name).font(.headline)
                Text("邀请你加入").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Button("接受") { Task { await model.acceptInvite(roomId: room.id) } }
                .buttonStyle(.borderedProminent)
            Button("拒绝") { Task { await model.declineInvite(roomId: room.id) } }
                .buttonStyle(.bordered)
        }
    }
}

func shortTime(_ d: Date) -> String {
    let f = DateFormatter()
    if Calendar.current.isDateInToday(d) { f.dateFormat = "HH:mm" }
    else if Calendar.current.isDateInYesterday(d) { return "昨天" }
    else { f.dateFormat = "M/d" }
    return f.string(from: d)
}

// MARK: - Avatar & media

@MainActor
final class MediaCache {
    static let shared = MediaCache()
    private let cache = NSCache<NSString, UIImage>()

    func image(key: String) -> UIImage? { cache.object(forKey: key as NSString) }
    func store(_ img: UIImage, key: String) { cache.setObject(img, forKey: key as NSString) }
}

struct AvatarView: View {
    @EnvironmentObject var model: AppModel
    let url: String?
    let name: String
    var size: CGFloat = 40
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Circle().fill(color(for: name))
                Text(String(name.trimmingCharacters(in: CharacterSet(charactersIn: "@#")).prefix(1)).uppercased())
                    .font(.system(size: size * 0.45, weight: .semibold)).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .task(id: url) {
            guard let url, let client = model.client else { return }
            if let c = MediaCache.shared.image(key: "av:" + url) { image = c; return }
            guard let src = try? MediaSource.fromUrl(url: url) else { return }
            if let d = try? await client.getMediaThumbnail(mediaSource: src, width: UInt64(size * 3), height: UInt64(size * 3), animated: false),
               let img = UIImage(data: d) {
                MediaCache.shared.store(img, key: "av:" + url)
                image = img
            }
        }
    }

    private func color(for s: String) -> Color {
        let palette: [Color] = [.blue, .green, .orange, .purple, .pink, .teal, .indigo, .brown]
        return palette[abs(s.hashValue) % palette.count]
    }
}

struct RemoteImageView: View {
    @EnvironmentObject var model: AppModel
    let source: MediaSource
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else if failed {
                Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .task {
            let key = "img:" + source.url()
            if let c = MediaCache.shared.image(key: key) { image = c; return }
            guard let client = model.client else { return }
            if let d = try? await client.getMediaThumbnail(mediaSource: source, width: 800, height: 800, animated: false),
               let img = UIImage(data: d) {
                MediaCache.shared.store(img, key: key)
                image = img
            } else if let d = try? await client.getMediaContent(mediaSource: source, progressWatcher: nil),
                      let img = UIImage(data: d) {
                MediaCache.shared.store(img, key: key)
                image = img
            } else {
                failed = true
            }
        }
    }
}

// MARK: - Chat

struct ChatView: View {
    @EnvironmentObject var model: AppModel
    let roomId: String
    var body: some View {
        if let room = model.room(id: roomId), let client = model.client {
            ChatContent(room: room, client: client)
        } else {
            ProgressView()
        }
    }
}

struct ChatContent: View {
    @StateObject private var tl: TimelineModel
    @State private var text = ""
    @State private var showFileImporter = false
    @State private var photoItem: PhotosPickerItem?
    @FocusState private var focused: Bool

    init(room: Room, client: Client) {
        _tl = StateObject(wrappedValue: TimelineModel(room: room, client: client))
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 6) {
                        Button("加载更早的消息") { Task { await tl.loadMore() } }
                            .font(.footnote).padding(.vertical, 6)
                        ForEach(tl.items) { item in
                            ItemView(item: item, tl: tl).id(item.id)
                        }
                    }
                    .padding(.horizontal, 10)
                }
                .onChange(of: tl.items.last?.id) { id in
                    if let id { withAnimation { proxy.scrollTo(id, anchor: .bottom) } }
                }
                .scrollDismissesKeyboard(.interactively)
            }
            if tl.sending > 0 || tl.downloading {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(tl.downloading ? "正在下载…" : "正在发送文件…").font(.footnote).foregroundStyle(.secondary)
                }.padding(6)
            }
            Divider()
            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    Button { showFileImporter = true } label: { Label("文件", systemImage: "doc") }
                } label: {
                    Image(systemName: "paperclip").font(.title3).padding(8)
                }
                PhotosPicker(selection: $photoItem, matching: .images) {
                    Image(systemName: "photo").font(.title3).padding(8)
                }
                TextField("消息", text: $text, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($focused)
                    .padding(8)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
                Button {
                    let t = text; text = ""
                    Task { await tl.send(text: t) }
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 30))
                }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(8)
        }
        .navigationTitle(tl.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await tl.start() }
        .onDisappear { tl.stop() }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { res in
            if case .success(let urls) = res {
                Task { for u in urls { await tl.sendFile(url: u) } }
            }
        }
        .onChange(of: photoItem) { item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    let type = item.supportedContentTypes.first
                    let ext = type?.preferredFilenameExtension ?? "jpg"
                    let mime = type?.preferredMIMEType ?? "image/jpeg"
                    await tl.sendImageData(data, filename: "IMG_\(Int(Date().timeIntervalSince1970)).\(ext)", mime: mime)
                }
                photoItem = nil
            }
        }
        .quickLookPreview($tl.previewURL)
        .alert("提示", isPresented: Binding(get: { tl.error != nil }, set: { if !$0 { tl.error = nil } })) {
            Button("好") { tl.error = nil }
        } message: { Text(tl.error ?? "") }
    }
}

struct ItemView: View {
    let item: ChatItem
    @ObservedObject var tl: TimelineModel

    var body: some View {
        switch item.kind {
        case .date(let d):
            Text(d.formatted(date: .abbreviated, time: .omitted))
                .font(.caption).foregroundStyle(.secondary).padding(.vertical, 6)
        case .system(let s):
            Text(s).font(.caption).foregroundStyle(.secondary).padding(.vertical, 2)
        case .readMarker:
            EmptyView()
        default:
            bubble
        }
    }

    private var bubble: some View {
        HStack(alignment: .bottom, spacing: 6) {
            if item.isOwn { Spacer(minLength: 48) }
            VStack(alignment: item.isOwn ? .trailing : .leading, spacing: 2) {
                if !item.isOwn {
                    Text(item.senderName).font(.caption).foregroundStyle(.secondary)
                }
                content
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(item.isOwn ? Color.accentColor : Color(.secondarySystemBackground),
                                in: RoundedRectangle(cornerRadius: 16))
                    .foregroundStyle(item.isOwn ? Color.white : Color.primary)
                    .contextMenu {
                        if case .text(let t) = item.kind {
                            Button { UIPasteboard.general.string = t } label: { Label("复制", systemImage: "doc.on.doc") }
                        }
                        if item.isOwn {
                            Button(role: .destructive) { Task { await tl.redact(item) } } label: {
                                Label("撤回", systemImage: "trash")
                            }
                        }
                    }
                HStack(spacing: 4) {
                    Text(item.time.formatted(date: .omitted, time: .shortened))
                    if item.state == "sending" { Image(systemName: "clock") }
                    if item.state == "failed" {
                        Button { Task { await tl.retry(item) } } label: {
                            Label("发送失败，点击重试", systemImage: "exclamationmark.circle").foregroundStyle(.red)
                        }
                    }
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
            if !item.isOwn { Spacer(minLength: 48) }
        }
    }

    @ViewBuilder private var content: some View {
        switch item.kind {
        case .text(let t): Text(t).textSelection(.enabled)
        case .emote(let t): Text("* \(item.senderName) \(t)").italic()
        case .other(let t): Text(t)
        case .image(let src, let cap, let w, let h):
            VStack(alignment: .leading, spacing: 4) {
                let ratio = (w != nil && h != nil && h! > 0) ? CGFloat(w!) / CGFloat(h!) : 1.3
                RemoteImageView(source: src)
                    .frame(width: 220, height: 220 / max(ratio, 0.4))
                    .onTapGesture {
                        Task { await tl.openFile(source: src, name: cap ?? "image.jpg", mime: "image/jpeg") }
                    }
                if let cap, !cap.isEmpty { Text(cap) }
            }
        case .file(let src, let name, let size, let mime):
            Button {
                Task { await tl.openFile(source: src, name: name, mime: mime) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "doc.fill").font(.title2)
                    VStack(alignment: .leading) {
                        Text(name).lineLimit(2).multilineTextAlignment(.leading)
                        if let size { Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)).font(.caption) }
                    }
                }
                .foregroundStyle(item.isOwn ? Color.white : Color.primary)
            }
        default: EmptyView()
        }
    }
}

// MARK: - New chat

struct NewChatView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var onOpen: (String) -> Void

    @State private var term = ""
    @State private var results: [UserProfile] = []
    @State private var selected: [UserProfile] = []
    @State private var groupName = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if selected.count > 0 {
                    Section("已选择（\(selected.count)）") {
                        ForEach(selected, id: \.userId) { u in
                            HStack {
                                Text(u.displayName ?? u.userId)
                                Spacer()
                                Button { selected.removeAll { $0.userId == u.userId } } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                }
                            }
                        }
                        if selected.count > 1 {
                            TextField("群聊名称", text: $groupName)
                        }
                    }
                }
                Section("搜索结果") {
                    ForEach(results, id: \.userId) { u in
                        Button {
                            if !selected.contains(where: { $0.userId == u.userId }) { selected.append(u) }
                        } label: {
                            HStack {
                                AvatarView(url: u.avatarUrl, name: u.displayName ?? u.userId, size: 36)
                                VStack(alignment: .leading) {
                                    Text(u.displayName ?? u.userId).foregroundStyle(.primary)
                                    Text(u.userId).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            }
            .searchable(text: $term, prompt: "搜索用户")
            .onChange(of: term) { t in
                Task {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    guard t == term else { return }
                    results = await model.searchUsers(t)
                }
            }
            .navigationTitle("发起聊天")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(selected.count > 1 ? "创建群聊" : "开始聊天") { Task { await go() } }
                        .disabled(selected.isEmpty || busy || (selected.count > 1 && groupName.isEmpty))
                }
            }
        }
    }

    private func go() async {
        busy = true; defer { busy = false }
        do {
            let id: String
            if selected.count == 1 {
                id = try await model.openDirectChat(with: selected[0].userId)
            } else {
                id = try await model.createGroup(name: groupName, members: selected.map(\.userId))
            }
            onOpen(id)
        } catch {
            self.error = "创建失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("账号") {
                    LabeledContent("名称", value: model.displayName)
                    LabeledContent("用户 ID", value: model.userId)
                    LabeledContent("服务器", value: Config.homeserver.replacingOccurrences(of: "https://", with: ""))
                }
                Section("状态") {
                    LabeledContent("同步", value: model.syncState.isEmpty ? "-" : model.syncState)
                    LabeledContent("推送", value: model.pushStatus.isEmpty ? "未注册" : model.pushStatus)
                }
                Section {
                    Button("退出登录", role: .destructive) {
                        Task { await model.logout(); dismiss() }
                    }
                }
                Section {
                    LabeledContent("版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}
