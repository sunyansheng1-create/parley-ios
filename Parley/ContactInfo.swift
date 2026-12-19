import SwiftUI

struct ProfileTarget: Identifiable {
    let userId: String
    let name: String
    let isDirectPeer: Bool
    var id: String { userId }
}

/// Personal page of a contact: remark name, personal ringtone / message alert, then Privacy (-> block & report).
struct ContactInfoView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var tl: TimelineModel
    let target: ProfileTarget
    var onSearch: () -> Void
    var onBlocked: () -> Void

    @State private var nick = ""
    @State private var ring: RingtoneChoice?
    @State private var alert: MsgAlert?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        AvatarView(url: nil, name: shown, size: 60)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(shown).font(.title3.bold())
                            Text("用户名：\(Config.shortName(target.userId))").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                Section {
                    HStack {
                        Text("备注名")
                        TextField("设置备注名", text: $nick)
                            .multilineTextAlignment(.trailing)
                            .submitLabel(.done)
                            .onSubmit { settings.setNickname(nick, for: target.userId) }
                    }
                } footer: { Text("备注名只显示在你自己的手机上，对方看不到。") }
                Section("个性化") {
                    Picker("来电铃声", selection: $ring) {
                        Text("跟随全局").tag(RingtoneChoice?.none)
                        ForEach(RingtoneChoice.allCases) { Text($0.title).tag(RingtoneChoice?.some($0)) }
                    }
                    .onChange(of: ring) { r in
                        settings.setContactRingtone(r, for: target.userId)
                        if let r { settings.preview(r) }
                    }
                    if target.isDirectPeer {
                        Picker("聊天窗口内的新消息", selection: $alert) {
                            Text("跟随全局").tag(MsgAlert?.none)
                            ForEach(MsgAlert.allCases) { Text($0.title).tag(MsgAlert?.some($0)) }
                        }
                        .onChange(of: alert) { a in
                            if let a { settings.setAlert(a, for: tl.roomId) } else { settings.clearAlert(for: tl.roomId) }
                        }
                    }
                }
                if target.isDirectPeer {
                    Section {
                        Button { dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { onSearch() } } label: {
                            Label("搜索聊天记录", systemImage: "magnifyingglass")
                        }
                    }
                }
                if target.isDirectPeer { ChatClearSection(tl: tl) }
                Section {
                    NavigationLink {
                        ContactPrivacyView(tl: tl, target: target, onBlocked: { dismiss(); onBlocked() })
                    } label: { Label("隐私", systemImage: "lock.shield") }
                }
            }
            .navigationTitle("个人资料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { settings.setNickname(nick, for: target.userId); dismiss() }
                }
            }
            .onAppear {
                nick = settings.nickname(for: target.userId) ?? ""
                ring = settings.contactRingtone(for: target.userId)
                alert = settings.hasChatAlert(for: tl.roomId) ? settings.alert(for: tl.roomId) : nil
            }
            .onDisappear { settings.setNickname(nick, for: target.userId) }
        }
    }

    private var shown: String {
        let n = nick.trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? target.name : n
    }
}

/// Deepest level: block and report live here, away from everyday taps.
struct ContactPrivacyView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var tl: TimelineModel
    let target: ProfileTarget
    var onBlocked: () -> Void

    @State private var reporting = false
    @State private var blocking = false
    @State private var info: String?

    var body: some View {
        List {
            Section {
                Button(role: .destructive) { reporting = true } label: {
                    Label("举报该用户", systemImage: "exclamationmark.bubble")
                }
            } footer: { Text("把对方最近发来的一条消息提交给管理员核查，我们会在 24 小时内处理。") }
            Section {
                Button(role: .destructive) { blocking = true } label: {
                    Label("拉黑该用户", systemImage: "hand.raised")
                }
            } footer: { Text("对方将不能再联系你，也不会再显示对方的消息。可在 设置 → 已拉黑的用户 中解除。") }
        }
        .navigationTitle("隐私")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("举报 \(target.name)", isPresented: $reporting, titleVisibility: .visible) {
            ForEach(Legal.reportReasons, id: \.self) { r in
                Button(r, role: .destructive) { Task { await tl.reportUser(target.userId, reason: r) } }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("请选择举报原因") }
        .alert("拉黑 \(target.name)？", isPresented: $blocking) {
            Button("取消", role: .cancel) {}
            Button(target.isDirectPeer ? "拉黑并删除会话" : "拉黑", role: .destructive) {
                Task {
                    if await model.blockUser(target.userId) {
                        if target.isDirectPeer {
                            await model.leaveRoom(roomId: tl.roomId)
                            onBlocked()
                        } else {
                            info = "已拉黑，不会再收到对方的消息。"
                        }
                    } else { info = "拉黑失败，请稍后再试" }
                }
            }
        } message: { Text("确定要拉黑吗？") }
        .alert("提示", isPresented: Binding(get: { info != nil || tl.error != nil }, set: { if !$0 { info = nil; tl.error = nil } })) {
            Button("好") { info = nil; tl.error = nil }
        } message: { Text(info ?? tl.error ?? "") }
    }
}