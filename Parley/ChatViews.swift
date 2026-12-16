import SwiftUI
import PhotosUI
import QuickLook
import UniformTypeIdentifiers
import MatrixRustSDK

// MARK: - Chat screen

struct ChatContent: View {
    @StateObject private var tl: TimelineModel
    @EnvironmentObject var call: CallManager
    @ObservedObject private var settings = AppSettings.shared
    @State private var text = ""
    @State private var showFileImporter = false
    @State private var showEmoji = false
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
                            ItemView(item: item, tl: tl,
                                     onReply: { tl.editing = nil; tl.replyTo = $0; focused = true },
                                     onEdit: { startEdit($0) })
                                .id(item.id)
                        }
                    }
                    .padding(.horizontal, 10)
                }
                .onChange(of: tl.items.last?.id) { id in
                    if let id { withAnimation { proxy.scrollTo(id, anchor: .bottom) } }
                }
                .scrollDismissesKeyboard(.interactively)
                .onTapGesture { focused = false; showEmoji = false }
            }
            if tl.sending > 0 || tl.downloading {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(tl.downloading ? "正在下载…" : "正在发送文件…").font(.footnote).foregroundStyle(.secondary)
                }.padding(6)
            }
            Divider()
            if let r = tl.replyTo {
                banner(icon: "arrowshape.turn.up.left", title: "回复 \(r.senderName)", sub: previewText(r)) { tl.replyTo = nil }
            }
            if let e = tl.editing {
                banner(icon: "pencil", title: "编辑消息", sub: previewText(e)) { tl.editing = nil; text = "" }
            }
            composer
            if showEmoji {
                EmojiPanel(onPick: { text += $0 }, onDelete: { if !text.isEmpty { text.removeLast() } })
                    .transition(.move(edge: .bottom))
            }
        }
        .navigationTitle(tl.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if tl.isDirect, let peer = tl.peerUserId {
                    Button {
                        Task { await call.startCall(to: peer, name: tl.peerName, roomId: tl.roomId) }
                    } label: { Image(systemName: "phone") }
                }
            }
        }
        .task { await tl.start() }
        .onDisappear { tl.stop() }
        .onChange(of: focused) { f in if f { showEmoji = false } }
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

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 6) {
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
                withAnimation(.easeOut(duration: 0.2)) {
                    showEmoji.toggle()
                    if showEmoji { focused = false }
                }
            } label: {
                Image(systemName: showEmoji ? "keyboard" : "face.smiling").font(.title3).padding(8)
            }
            Button {
                let t = text; text = ""
                Task { await tl.send(text: t) }
            } label: {
                Image(systemName: tl.editing == nil ? "arrow.up.circle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 30))
            }
            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
    }

    private func banner(icon: String, title: String, sub: String, close: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.caption.bold())
                Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button(action: close) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(Color(.secondarySystemBackground))
    }

    private func previewText(_ i: ChatItem) -> String {
        switch i.kind {
        case .text(let t), .emote(let t), .other(let t), .system(let t): return t
        case .image: return "[图片]"
        case .file(_, let name, _, _): return "[文件] \(name)"
        default: return ""
        }
    }

    private func startEdit(_ i: ChatItem) {
        if case .text(let t) = i.kind {
            tl.replyTo = nil
            tl.editing = i
            text = t
            focused = true
        }
    }
}

// MARK: - A single message

struct ItemView: View {
    let item: ChatItem
    @ObservedObject var tl: TimelineModel
    var onReply: (ChatItem) -> Void
    var onEdit: (ChatItem) -> Void
    @ObservedObject private var settings = AppSettings.shared

    private static let quick = ["👍", "❤️", "😂", "😮", "😢", "🙏"]

    var body: some View {
        switch item.kind {
        case .date(let d):
            Text(d.formatted(date: .abbreviated, time: .omitted))
                .font(.caption).foregroundStyle(.secondary).padding(.vertical, 6)
        case .system(let s):
            Text(s).font(.caption).foregroundStyle(.secondary).padding(.vertical, 2)
                .multilineTextAlignment(.center)
        case .readMarker, .undecrypted:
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
                VStack(alignment: .leading, spacing: 6) {
                    if let r = item.reply {
                        HStack(spacing: 6) {
                            Rectangle().fill(item.isOwn ? Color.white.opacity(0.7) : Color.accentColor).frame(width: 2)
                            VStack(alignment: .leading, spacing: 0) {
                                if !r.sender.isEmpty { Text(r.sender).font(.caption.bold()) }
                                Text(r.text).font(.caption).lineLimit(2)
                            }
                        }
                        .frame(maxHeight: 40)
                        .opacity(0.85)
                    }
                    content
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(item.isOwn ? Color.accentColor : Color(.secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 16))
                .foregroundStyle(item.isOwn ? Color.white : Color.primary)
                .contextMenu { menu }
                if !item.reactions.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(item.reactions) { r in
                            Button { Task { await tl.toggleReaction(item, key: r.key) } } label: {
                                Text("\(r.key) \(r.count)").font(.caption)
                                    .padding(.horizontal, 7).padding(.vertical, 2)
                                    .background(r.mine ? Color.accentColor.opacity(0.25) : Color(.tertiarySystemBackground),
                                                in: Capsule())
                                    .overlay(Capsule().stroke(r.mine ? Color.accentColor : .clear, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                HStack(spacing: 4) {
                    Text(item.time.formatted(date: .omitted, time: .shortened))
                    if item.edited { Text("已编辑") }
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

    @ViewBuilder private var menu: some View {
        if item.eventId != nil {
            Menu {
                ForEach(Self.quick, id: \.self) { e in
                    Button(e) { Task { await tl.toggleReaction(item, key: e) } }
                }
            } label: { Label("表情回应", systemImage: "face.smiling") }
            Button { onReply(item) } label: { Label("回复", systemImage: "arrowshape.turn.up.left") }
        }
        if case .text(let t) = item.kind {
            Button { UIPasteboard.general.string = t } label: { Label("复制", systemImage: "doc.on.doc") }
            if item.isOwn && item.canEdit {
                Button { onEdit(item) } label: { Label("编辑", systemImage: "pencil") }
            }
        }
        if item.isOwn {
            Button(role: .destructive) { Task { await tl.redact(item) } } label: {
                Label("撤回", systemImage: "trash")
            }
        }
    }

    @ViewBuilder private var content: some View {
        let size = settings.chatFontSize
        switch item.kind {
        case .text(let t): Text(t).font(.system(size: size)).textSelection(.enabled)
        case .emote(let t): Text("* \(item.senderName) \(t)").font(.system(size: size)).italic()
        case .other(let t): Text(t).font(.system(size: size))
        case .image(let src, let cap, let w, let h):
            VStack(alignment: .leading, spacing: 4) {
                let ratio = (w != nil && h != nil && h! > 0) ? CGFloat(w!) / CGFloat(h!) : 1.3
                RemoteImageView(source: src)
                    .frame(width: 220, height: 220 / max(ratio, 0.4))
                    .onTapGesture {
                        Task { await tl.openFile(source: src, name: cap ?? "image.jpg", mime: "image/jpeg") }
                    }
                if let cap, !cap.isEmpty { Text(cap).font(.system(size: size)) }
            }
        case .file(let src, let name, let fsize, let mime):
            Button {
                Task { await tl.openFile(source: src, name: name, mime: mime) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "doc.fill").font(.title2)
                    VStack(alignment: .leading) {
                        Text(name).lineLimit(2).multilineTextAlignment(.leading)
                        if let fsize { Text(ByteCountFormatter.string(fromByteCount: Int64(fsize), countStyle: .file)).font(.caption) }
                    }
                }
                .foregroundStyle(item.isOwn ? Color.white : Color.primary)
            }
        default: EmptyView()
        }
    }
}

// MARK: - Emoji keyboard

struct EmojiPanel: View {
    var onPick: (String) -> Void
    var onDelete: () -> Void
    @State private var tab = 0

    private static func chars(_ s: String) -> [String] { s.map { String($0) } }

    static let sets: [(icon: String, items: [String])] = [
        ("😀", chars("😀😃😄😁😆😅🤣😂🙂🙃😉😊😇🥰😍🤩😘😗😚😙😋😛😜🤪😝🤑🤗🤭🤫🤔🤐🤨😐😑😶😏😒🙄😬😮‍💨🤥😌😔😪🤤😴😷🤒🤕🤢🤮🤧🥵🥶🥴😵🤯🤠🥳😎🤓🧐😕😟🙁😮😯😲😳🥺😦😧😨😰😥😢😭😱😖😣😞😓😩😫🥱😤😡😠🤬😈👿💀💩🤡👻👽🤖😺😸😹😻😼😽🙀😿😾")),
        ("👍", chars("👍👎👊✊🤛🤜🤞✌️🤟🤘👌🤌🤏👈👉👆👇☝️✋🤚🖐️🖖👋🤙💪🙏🤝👏🙌👐🤲🫶✍️💅🫡🙇🤷🤦💁🙅🙆🙋🧑‍💻🕺💃")),
        ("❤️", chars("❤️🧡💛💚💙💜🖤🤍🤎💔❣️💕💞💓💗💖💘💝💟💯💢💥💫💦💨💬💭💤🔥✨🌟⭐🎉🎊🎈🎁🏆🥇🎵🎶")),
        ("🐶", chars("🐶🐱🐭🐹🐰🦊🐻🐼🐨🐯🦁🐮🐷🐸🐵🙈🙉🙊🐔🐧🐦🐤🦆🦅🦉🦇🐺🐗🐴🦄🐝🐛🦋🐌🐞🐜🐢🐍🦎🐙🦑🦀🐠🐟🐬🐳🐋🦈🌸🌹🌻🌼🌷🌲🌴🍀")),
        ("🍎", chars("🍎🍐🍊🍋🍌🍉🍇🍓🫐🍈🍒🍑🥭🍍🥥🥝🍅🥑🥦🥕🌽🥔🍞🧀🍳🥞🥓🍔🍟🍕🌭🥪🌮🍜🍝🍣🍱🍤🍙🍚🍦🍩🍪🎂🍰🍫🍬☕🍵🍺🍻🥂🍷")),
        ("⚽", chars("⚽🏀🏈⚾🎾🏐🏉🎱🏓🏸🥊🎯🎮🎲🎸🎹🎬🎤🎧📱💻⌨️🖥️📷📚✏️📌📎✂️🔑🔒💡🔋⏰💰💳📈📉✅❌⚠️❓❗")),
        ("🚗", chars("🚗🚕🚌🚎🏎️🚓🚑🚒🚚🚲🛵🏍️✈️🚀🚁⛵🚢🚂🚇🏠🏢🏥🏫🏪⛪🗼🗽🌍🌙☀️⛅☁️🌧️⛈️❄️🌈🌊🔔"))
    ]

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 8), spacing: 6) {
                    ForEach(Array(Self.sets[tab].items.enumerated()), id: \.offset) { _, e in
                        Button { onPick(e) } label: { Text(e).font(.system(size: 28)) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 6).padding(.top, 8)
            }
            .frame(height: 220)
            Divider()
            HStack {
                ForEach(0..<Self.sets.count, id: \.self) { i in
                    Button { tab = i } label: {
                        Text(Self.sets[i].icon).font(.title3)
                            .padding(6)
                            .background(tab == i ? Color(.tertiarySystemBackground) : .clear, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity)
                }
                Button(action: onDelete) { Image(systemName: "delete.left").font(.title3).padding(6) }
                    .buttonStyle(.plain)
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
        }
        .background(Color(.systemBackground))
    }
}
