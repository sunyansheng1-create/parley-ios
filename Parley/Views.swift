import SwiftUI
import PhotosUI
import QuickLook
import UniformTypeIdentifiers
import MatrixRustSDK
import UserNotifications

// MARK: - Root

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var call: CallManager

    var body: some View {
        Group {
            switch model.phase {
            case .launching:
                ProgressView("Parley").progressViewStyle(.circular)
            case .loggedOut:
                LoginView()
            case .loggedIn:
                RoomListView()
            }
        }
        .fullScreenCover(isPresented: Binding(get: { call.phase != .idle }, set: { _ in })) {
            CallScreen()
        }
        .alert("提示", isPresented: Binding(get: { call.alertMessage != nil }, set: { if !$0 { call.alertMessage = nil } })) {
            Button("好") { call.alertMessage = nil }
        } message: { Text(call.alertMessage ?? "") }
    }
}

// MARK: - Login

struct CheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                .foregroundStyle(configuration.isOn ? Color.accentColor : .secondary)
                .font(.title3)
                .onTapGesture { configuration.isOn.toggle() }
            configuration.label
            Spacer(minLength: 0)
        }
    }
}

struct LoginView: View {
    @EnvironmentObject var model: AppModel
    @State private var username = ""
    @State private var password = ""
    @State private var confirm = ""
    @State private var registering = false
    @State private var agreed = false

    private var nameOK: Bool {
        let n = username.trimmingCharacters(in: .whitespaces).lowercased()
        return n.range(of: "^[a-z0-9._-]{3,24}$", options: .regularExpression) != nil
    }
    private var canSubmit: Bool {
        if model.isBusy || username.isEmpty || password.isEmpty { return false }
        if registering { return agreed && nameOK && password.count >= 8 && password == confirm }
        return true
    }
    private var hint: String? {
        guard registering else { return nil }
        if !username.isEmpty && !nameOK { return "用户名为 3-24 位小写字母、数字或 . _ -" }
        if !password.isEmpty && password.count < 8 { return "密码至少 8 位" }
        if !confirm.isEmpty && confirm != password { return "两次输入的密码不一致" }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Spacer(minLength: 40)
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(.tint)
                Text("Parley").font(.largeTitle.bold())
                Text(registering ? "创建新账号" : "即时沟通").foregroundStyle(.secondary)
                VStack(spacing: 12) {
                    TextField(registering ? "用户名（好友用它来找你）" : "用户名", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.username)
                        .padding().background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                    SecureField(registering ? "密码（至少 8 位）" : "密码", text: $password)
                        .textContentType(registering ? .newPassword : .password)
                        .padding().background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                    if registering {
                        SecureField("再次输入密码", text: $confirm)
                            .textContentType(.newPassword)
                            .padding().background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
                if registering {
                    Toggle(isOn: $agreed) {
                        Text("我已阅读并同意[《用户协议》](https://im.koifortune.top/terms.html)和[《隐私政策》](https://im.koifortune.top/privacy.html)，承诺不发布违法、骚扰或低俗内容。")
                            .font(.footnote)
                    }
                    .toggleStyle(CheckboxStyle())
                }
                if let h = hint {
                    Text(h).font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.center)
                }
                if let e = model.loginError {
                    Text(e).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                }
                Button {
                    Task {
                        if registering { await model.register(username: username, password: password) }
                        else { await model.login(username: username, password: password) }
                    }
                } label: {
                    Group {
                        if model.isBusy { ProgressView() } else { Text(registering ? "注册并登录" : "登录").bold() }
                    }
                    .frame(maxWidth: .infinity).padding()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSubmit)
                Button(registering ? "已有账号？去登录" : "没有账号？免费注册") {
                    registering.toggle()
                    model.loginError = nil
                    confirm = ""
                }
                .font(.subheadline)
                Spacer(minLength: 40)
            }
            .padding(28)
        }
        .scrollDismissesKeyboard(.interactively)
    }
}

// MARK: - Room list

struct RoomListView: View {
    @EnvironmentObject var model: AppModel
    @State private var path: [String] = []
    @State private var showNew = false
    @State private var showAdd = false
    @State private var showSettings = false
    @State private var query = ""
    @ObservedObject private var settings = AppSettings.shared

    private var shownRooms: [RoomSummary] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return model.rooms }
        _ = settings.contactRev
        return model.rooms.filter { r in
            r.name.localizedCaseInsensitiveContains(q)
                || r.lastMessage.localizedCaseInsensitiveContains(q)
                || r.heroIds.contains { ($0.localizedCaseInsensitiveContains(q)) || (settings.nickname(for: $0)?.localizedCaseInsensitiveContains(q) ?? false) }
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if !model.syncState.isEmpty && model.syncState != "running" && model.rooms.isEmpty {
                    HStack { ProgressView(); Text("正在同步…").foregroundStyle(.secondary) }
                }
                if ["offline", "error", "terminated"].contains(model.syncState) && !model.rooms.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "wifi.exclamationmark")
                        Text("网络不可用，正在尝试重新连接…").font(.footnote)
                    }
                    .foregroundStyle(.orange)
                }
                if !query.isEmpty && shownRooms.isEmpty {
                    Text("没有找到匹配的聊天").foregroundStyle(.secondary)
                }
                ForEach(shownRooms) { r in
                    if r.isInvite {
                        InviteRow(room: r)
                    } else {
                        NavigationLink(value: r.id) { RoomRow(room: r) }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    Task { await model.leaveRoom(roomId: r.id) }
                                } label: { Label("退出", systemImage: "rectangle.portrait.and.arrow.right") }
                                Button {
                                    Task { await model.setMuted(roomId: r.id, muted: !r.isMuted) }
                                } label: { Label(r.isMuted ? "取消静音" : "静音", systemImage: r.isMuted ? "bell" : "bell.slash") }
                                    .tint(.orange)
                            }
                            .swipeActions(edge: .leading) {
                                Button {
                                    Task { await model.setFavourite(roomId: r.id, favourite: !r.isFavourite) }
                                } label: { Label(r.isFavourite ? "取消置顶" : "置顶", systemImage: r.isFavourite ? "pin.slash" : "pin") }
                                    .tint(.blue)
                            }
                    }
                }
            }
            .listStyle(.plain)
            .searchable(text: $query, prompt: "搜索聊天或联系人")
            .navigationTitle("Parley")
            .navigationDestination(for: String.self) { id in
                ChatView(roomId: id)
            }
            .onChange(of: model.rooms) { rooms in
                // App-icon badge = unread messages in chats that are not muted, plus pending invites.
                let n = rooms.reduce(0) { $0 + ($1.isInvite ? 1 : ($1.isMuted ? 0 : $1.unread)) }
                Task { try? await UNUserNotificationCenter.current().setBadgeCount(n) }
            }
            .onChange(of: path) { p in
                ActiveChat.roomId = p.last
                if p.isEmpty { ActiveChat.title = ""; ActiveChat.isDirect = false }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { showNew = true } label: { Label("发起群聊", systemImage: "person.2") }
                        Button { showAdd = true } label: { Label("添加朋友", systemImage: "person.badge.plus") }
                    } label: { Image(systemName: "plus.circle") }
                }
            }
            .sheet(isPresented: $showAdd) {
                AddFriendView { id in
                    showAdd = false
                    path = [id]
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
    @ObservedObject private var settings = AppSettings.shared
    private var title: String {
        _ = settings.contactRev
        if room.isDirect, let n = room.heroIds.compactMap({ settings.nickname(for: $0) }).first { return n }
        return room.name
    }
    var body: some View {
        HStack(spacing: 12) {
            AvatarView(url: room.avatarUrl, name: room.name, size: 48)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    if room.isFavourite { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary) }
                    Text(title).font(.headline).lineLimit(1)
                    if room.isMuted { Image(systemName: "bell.slash.fill").font(.caption2).foregroundStyle(.secondary) }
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
                            .background(room.isMuted ? Color.gray : Color.accentColor, in: Capsule())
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
    func clear() { cache.removeAllObjects() }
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

// MARK: - Add friend

struct AddFriendView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var onOpen: (String) -> Void

    @State private var name = ""
    @State private var found: UserProfile?
    @State private var searching = false
    @State private var notFound = false
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("输入对方的用户名", text: $name)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .focused($focused)
                            .onSubmit { Task { await search() } }
                        if !name.isEmpty {
                            Button { name = ""; found = nil; notFound = false } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }.buttonStyle(.plain)
                        }
                    }
                    Button { Task { await search() } } label: {
                        HStack {
                            Spacer()
                            if searching { ProgressView() } else { Text("搜索").bold() }
                            Spacer()
                        }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || searching)
                } footer: {
                    Text("直接输入好友的用户名即可，比如 alice。")
                }

                if let u = found {
                    Section {
                        HStack(spacing: 14) {
                            AvatarView(url: u.avatarUrl, name: u.displayName ?? Config.shortName(u.userId), size: 56)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(u.displayName ?? Config.shortName(u.userId)).font(.headline)
                                Text("用户名：\(Config.shortName(u.userId))").font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                        Button {
                            Task { await chat(with: u) }
                        } label: {
                            HStack {
                                Spacer()
                                if busy { ProgressView() } else { Text("发消息").bold() }
                                Spacer()
                            }
                        }
                        .disabled(busy)
                    }
                } else if notFound {
                    Section { Text("没有找到「\(name.trimmingCharacters(in: .whitespaces))」，请检查用户名是否正确。").foregroundStyle(.secondary) }
                }
                if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            }
            .navigationTitle("添加朋友")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .onAppear { focused = true }
        }
    }

    private func search() async {
        let t = name.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        searching = true; found = nil; notFound = false; error = nil
        defer { searching = false }
        if let u = await model.lookupUser(t) { found = u } else { notFound = true }
    }

    private func chat(with u: UserProfile) async {
        busy = true; defer { busy = false }
        do { onOpen(try await model.openDirectChat(with: u.userId)) }
        catch { self.error = "打开聊天失败：\(error.localizedDescription)" }
    }
}

// MARK: - New chat

struct NewChatView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var onOpen: (String) -> Void

    @State private var term = ""
    @State private var results: [UserProfile] = []
    @State private var selected: [Person] = []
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
                                Text(u.displayName ?? Config.shortName(u.userId))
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
                let friendList = model.friends.filter {
                    term.isEmpty || ($0.displayName ?? "").localizedCaseInsensitiveContains(term)
                        || $0.userId.localizedCaseInsensitiveContains(term)
                }
                if !friendList.isEmpty {
                    Section("我的好友（点击选择）") {
                        ForEach(friendList, id: \.userId) { u in
                            Button {
                                if let i = selected.firstIndex(where: { $0.userId == u.userId }) { selected.remove(at: i) }
                                else { selected.append(u) }
                            } label: {
                                HStack {
                                    AvatarView(url: u.avatarUrl, name: u.displayName ?? Config.shortName(u.userId), size: 36)
                                    Text(u.displayName ?? Config.shortName(u.userId)).foregroundStyle(.primary)
                                    Spacer()
                                    if selected.contains(where: { $0.userId == u.userId }) {
                                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                                    } else {
                                        Image(systemName: "circle").foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                if !results.isEmpty {
                Section("搜索结果") {
                    ForEach(results, id: \.userId) { u in
                        Button {
                            if !selected.contains(where: { $0.userId == u.userId }) { selected.append(Person(u)) }
                        } label: {
                            HStack {
                                AvatarView(url: u.avatarUrl, name: u.displayName ?? Config.shortName(u.userId), size: 36)
                                VStack(alignment: .leading) {
                                    Text(u.displayName ?? Config.shortName(u.userId)).foregroundStyle(.primary)
                                    Text(Config.shortName(u.userId)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                }
                if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            }
            .searchable(text: $term, prompt: "搜索好友或输入用户名")
            .onChange(of: term) { t in
                Task {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    guard t == term else { return }
                    results = await model.searchUsers(t)
                }
            }
            .navigationTitle("发起群聊")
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

