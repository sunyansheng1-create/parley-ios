import Foundation
import SwiftUI
import UIKit
import MatrixRustSDK

/// The chat currently on screen (so its own notifications can be silenced while it is open).
enum ActiveChat {
    nonisolated(unsafe) static var roomId: String?
    nonisolated(unsafe) static var title: String = ""
    nonisolated(unsafe) static var isDirect = false
}

enum ChatItemKind {
    case text(String)
    case emote(String)
    case image(source: MediaSource, caption: String?, width: Int?, height: Int?)
    case file(source: MediaSource, name: String, size: UInt64?, mime: String?)
    case location(String)
    case voice(source: MediaSource, duration: TimeInterval?, name: String, mime: String?)
    case other(String)
    case undecrypted
    case system(String)
    case date(Date)
    case readMarker
}

struct ChatItem: Identifiable {
    let id: String
    var kind: ChatItemKind
    var sender: String = ""
    var senderName: String = ""
    var isOwn: Bool = false
    var time: Date = Date()
    var state: String = ""      // "" sent, "sending", "failed"
    var eventOrTx: EventOrTransactionId?
    var eventId: String?
    var reactions: [ReactionChip] = []
    var reply: ReplyInfo?
    var edited = false
    var canEdit = false
}

struct ReactionChip: Identifiable {
    var id: String { key }
    let key: String
    let count: Int
    let mine: Bool
}

struct ReplyInfo {
    let sender: String
    let text: String
}

private final class TLListener: TimelineListener, @unchecked Sendable {
    let handler: @Sendable ([TimelineDiff]) -> Void
    init(_ h: @escaping @Sendable ([TimelineDiff]) -> Void) { handler = h }
    func onUpdate(diff: [TimelineDiff]) { handler(diff) }
}

@MainActor
final class TimelineModel: ObservableObject {
    @Published var items: [ChatItem] = []
    @Published var title: String = ""
    @Published var error: String?
    @Published var sending: Int = 0
    @Published var previewURL: URL?
    @Published var downloading: Bool = false
    @Published var isDirect = false
    @Published var peerUserId: String?
    @Published var peerName = ""
    @Published var replyTo: ChatItem?
    @Published var editing: ChatItem?

    let roomId: String
    private let room: Room
    private let client: Client
    private let myId: String
    private var timeline: Timeline?
    private var handle: TaskHandle?
    private var raw: [TimelineItem] = []
    private var fileHandle: MediaFileHandle?
    private var paginating = false
    private var loaded = false
    private var reachedStart = false
    @Published var loadingHistory = false
    var historyComplete: Bool { reachedStart }

    /// Page back through the whole conversation (bounded) so that search can see old messages.
    func loadAllHistory() async {
        guard !loadingHistory else { return }
        loadingHistory = true
        defer { loadingHistory = false }
        var pages = 0
        while !reachedStart && pages < 60 {
            await loadMore()
            pages += 1
        }
    }

    init(room: Room, client: Client) {
        self.room = room
        self.client = client
        self.myId = (try? client.userId()) ?? ""
        self.roomId = room.id()
        self.title = room.displayName() ?? room.id()
    }

    func start() async {
        guard timeline == nil else { return }
        do {
            let tl = try await room.timeline()
            timeline = tl
            if let info = try? await room.roomInfo() {
                isDirect = info.isDirect
                let me = (try? client.userId()) ?? ""
                if info.isDirect, let hero = info.heroes.first(where: { $0.userId != me }) {
                    peerUserId = hero.userId
                    peerName = hero.displayName ?? Config.shortName(hero.userId)
                }
            }
            handle = await tl.addListener(listener: TLListener { [weak self] diffs in
                Task { @MainActor in self?.apply(diffs) }
            })
            await loadMore()
            await markRead()
            loaded = true
        } catch {
            self.error = "打开聊天失败：\(error.localizedDescription)"
        }
    }

    func stop() {
        loaded = false
        handle = nil
        timeline = nil
    }

    func loadMore() async {
        guard let tl = timeline, !paginating, !reachedStart else { return }
        paginating = true
        defer { paginating = false }
        do {
            reachedStart = try await tl.paginateBackwards(numEvents: 30)
        } catch {
            // ignore; will retry on next trigger
        }
    }

    func markRead() async {
        try? await timeline?.markAsRead(receiptType: .read)
    }

    // MARK: - Diffs

    private func apply(_ diffs: [TimelineDiff]) {
        for d in diffs {
            switch d {
            case .append(let v): raw.append(contentsOf: v)
            case .clear: raw.removeAll()
            case .pushFront(let v): raw.insert(v, at: 0)
            case .pushBack(let v): raw.append(v)
            case .popFront: if !raw.isEmpty { raw.removeFirst() }
            case .popBack: if !raw.isEmpty { raw.removeLast() }
            case .insert(let i, let v): raw.insert(v, at: min(Int(i), raw.count))
            case .set(let i, let v): if Int(i) < raw.count { raw[Int(i)] = v }
            case .remove(let i): if Int(i) < raw.count { raw.remove(at: Int(i)) }
            case .truncate(let n): if Int(n) < raw.count { raw.removeLast(raw.count - Int(n)) }
            case .reset(let v): raw = v
            }
        }
        let prevLast = items.last?.id
        items = Self.collapseUndecrypted(raw.compactMap { Self.map($0, me: myId) })
        if loaded, let l = items.last, l.id != prevLast, !l.isOwn, abs(l.time.timeIntervalSinceNow) < 20,
           CallManager.shared.phase == .idle {
            switch l.kind {
            case .system, .date, .readMarker, .undecrypted: break
            default: AppSettings.shared.playIncoming(roomId: roomId)
            }
        }
        Task { await markRead() }
    }

    private static func map(_ item: TimelineItem, me: String = "") -> ChatItem? {
        let uid = item.uniqueId().id
        if let v = item.asVirtual() {
            switch v {
            case .dateDivider(let ts):
                return ChatItem(id: uid, kind: .date(Date(timeIntervalSince1970: Double(ts) / 1000)))
            case .readMarker:
                return nil
            default:
                return nil
            }
        }
        guard let ev = item.asEvent() else { return nil }
        var base = ChatItem(id: uid, kind: .other(""))
        base.sender = ev.sender
        base.isOwn = ev.isOwn
        base.time = Date(timeIntervalSince1970: Double(ev.timestamp) / 1000)
        base.eventOrTx = ev.eventOrTransactionId
        if case .eventId(let eid) = ev.eventOrTransactionId { base.eventId = eid }
        base.canEdit = ev.isEditable
        base.reactions = ev.reactions.map { r in
            ReactionChip(key: r.key, count: r.senders.count, mine: r.senders.contains { $0.senderId == me })
        }
        if case .ready(let name, _, _, _, _) = ev.senderProfile { base.senderName = name ?? ev.sender }
        else { base.senderName = ev.sender }
        if let s = ev.localSendState {
            switch s {
            case .notSentYet: base.state = "sending"
            case .sendingFailed: base.state = "failed"
            case .sent: base.state = ""
            }
        }
        switch ev.content {
        case .msgLike(let c):
            switch c.kind {
            case .message(let m):
                base.edited = m.isEdited
                if let r = c.inReplyTo {
                    switch r.event() {
                    case .ready(let content, let sender, let profile, _, _):
                        var who = sender
                        if case .ready(let n, _, _, _, _) = profile { who = n ?? sender }
                        base.reply = ReplyInfo(sender: who, text: String(describe(content: content).prefix(80)))
                    default:
                        base.reply = ReplyInfo(sender: "", text: "原消息")
                    }
                }
                switch m.msgType {
                case .text(let t): base.kind = .text(t.body)
                case .notice(let t): base.kind = .text(t.body)
                case .emote(let t): base.kind = .emote(t.body)
                case .image(let i):
                    base.kind = .image(source: i.source, caption: i.caption,
                                       width: i.info?.width.map(Int.init), height: i.info?.height.map(Int.init))
                case .file(let f):
                    base.kind = .file(source: f.source, name: f.filename, size: f.info?.size, mime: f.info?.mimetype)
                case .location(let l): base.kind = .location(l.geoUri)
                case .video(let v): base.kind = .other("[视频] \(v.filename)")
                case .audio(let a):
                    base.kind = .voice(source: a.source, duration: a.info?.duration, name: a.filename, mime: a.info?.mimetype)
                default: base.kind = .text(m.body)
                }
            case .redacted: base.kind = .system("消息已撤回")
            case .unableToDecrypt: base.kind = .undecrypted
            case .sticker: base.kind = .other("[贴纸]")
            case .poll: base.kind = .other("[投票]")
            default: return nil
            }
        case .roomMembership(let user, let name, let change, _):
            let who = name ?? user
            switch change {
            case .joined: base.kind = .system("\(who) 加入了聊天")
            case .left: base.kind = .system("\(who) 离开了聊天")
            case .invited: base.kind = .system("\(who) 被邀请")
            default: return nil
            }
        case .rtcNotification, .callInvite:
            base.kind = .text("📞 语音通话")
        default:
            return nil
        }
        return base
    }

    // MARK: - Sending

    func send(text: String) async {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let tl = timeline else { return }
        let reply = replyTo
        let edit = editing
        replyTo = nil
        editing = nil
        do {
            if let edit, let id = edit.eventOrTx {
                try await tl.edit(eventOrTransactionId: id, newContent: .roomMessage(content: messageEventContentFromMarkdown(md: t)))
            } else if let eid = reply?.eventId {
                _ = try await tl.sendReply(msg: messageEventContentFromMarkdown(md: t), eventId: eid)
            } else {
                _ = try await tl.send(msg: messageEventContentFromMarkdown(md: t))
            }
        } catch {
            self.error = "发送失败：\(error.localizedDescription)"
        }
    }

    func sendFile(url: URL) async {
        guard let tl = timeline else { return }
        sending += 1
        defer { sending -= 1 }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let local = try Self.copyToTemp(url)
            let size = (try? FileManager.default.attributesOfItem(atPath: local.path)[.size] as? UInt64) ?? nil
            let mime = Self.mimeType(for: local)
            let params = UploadParameters(source: .file(filename: local.path),
                                          caption: nil, formattedCaption: nil, mentions: nil,
                                          inReplyTo: nil, extraContentJson: nil)
            let h: SendAttachmentJoinHandle
            if mime.hasPrefix("image/") {
                h = try tl.sendImage(params: params, thumbnailSource: nil,
                                     imageInfo: ImageInfo(height: nil, width: nil, mimetype: mime, size: size,
                                                          thumbnailInfo: nil, thumbnailSource: nil,
                                                          blurhash: nil, isAnimated: nil))
            } else {
                h = try tl.sendFile(params: params,
                                    fileInfo: FileInfo(mimetype: mime, size: size,
                                                       thumbnailInfo: nil, thumbnailSource: nil))
            }
            try await h.join()
        } catch {
            self.error = "发送文件失败：\(error.localizedDescription)"
        }
    }

    func sendLocation(lat: Double, lon: Double) async {
        guard let tl = timeline else { return }
        do {
            try await tl.sendLocation(body: "位置 \(lat),\(lon)", geoUri: "geo:\(lat),\(lon)",
                                      description: nil, zoomLevel: 15, assetType: .sender, repliedToEventId: nil)
        } catch {
            self.error = "发送位置失败：\(error.localizedDescription)"
        }
    }

    func sendImageData(_ original: Data, filename origName: String, mime origMime: String) async {
        guard let tl = timeline else { return }
        sending += 1
        defer { sending -= 1 }
        // Shrink big photos (long edge 1600 px, JPEG 72%) so they upload in a second or two.
        var data = original, filename = origName, mime = origMime
        if let small = await Task.detached(priority: .userInitiated, operation: { ImageCompressor.compress(original) }).value,
           small.count < original.count || origMime != "image/jpeg" {
            data = small
            mime = "image/jpeg"
            filename = (origName as NSString).deletingPathExtension + ".jpg"
        }
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let local = dir.appendingPathComponent(filename)
            try data.write(to: local)
            var w: UInt64?, hgt: UInt64?
            if let img = UIImage(data: data) { w = UInt64(img.size.width * img.scale); hgt = UInt64(img.size.height * img.scale) }
            let params = UploadParameters(source: .file(filename: local.path),
                                          caption: nil, formattedCaption: nil, mentions: nil,
                                          inReplyTo: nil, extraContentJson: nil)
            let h = try tl.sendImage(params: params, thumbnailSource: nil,
                                     imageInfo: ImageInfo(height: hgt, width: w, mimetype: mime, size: UInt64(data.count),
                                                          thumbnailInfo: nil, thumbnailSource: nil,
                                                          blurhash: nil, isAnimated: nil))
            try await h.join()
        } catch {
            self.error = "发送图片失败：\(error.localizedDescription)"
        }
    }

    func sendVoice(_ v: VoiceRecorder.Result) async {
        guard let tl = timeline else { return }
        sending += 1
        defer { sending -= 1 }
        do {
            let size = (try? FileManager.default.attributesOfItem(atPath: v.url.path)[.size] as? UInt64) ?? nil
            let params = UploadParameters(source: .file(filename: v.url.path),
                                          caption: nil, formattedCaption: nil, mentions: nil,
                                          inReplyTo: nil, extraContentJson: nil)
            let h = try tl.sendVoiceMessage(params: params,
                                            audioInfo: AudioInfo(duration: v.duration, size: size, mimetype: "audio/mp4"),
                                            waveform: v.waveform)
            try await h.join()
        } catch {
            self.error = "发送语音失败：\(error.localizedDescription)"
        }
    }

    /// Report one message to the server administrators.
    func report(_ item: ChatItem, reason: String) async {
        guard let eid = item.eventId else { return }
        do {
            try await room.reportContent(eventId: eid, reason: reason)
            self.error = "已举报。我们会在 24 小时内核查并处理。你也可以拉黑对方，不再收到其消息。"
        } catch {
            self.error = "举报失败：\(error.localizedDescription)"
        }
    }

    /// Report a person: sends their latest message in this chat to the administrators.
    func reportUser(_ userId: String, reason: String) async {
        guard let last = items.last(where: { $0.sender == userId && !$0.isOwn && $0.eventId != nil }) else {
            self.error = "目前加载的消息里没有对方发的内容，无法举报。如要避免打扰，请直接拉黑对方。"
            return
        }
        await report(last, reason: "用户举报：" + reason)
    }

    func toggleReaction(_ item: ChatItem, key: String) async {
        guard let id = item.eventOrTx, let tl = timeline else { return }
        _ = try? await tl.toggleReaction(itemId: id, key: key)
    }

    /// Runs of messages we cannot decrypt (old history, sent before this device existed)
    /// are folded into a single quiet line instead of flooding the chat.
    private static func collapseUndecrypted(_ items: [ChatItem]) -> [ChatItem] {
        var out: [ChatItem] = []
        var run = 0
        var first: ChatItem?
        func flush() {
            guard run > 0, var f = first else { return }
            f.kind = .system("🔒 \(run) 条加密消息无法查看（发送于本设备登录之前）")
            out.append(f)
            run = 0; first = nil
        }
        for it in items {
            if case .undecrypted = it.kind {
                if first == nil { first = it }
                run += 1
            } else {
                flush()
                out.append(it)
            }
        }
        flush()
        return out
    }

    func retry(_ item: ChatItem) async {
        guard let id = item.eventOrTx, let tl = timeline else { return }
        _ = try? await tl.retrySend(itemId: id, target: .event)
    }

    func redact(_ item: ChatItem) async {
        guard let id = item.eventOrTx, let tl = timeline else { return }
        try? await tl.redactEvent(eventOrTransactionId: id, reason: nil)
    }

    // MARK: - Media

    func openFile(source: MediaSource, name: String, mime: String?) async {
        downloading = true
        defer { downloading = false }
        do {
            let h = try await client.getMediaFile(mediaSource: source, filename: name,
                                                  mimeType: mime ?? "application/octet-stream",
                                                  useCache: true, tempDir: nil, progressWatcher: nil)
            fileHandle = h
            previewURL = URL(fileURLWithPath: try h.path())
        } catch {
            self.error = "下载失败：\(error.localizedDescription)"
        }
    }

    /// Download (or fetch from cache) and return the local file plus its handle.
    func mediaFile(source: MediaSource, name: String, mime: String?) async throws -> (URL, MediaFileHandle) {
        let h = try await client.getMediaFile(mediaSource: source, filename: name,
                                              mimeType: mime ?? "application/octet-stream",
                                              useCache: true, tempDir: nil, progressWatcher: nil)
        return (URL(fileURLWithPath: try h.path()), h)
    }

    /// Open the iOS share sheet (which also offers "Save Image", "Save to Files", AirDrop, ...).
    func share(source: MediaSource, name: String, mime: String?) async {
        downloading = true
        defer { downloading = false }
        do {
            let (url, h) = try await mediaFile(source: source, name: name, mime: mime)
            fileHandle = h
            ShareHelper.present([url])
        } catch {
            self.error = "下载失败：\(error.localizedDescription)"
        }
    }

    func saveImageToPhotos(source: MediaSource, name: String) async {
        downloading = true
        defer { downloading = false }
        do {
            let (url, h) = try await mediaFile(source: source, name: name, mime: "image/jpeg")
            fileHandle = h
            self.error = await ShareHelper.saveToPhotos(fileURL: url) ? "已保存到相册" : "保存失败：请在 设置 → Parley → 照片 中允许添加照片"
        } catch {
            self.error = "下载失败：\(error.localizedDescription)"
        }
    }

    func playVoice(id: String, source: MediaSource, name: String, mime: String?) async {
        if VoicePlayer.shared.playingId == id { VoicePlayer.shared.stop(); return }
        downloading = true
        defer { downloading = false }
        do {
            var fname = name
            if (fname as NSString).pathExtension.isEmpty { fname += ".m4a" }
            let (url, h) = try await mediaFile(source: source, name: fname, mime: mime)
            if let msg = VoicePlayer.shared.toggle(id: id, file: url, handle: h) { self.error = msg }
        } catch {
            self.error = "下载失败：\(error.localizedDescription)"
        }
    }

    // MARK: - Helpers

    private static func copyToTemp(_ url: URL) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(url.lastPathComponent)
        try FileManager.default.copyItem(at: url, to: dest)
        return dest
    }

    private static func mimeType(for url: URL) -> String {
        if let t = UTType(filenameExtension: url.pathExtension), let m = t.preferredMIMEType { return m }
        return "application/octet-stream"
    }
}

import UniformTypeIdentifiers
