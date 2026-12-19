import SwiftUI
import MatrixRustSDK

struct ForwardRequest: Identifiable {
    let id = UUID()
    let items: [ChatItem]
    let merged: Bool
}

/// Pick the chats a message (or a bundle of messages) should be forwarded to.
struct ForwardPickerView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let count: Int
    let merged: Bool
    var onPick: ([String]) -> Void

    @State private var selected: Set<String> = []
    @State private var term = ""

    private var rooms: [RoomSummary] {
        model.rooms.filter { r in
            !r.isInvite && (term.isEmpty || r.name.localizedCaseInsensitiveContains(term))
        }
    }

    var body: some View {
        NavigationStack {
            List(rooms) { r in
                Button {
                    if selected.contains(r.id) { selected.remove(r.id) } else { selected.insert(r.id) }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: selected.contains(r.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected.contains(r.id) ? Color.accentColor : Color.secondary)
                        AvatarView(url: r.avatarUrl, name: r.name, size: 38)
                        Text(r.name).foregroundStyle(.primary).lineLimit(1)
                    }
                }
            }
            .listStyle(.plain)
            .searchable(text: $term, prompt: "搜索聊天")
            .navigationTitle(merged ? "合并转发 \(count) 条" : (count > 1 ? "逐条转发 \(count) 条" : "转发给…"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("发送\(selected.isEmpty ? "" : "(\(selected.count))")") {
                        onPick(Array(selected))
                        dismiss()
                    }
                    .disabled(selected.isEmpty)
                }
            }
        }
    }
}

/// Re-sends messages into other chats. Text goes as text; pictures, files and voice notes are downloaded
/// once and uploaded again (Matrix has no server-side "forward"). "Merged" builds a single chat-record message.
@MainActor
enum Forwarder {
    private final class Box { var urls: [String: URL] = [:]; var handles: [MediaFileHandle] = [] }

    static func forward(items: [ChatItem], merged: Bool, sourceTitle: String, to roomIds: [String],
                        from tl: TimelineModel, model: AppModel) async -> String {
        let ordered = items.sorted { $0.time < $1.time }
        let box = Box()
        var ok = 0, fail = 0
        for rid in roomIds {
            guard let room = model.room(id: rid), let t = try? await room.timeline() else { fail += 1; continue }
            if merged {
                do {
                    _ = try await t.send(msg: messageEventContentFromMarkdown(md: mergedText(ordered, title: sourceTitle)))
                    ok += 1
                } catch { fail += 1 }
            } else {
                for it in ordered {
                    do {
                        if try await sendOne(it, via: t, tl: tl, box: box) { ok += 1 }
                    } catch { fail += 1 }
                }
            }
        }
        for u in box.urls.values { try? FileManager.default.removeItem(at: u.deletingLastPathComponent()) }
        if fail == 0 { return "已转发（\(roomIds.count) 个聊天）" }
        return "转发完成：成功 \(ok) 条，失败 \(fail) 条"
    }

    static func summary(_ it: ChatItem) -> String {
        switch it.kind {
        case .text(let s), .emote(let s), .other(let s): return s
        case .image(_, let cap, _, _): return "[图片]" + ((cap?.isEmpty ?? true) ? "" : " \(cap!)")
        case .file(_, let name, _, _): return "[文件] \(name)"
        case .voice(_, let d, _, _): return "[语音] \(Int(d ?? 0))″"
        case .location: return "[位置]"
        default: return ""
        }
    }

    /// Two trailing spaces + newline = hard line break in Markdown, so every line stays on its own line.
    private static func mergedText(_ list: [ChatItem], title: String) -> String {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        var lines = ["【聊天记录】\(title)"]
        for it in list.prefix(100) {
            let name = AppSettings.shared.nickname(for: it.sender) ?? (it.isOwn ? "我" : it.senderName)
            lines.append("\(name) \(f.string(from: it.time))：\(summary(it))")
        }
        if list.count > 100 { lines.append("…（共 \(list.count) 条，仅显示前 100 条）") }
        return lines.joined(separator: "  \n")
    }

    /// Returns false when the message kind cannot be forwarded (system lines etc.).
    private static func sendOne(_ it: ChatItem, via t: Timeline, tl: TimelineModel, box: Box) async throws -> Bool {
        switch it.kind {
        case .text(let s), .emote(let s):
            _ = try await t.send(msg: messageEventContentFromMarkdown(md: s))
            return true
        case .location(let geo):
            let raw = geo.replacingOccurrences(of: "geo:", with: "").split(separator: ";").first.map(String.init) ?? geo
            try await t.sendLocation(body: "位置 \(raw)", geoUri: geo, description: nil, zoomLevel: 15,
                                     assetType: .sender, repliedToEventId: nil)
            return true
        case .image(let src, let cap, let w, let h):
            let url = try await localCopy(it.id, src, cap ?? "image.jpg", "image/jpeg", tl: tl, box: box)
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? nil
            let handle = try t.sendImage(params: params(url), thumbnailSource: nil,
                                         imageInfo: ImageInfo(height: h.map { UInt64($0) }, width: w.map { UInt64($0) },
                                                              mimetype: "image/jpeg", size: size, thumbnailInfo: nil,
                                                              thumbnailSource: nil, blurhash: nil, isAnimated: nil))
            try await handle.join()
            return true
        case .file(let src, let name, let size, let mime):
            let url = try await localCopy(it.id, src, name, mime, tl: tl, box: box)
            let handle = try t.sendFile(params: params(url),
                                        fileInfo: FileInfo(mimetype: mime, size: size, thumbnailInfo: nil, thumbnailSource: nil))
            try await handle.join()
            return true
        case .voice(let src, let dur, let name, let mime):
            var fname = name
            if (fname as NSString).pathExtension.isEmpty { fname += ".m4a" }
            let url = try await localCopy(it.id, src, fname, mime, tl: tl, box: box)
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? nil
            let handle = try t.sendVoiceMessage(params: params(url),
                                                audioInfo: AudioInfo(duration: dur, size: size, mimetype: mime ?? "audio/mp4"),
                                                waveform: [])
            try await handle.join()
            return true
        default:
            return false
        }
    }

    private static func params(_ url: URL) -> UploadParameters {
        UploadParameters(source: .file(filename: url.path), caption: nil, formattedCaption: nil,
                         mentions: nil, inReplyTo: nil, extraContentJson: nil)
    }

    /// Download once (cached across target chats) into a private temp folder under the original file name.
    private static func localCopy(_ key: String, _ src: MediaSource, _ name: String, _ mime: String?,
                                  tl: TimelineModel, box: Box) async throws -> URL {
        if let u = box.urls[key] { return u }
        let (url, handle) = try await tl.mediaFile(source: src, name: name, mime: mime)
        box.handles.append(handle)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(name.isEmpty ? url.lastPathComponent : name)
        try FileManager.default.copyItem(at: url, to: dest)
        box.urls[key] = dest
        return dest
    }
}

/// "Clear chat" controls shown in a contact's or group's detail page.
struct ChatClearSection: View {
    @ObservedObject var tl: TimelineModel
    @State private var askMe = false
    @State private var askAll = false
    @State private var result: String?

    var body: some View {
        Section {
            Button(role: .destructive) { askMe = true } label: {
                Label("清空聊天记录（仅自己）", systemImage: "trash")
            }
            .confirmationDialog("清空聊天记录？", isPresented: $askMe, titleVisibility: .visible) {
                Button("清空（仅自己）", role: .destructive) { tl.clearForMe() }
            } message: { Text("只在你的手机上隐藏历史消息，对方不受影响。") }

            Button(role: .destructive) { askAll = true } label: {
                Label(tl.isDirect ? "为双方清空全部聊天记录" : "为所有人删除群聊消息", systemImage: "trash.slash")
            }
            .disabled(tl.bulkBusy)
            .confirmationDialog(tl.isDirect ? "为双方清空？" : "为所有人删除？", isPresented: $askAll, titleVisibility: .visible) {
                Button("永久删除", role: .destructive) {
                    Task { result = await tl.clearForEveryone() }
                }
            } message: {
                Text(tl.isDirect ? "聊天里的每一条消息都会从双方手机上删除，无法恢复。"
                                 : "会尽力删除群里的全部消息，所有成员那里都会消失，无法恢复。你只能删除自己发的消息；群管理员可删除所有人的。")
            }
            if tl.bulkBusy {
                HStack(spacing: 8) { ProgressView(); Text(tl.bulkStatus).font(.footnote).foregroundStyle(.secondary) }
            }
        } header: { Text("聊天记录") }
        .alert("完成", isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } })) {
            Button("好") { result = nil }
        } message: { Text(result ?? "") }
    }
}
