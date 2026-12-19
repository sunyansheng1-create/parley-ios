import SwiftUI
import PhotosUI
import QuickLook
import UniformTypeIdentifiers
import MatrixRustSDK
import CoreLocation

// MARK: - Chat screen

struct ChatContent: View {
    @StateObject private var tl: TimelineModel
    @EnvironmentObject var call: CallManager
    @ObservedObject private var settings = AppSettings.shared
    @State private var text = ""
    @State private var showFileImporter = false
    @State private var showEmoji = false
    @State private var showPlus = false
    @State private var showCamera = false
    @StateObject private var locator = OneShotLocation()
    @State private var photoItem: PhotosPickerItem?
    @FocusState private var focused: Bool
    @State private var voiceMode = false
    @State private var micAllowed = false
    @State private var holding = false
    @State private var showGroupInfo = false
    @State private var alertMode: MsgAlert = .sound
    @State private var editTarget: EditTarget?
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismissChat
    @State private var atBottom = true
    @State private var newCount = 0
    @State private var scrollTarget: String?
    @State private var highlightId: String?
    @State private var showSearch = false
    @State private var profileTarget: ProfileTarget?
    @State private var selecting = false
    @State private var selected: Set<String> = []
    @State private var forwardReq: ForwardRequest?
    @State private var askBulkDelete = false
    @StateObject private var recorder = VoiceRecorder()
    @ObservedObject private var voicePlayer = VoicePlayer.shared
    let room: Room

    init(room: Room, client: Client) {
        self.room = room
        _tl = StateObject(wrappedValue: TimelineModel(room: room, client: client))
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 6) {
                        if !tl.historyComplete {
                            Button("加载更早的消息") { Task { await loadOlder(proxy, force: true) } }
                                .font(.footnote).padding(.vertical, 6)
                                .onAppear { Task { await loadOlder(proxy, force: false) } }     // reaching the top loads the next page
                        }
                        ForEach(tl.items) { item in
                            HStack(spacing: 6) {
                                if selecting {
                                    Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(selected.contains(item.id) ? Color.accentColor : Color.secondary)
                                        .opacity(isSelectable(item) ? 1 : 0)
                                }
                                ItemView(item: item, tl: tl,
                                         onReply: { tl.editing = nil; tl.replyTo = $0; focused = true },
                                         onEdit: { startEdit($0) },
                                         onProfile: { i in
                                             guard !i.isOwn, !i.sender.isEmpty else { return }
                                             profileTarget = ProfileTarget(userId: i.sender, name: i.senderName,
                                                                           isDirectPeer: tl.isDirect)
                                         },
                                         onForward: { forwardReq = ForwardRequest(items: [$0], merged: false) },
                                         onSelect: { i in selecting = true; selected = [i.id]; focused = false })
                            }
                            .overlay {
                                if selecting {
                                    Color.clear.contentShape(Rectangle())
                                        .onTapGesture { toggleSelect(item) }
                                }
                            }
                            .background(highlightId == item.id ? Color.yellow.opacity(0.3) : Color.clear)
                            .id(item.id)
                        }
                        // The sentinel is what we scroll to: scrolling to the last bubble itself would stop
                        // short of it, the sentinel would stay off-screen and "at bottom" would never be true.
                        Color.clear.frame(height: 20)
                            .id("bottom-sentinel")
                            .onAppear { atBottom = true; newCount = 0 }
                            .onDisappear { atBottom = false }
                    }
                    .padding(.horizontal, 10)
                }
                .onChange(of: tl.items.last?.id) { id in
                    guard id != nil, let last = tl.items.last else { return }
                    if atBottom || last.isOwn {
                        scrollToBottom(proxy)
                    } else if !last.isOwn {
                        switch last.kind {
                        case .system, .date, .readMarker, .undecrypted: break
                        default: newCount += 1
                        }
                    }
                }
                .onChange(of: scrollTarget) { t in
                    guard let t else { return }
                    withAnimation { proxy.scrollTo(t, anchor: .center) }
                    highlightId = t
                    scrollTarget = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { if highlightId == t { highlightId = nil } }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !atBottom {
                        Button {
                            scrollToBottom(proxy)
                            newCount = 0
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "chevron.down")
                                if newCount > 0 { Text("\(newCount) 条新消息").font(.footnote.bold()) }
                            }
                            .padding(.horizontal, newCount > 0 ? 14 : 11).padding(.vertical, 9)
                            .background(newCount > 0 ? Color.accentColor : Color(.secondarySystemBackground), in: Capsule())
                            .foregroundStyle(newCount > 0 ? Color.white : Color.primary)
                            .shadow(radius: 3, y: 1)
                        }
                        .padding(12)
                        .transition(.scale.combined(with: .opacity))
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if !tl.typingText.isEmpty {
                        Text(tl.typingText)
                            .font(.caption).foregroundStyle(.secondary)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(10)
                            .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.15), value: atBottom)
                .animation(.easeOut(duration: 0.15), value: tl.typingText)
                .scrollDismissesKeyboard(.interactively)
                .onTapGesture { focused = false; showEmoji = false; showPlus = false }
                .onChange(of: focused) { f in
                    // keep the newest message in view when the keyboard slides up
                    if f && atBottom { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { scrollToBottom(proxy) } }
                }
            }
            if tl.sending > 0 || tl.downloading {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(tl.downloading ? "正在下载…" : "正在发送文件…").font(.footnote).foregroundStyle(.secondary)
                }.padding(6)
            }
            Divider()
            if selecting {
                selectionBar
            } else {
                if let r = tl.replyTo {
                    banner(icon: "arrowshape.turn.up.left", title: "回复 \(r.senderName)", sub: previewText(r)) { tl.replyTo = nil }
                }
                if let e = tl.editing {
                    banner(icon: "pencil", title: "编辑消息", sub: previewText(e)) { tl.editing = nil; text = "" }
                }
                composer
                if showPlus {
                    plusPanel.transition(.move(edge: .bottom))
                }
                if showEmoji {
                    EmojiPanel(onPick: { text += $0 }, onDelete: { if !text.isEmpty { text.removeLast() } })
                        .transition(.move(edge: .bottom))
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { await tl.markRead() }
        }
        .sheet(item: $forwardReq) { req in
            ForwardPickerView(count: req.items.count, merged: req.merged) { ids in
                let title = tl.isDirect ? "\(model.displayName.isEmpty ? "我" : model.displayName) 与 \(displayTitle)" : tl.title
                selecting = false; selected = []
                Task {
                    tl.error = await Forwarder.forward(items: req.items, merged: req.merged, sourceTitle: title,
                                                       to: ids, from: tl, model: model)
                }
            }
        }
        .confirmationDialog("删除所选消息", isPresented: $askBulkDelete, titleVisibility: .visible) {
            Button("仅为我删除", role: .destructive) {
                tl.deleteForMe(selectedItems); selecting = false; selected = []
            }
            if !selectedItems.isEmpty && selectedItems.allSatisfy({ $0.isOwn }) || tl.isDirect {
                Button("为所有人删除", role: .destructive) {
                    let list = selectedItems
                    selecting = false; selected = []
                    Task { tl.error = await tl.deleteSelectedForEveryone(list) }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("“仅为我删除”只影响这部手机；“为所有人删除”会让对方那里也消失。") }
        .navigationTitle(displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    ForEach(MsgAlert.allCases) { m in
                        Button {
                            alertMode = m
                            settings.setAlert(m, for: tl.roomId)
                        } label: {
                            Label(m.title + (alertMode == m ? "  ✓" : ""), systemImage: m.icon)
                        }
                    }
                } label: { Image(systemName: alertMode.icon) }
                if tl.isDirect, let peer = tl.peerUserId {
                    Button {
                        Task { await call.startCall(to: peer, name: displayTitle, roomId: tl.roomId) }
                    } label: { Image(systemName: "phone") }
                } else if !tl.isDirect {
                    Button { showGroupInfo = true } label: { Image(systemName: "person.crop.circle.badge.plus") }
                }
                Menu {
                    Button { showSearch = true } label: { Label("搜索聊天记录", systemImage: "magnifyingglass") }
                    if tl.isDirect, let peer = tl.peerUserId {
                        Button {
                            profileTarget = ProfileTarget(userId: peer, name: tl.peerName, isDirectPeer: true)
                        } label: { Label("对方资料与个性设置", systemImage: "person.crop.circle") }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .sheet(item: $profileTarget) { t in
            ContactInfoView(tl: tl, target: t,
                            onSearch: { showSearch = true },
                            onBlocked: { dismissChat() })
        }
        .sheet(isPresented: $showSearch) {
            ChatSearchView(tl: tl) { id in scrollTarget = id }
        }
        .sheet(isPresented: $showGroupInfo) { GroupInfoView(room: room, title: tl.title, tl: tl) }
        .overlay { if recorder.isRecording { recordingHUD } }
        .task { await tl.start() }
        .onAppear {
            syncActive(); alertMode = settings.alert(for: tl.roomId)
            if text.isEmpty { text = settings.draft(for: tl.roomId) }
        }
        .onChange(of: text) { t in
            if tl.editing == nil { settings.setDraft(t, for: tl.roomId) }      // unsent text survives leaving the chat
            tl.noteTyping(!t.isEmpty && tl.editing == nil)
        }
        .onChange(of: tl.peerName) { _ in syncActive() }
        .onChange(of: tl.title) { _ in syncActive() }
        .onChange(of: tl.isDirect) { _ in syncActive() }
        .onDisappear {
            tl.stop()
            VoicePlayer.shared.stop()
            _ = recorder.finish(keep: false)
        }
        .onChange(of: focused) { f in if f { showEmoji = false; showPlus = false } }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { img in
                let small = ImageCompressor.downscaled(img)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { editTarget = EditTarget(image: small) }
            }
            .ignoresSafeArea()
        }
        .background(
            Color.clear.fullScreenCover(item: $editTarget) { t in
                ImageEditorView(image: t.image) { out in
                    if let data = out.jpegData(compressionQuality: 0.9) {
                        Task { await tl.sendImageData(data, filename: "IMG_\(Int(Date().timeIntervalSince1970)).jpg", mime: "image/jpeg") }
                    }
                }
            }
        )
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { res in
            if case .success(let urls) = res {
                Task { for u in urls { await tl.sendFile(url: u) } }
            }
        }
        .onChange(of: photoItem) { item in
            guard let item else { return }
            showPlus = false
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    let type = item.supportedContentTypes.first
                    let ext = type?.preferredFilenameExtension ?? "jpg"
                    let mime = type?.preferredMIMEType ?? "image/jpeg"
                    if !data.starts(with: [0x47, 0x49, 0x46]), let ui = UIImage(data: data) {
                        let small = await Task.detached { ImageCompressor.downscaled(ui) }.value
                        editTarget = EditTarget(image: small)        // edit first, then send
                    } else {
                        await tl.sendImageData(data, filename: "IMG_\(Int(Date().timeIntervalSince1970)).\(ext)", mime: mime)
                    }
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
        HStack(alignment: .bottom, spacing: 4) {
            // Left: voice message only.
            Button {
                voiceMode.toggle()
                if voiceMode {
                    focused = false; showEmoji = false; showPlus = false
                    Task { micAllowed = await VoiceRecorder.requestPermission() }
                } else {
                    focused = true
                }
            } label: {
                Image(systemName: voiceMode ? "keyboard" : "mic.circle").font(.title2).padding(6)
            }
            if voiceMode {
                holdToTalk
            } else {
                TextField("消息", text: $text, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($focused)
                    .padding(8)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
            }
            // Right: "+" first, emoji second, then send.
            Button {
                withAnimation(.easeOut(duration: 0.2)) {
                    showPlus.toggle()
                    if showPlus { focused = false; showEmoji = false }
                }
            } label: {
                Image(systemName: showPlus ? "xmark.circle" : "plus.circle").font(.title2).padding(6)
            }
            if !voiceMode {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) {
                        showEmoji.toggle()
                        if showEmoji { focused = false; showPlus = false }
                    }
                } label: {
                    Image(systemName: showEmoji ? "keyboard" : "face.smiling").font(.title2).padding(6)
                }
                Button {
                    let t = text; text = ""
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    Task { await tl.send(text: t) }
                } label: {
                    Image(systemName: tl.editing == nil ? "arrow.up.circle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 30))
                }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 6)
    }

    // MARK: scrolling & multi-select

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom-sentinel", anchor: .bottom) }
        // Lazy rows (images, long text) settle a moment later; nudge again once layout is done.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { proxy.scrollTo("bottom-sentinel", anchor: .bottom) }
    }

    /// Load one more page upwards while keeping the message the user was looking at in place.
    private func loadOlder(_ proxy: ScrollViewProxy, force: Bool) async {
        guard !tl.loadingMore, !tl.historyComplete, force || !atBottom else { return }
        let anchor = tl.items.first(where: { if case .date = $0.kind { return false }; return true })?.id
        await tl.loadMore()
        if let anchor { proxy.scrollTo(anchor, anchor: .top) }
    }

    private func isSelectable(_ i: ChatItem) -> Bool {
        switch i.kind {
        case .date, .system, .readMarker, .undecrypted: return false
        default: return true
        }
    }

    private func toggleSelect(_ i: ChatItem) {
        guard isSelectable(i) else { return }
        if selected.contains(i.id) { selected.remove(i.id) } else { selected.insert(i.id) }
    }

    private var selectedItems: [ChatItem] { tl.items.filter { selected.contains($0.id) } }

    private var selectionBar: some View {
        HStack {
            Button("取消") { selecting = false; selected = [] }
            Spacer()
            Text(selected.isEmpty ? "选择消息" : "已选 \(selected.count) 条").font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            Button { forwardReq = ForwardRequest(items: selectedItems, merged: false) } label: {
                VStack(spacing: 2) { Image(systemName: "arrowshape.turn.up.right"); Text("逐条转发").font(.caption2) }
            }
            .disabled(selected.isEmpty)
            Button { forwardReq = ForwardRequest(items: selectedItems, merged: true) } label: {
                VStack(spacing: 2) { Image(systemName: "text.bubble"); Text("合并转发").font(.caption2) }
            }
            .disabled(selected.isEmpty)
            Button(role: .destructive) { askBulkDelete = true } label: {
                VStack(spacing: 2) { Image(systemName: "trash"); Text("删除").font(.caption2) }
            }
            .disabled(selected.isEmpty)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Color(.secondarySystemBackground))
    }

    private var displayTitle: String {
        _ = settings.contactRev
        if tl.isDirect, let p = tl.peerUserId, let n = settings.nickname(for: p) { return n }
        return tl.title
    }

    private func syncActive() {
        ActiveChat.roomId = tl.roomId
        ActiveChat.title = tl.isDirect ? tl.peerName : tl.title
        ActiveChat.isDirect = tl.isDirect
    }

    private var holdToTalk: some View {
        Text(!holding ? "按住 说话" : (recorder.willCancel ? "松开手指，取消发送" : "松开 发送"))
            .font(.body.weight(.medium))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(holding ? (recorder.willCancel ? Color.red.opacity(0.35) : Color.accentColor.opacity(0.35))
                                : Color(.quaternarySystemFill),
                        in: RoundedRectangle(cornerRadius: 16))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if !holding {
                            guard !recorder.isRecording else { return }
                            if call.phase != .idle { tl.error = "通话中无法录音"; return }
                            guard micAllowed || VoiceRecorder.hasPermission else {
                                tl.error = "需要麦克风权限：请到 设置 → Parley → 麦克风 中允许。"
                                Task { micAllowed = await VoiceRecorder.requestPermission() }
                                return
                            }
                            recorder.onLimit = { finishVoice(cancel: false) }
                            if recorder.start() { holding = true } else { tl.error = "无法开始录音" }
                        }
                        if holding { recorder.willCancel = v.translation.height < -80 }
                    }
                    .onEnded { v in
                        guard holding else { return }
                        finishVoice(cancel: v.translation.height < -80)
                    }
            )
    }

    private func finishVoice(cancel: Bool) {
        holding = false
        guard recorder.isRecording else { return }
        let dur = recorder.elapsed
        let res = recorder.finish(keep: !cancel)
        if cancel { return }
        guard let res, dur >= 1 else {
            if let res { try? FileManager.default.removeItem(at: res.url.deletingLastPathComponent()) }
            tl.error = "说话时间太短"
            return
        }
        Task { await tl.sendVoice(res) }
    }

    private var recordingHUD: some View {
        VStack(spacing: 10) {
            Image(systemName: recorder.willCancel ? "arrow.uturn.backward.circle.fill" : "waveform")
                .font(.system(size: 44))
                .symbolEffect(.variableColor.iterative, isActive: !recorder.willCancel)
            Text(String(format: "%d:%02d", Int(recorder.elapsed) / 60, Int(recorder.elapsed) % 60))
                .font(.title3.monospacedDigit())
            Text(recorder.willCancel ? "松开手指，取消发送" : "手指上滑，取消发送")
                .font(.footnote)
        }
        .foregroundStyle(.white)
        .padding(26)
        .background(recorder.willCancel ? Color.red.opacity(0.85) : Color.black.opacity(0.75),
                    in: RoundedRectangle(cornerRadius: 18))
        .transition(.opacity)
        .allowsHitTesting(false)
    }

    private var plusPanel: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 18) {
            PhotosPicker(selection: $photoItem, matching: .images) {
                PlusCell(icon: "photo.on.rectangle", title: "相册", color: .blue)
            }
            Button {
                showPlus = false
                if UIImagePickerController.isSourceTypeAvailable(.camera) { showCamera = true }
                else { tl.error = "此设备没有可用的相机" }
            } label: { PlusCell(icon: "camera.fill", title: "拍照", color: .green) }
            Button { showPlus = false; showFileImporter = true } label: {
                PlusCell(icon: "doc.fill", title: "文件", color: .orange)
            }
            Button {
                showPlus = false
                Task {
                    if let l = await locator.request() {
                        await tl.sendLocation(lat: l.coordinate.latitude, lon: l.coordinate.longitude)
                    } else {
                        tl.error = "无法获取位置。请到 设置 → Parley → 位置 中允许。"
                    }
                }
            } label: { PlusCell(icon: "location.fill", title: "位置", color: .red) }
            if tl.isDirect, let peer = tl.peerUserId {
                Button {
                    showPlus = false
                    Task { await call.startCall(to: peer, name: displayTitle, roomId: tl.roomId) }
                } label: { PlusCell(icon: "phone.fill", title: "语音通话", color: .teal) }
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16).padding(.vertical, 18)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemBackground))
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
        case .voice: return "[语音]"
        case .location: return "[位置]"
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
    var onProfile: (ChatItem) -> Void = { _ in }
    var onForward: (ChatItem) -> Void = { _ in }
    var onSelect: (ChatItem) -> Void = { _ in }
    @State private var askDelete = false
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var voice = VoicePlayer.shared
    @Environment(\.openURL) private var openURL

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
                    Button { onProfile(item) } label: {
                        Text(AppSettings.shared.nickname(for: item.sender) ?? item.senderName)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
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
                .confirmationDialog("删除消息", isPresented: $askDelete, titleVisibility: .visible) {
                    Button("仅为我删除", role: .destructive) { tl.deleteForMe([item]) }
                    if item.isOwn {
                        Button("为所有人删除", role: .destructive) { Task { await tl.redact(item) } }
                    } else if tl.isDirect {
                        Button("为双方删除", role: .destructive) { Task { await tl.redact(item) } }
                    }
                    Button("取消", role: .cancel) {}
                } message: { Text("“仅为我删除”只影响这部手机；“为所有人删除”会让对方那里也消失。") }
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
                    if item.isOwn, item.showReceipt, item.state == "" {
                        if tl.isDirect {
                            Text(item.readBy.isEmpty ? "已送达" : "已读")
                                .foregroundStyle(item.readBy.isEmpty ? Color.secondary : Color.accentColor)
                        } else if !item.readBy.isEmpty {
                            Text("\(item.readBy.count) 人已读").foregroundStyle(Color.accentColor)
                        }
                    }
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
            ForEach(Array(Linkify.urls(in: t).prefix(3)), id: \.absoluteString) { u in
                Button { openURL(u) } label: { Label("在浏览器打开 \(u.host ?? u.absoluteString)", systemImage: "safari") }
            }
            Button { ShareHelper.present([t]) } label: { Label("分享", systemImage: "square.and.arrow.up") }
            if item.isOwn && item.canEdit {
                Button { onEdit(item) } label: { Label("编辑", systemImage: "pencil") }
            }
        }
        if case .image(let src, let cap, _, _) = item.kind {
            Button { Task { await tl.saveImageToPhotos(source: src, name: cap ?? "image.jpg") } } label: {
                Label("保存到相册", systemImage: "square.and.arrow.down")
            }
            Button { Task { await tl.copyImage(source: src, name: cap ?? "image.jpg") } } label: {
                Label("复制图片", systemImage: "doc.on.doc")
            }
            Button { Task { await tl.share(source: src, name: "image.jpg", mime: "image/jpeg") } } label: {
                Label("分享 / 存储到文件", systemImage: "square.and.arrow.up")
            }
        }
        if case .file(let src, let name, _, let mime) = item.kind {
            Button { Task { await tl.share(source: src, name: name, mime: mime) } } label: {
                Label("分享 / 存储到文件", systemImage: "square.and.arrow.up")
            }
        }
        if case .voice(let src, _, let name, let mime) = item.kind {
            Button { Task { await tl.share(source: src, name: name, mime: mime) } } label: {
                Label("分享 / 存储到文件", systemImage: "square.and.arrow.up")
            }
        }
        if item.eventId != nil {
            Button { onForward(item) } label: { Label("转发", systemImage: "arrowshape.turn.up.right") }
            Button { onSelect(item) } label: { Label("多选", systemImage: "checkmark.circle") }
            Button(role: .destructive) { askDelete = true } label: { Label("删除…", systemImage: "trash") }
        }
    }

    @ViewBuilder private var content: some View {
        let size = settings.chatFontSize
        switch item.kind {
        case .text(let t):
            Text(Linkify.attributed(t, own: item.isOwn)).font(.system(size: size)).textSelection(.enabled)
        case .voice(let src, let dur, let name, let mime):
            let playing = voice.playingId == item.id
            HStack(spacing: 8) {
            Button {
                Task { await tl.playVoice(id: item.id, source: src, name: name, mime: mime) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill").font(.title)
                    HStack(spacing: 2) {
                        ForEach(0..<14, id: \.self) { i in
                            Capsule().frame(width: 3, height: CGFloat(8 + (i * 7) % 14))
                                .opacity(playing ? 1 : 0.6)
                        }
                    }
                    if let dur { Text(String(format: "%d:%02d", Int(dur) / 60, Int(dur) % 60)).font(.caption.monospacedDigit()) }
                }
                .foregroundStyle(item.isOwn ? Color.white : Color.primary)
                .frame(minWidth: 140, alignment: .leading)
            }
            if playing {
                Button { voice.cycleRate() } label: {
                    Text(voice.rate == 1 ? "1x" : (voice.rate == 1.5 ? "1.5x" : "2x"))
                        .font(.caption2.bold())
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background((item.isOwn ? Color.white : Color.accentColor).opacity(0.25), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            }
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
        case .location(let geo):
            Button { Self.openMap(geo) } label: {
                HStack(spacing: 10) {
                    Image(systemName: "mappin.circle.fill").font(.title)
                    VStack(alignment: .leading) {
                        Text("位置")
                        Text("点击在地图中打开").font(.caption)
                    }
                }
                .foregroundStyle(item.isOwn ? Color.white : Color.primary)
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

extension ItemView {
    static func openMap(_ geo: String) {
        // geo:lat,lon[;u=...]
        let raw = geo.replacingOccurrences(of: "geo:", with: "").split(separator: ";").first.map(String.init) ?? ""
        if let url = URL(string: "https://maps.apple.com/?ll=\(raw)&q=%E4%BD%8D%E7%BD%AE") {
            UIApplication.shared.open(url)
        }
    }
}

// MARK: - "+" panel helpers

struct PlusCell: View {
    let icon: String
    let title: String
    let color: Color
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 24))
                .foregroundStyle(color)
                .frame(width: 56, height: 56)
                .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 14))
            Text(title).font(.caption).foregroundStyle(.primary)
        }
    }
}

struct CameraPicker: UIViewControllerRepresentable {
    var onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController()
        p.sourceType = .camera
        p.delegate = context.coordinator
        return p
    }
    func updateUIViewController(_ vc: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ p: CameraPicker) { parent = p }
        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let img = info[.originalImage] as? UIImage { parent.onImage(img) }
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

@MainActor
final class OneShotLocation: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let mgr = CLLocationManager()
    private var cont: CheckedContinuation<CLLocation?, Never>?

    func request() async -> CLLocation? {
        mgr.delegate = self
        finish(nil)        // a second tap must not leave the first request waiting forever
        return await withCheckedContinuation { c in
            cont = c
            switch mgr.authorizationStatus {
            case .notDetermined: mgr.requestWhenInUseAuthorization()
            case .authorizedWhenInUse, .authorizedAlways: mgr.requestLocation()
            default: finish(nil)
            }
        }
    }
    private func finish(_ l: CLLocation?) { cont?.resume(returning: l); cont = nil }

    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        Task { @MainActor in
            guard self.cont != nil else { return }
            switch m.authorizationStatus {
            case .authorizedWhenInUse, .authorizedAlways: m.requestLocation()
            case .notDetermined: break
            default: self.finish(nil)
            }
        }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations l: [CLLocation]) {
        Task { @MainActor in self.finish(l.last) }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError e: Error) {
        Task { @MainActor in self.finish(nil) }
    }
}

// MARK: - Emoji keyboard

struct EmojiPanel: View {
    var onPick: (String) -> Void
    var onDelete: () -> Void
    @State private var tab = 0
    @ObservedObject private var settings = AppSettings.shared

    /// First tab = recently used, then the fixed categories.
    private var allSets: [(icon: String, items: [String])] {
        var a: [(icon: String, items: [String])] = [(icon: "🕘", items: settings.recentEmoji)]
        a.append(contentsOf: Self.sets)
        return a
    }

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
                    ForEach(Array(allSets[min(tab, allSets.count - 1)].items.enumerated()), id: \.offset) { _, e in
                        Button { settings.addRecentEmoji(e); onPick(e) } label: { Text(e).font(.system(size: 28)) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 6).padding(.top, 8)
            }
            .frame(height: 220)
            Divider()
            HStack {
                ForEach(0..<allSets.count, id: \.self) { i in
                    Button { tab = i } label: {
                        Text(allSets[i].icon).font(.title3)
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
