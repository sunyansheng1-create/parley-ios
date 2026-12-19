import SwiftUI
import PhotosUI
import UIKit

// MARK: - Call screen

struct CallScreen: View {
    @EnvironmentObject var call: CallManager

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.07, green: 0.12, blue: 0.24), Color.black],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            VStack(spacing: 16) {
                Spacer().frame(height: 56)
                AvatarView(url: nil, name: call.peerName.isEmpty ? "?" : call.peerName, size: 120)
                    .shadow(radius: 12)
                Text(call.peerName).font(.largeTitle.bold()).foregroundStyle(.white)
                Text(call.statusText)
                    .font(.title3).foregroundStyle(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .monospacedDigit()
                if let w = call.warning {
                    Label(w, systemImage: "wifi.exclamationmark")
                        .font(.footnote).foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color.orange.opacity(0.85), in: Capsule())
                }
                Spacer()
                controls
                Spacer().frame(height: 40)
            }
            .padding(.horizontal, 24)
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled()
    }

    @ViewBuilder private var controls: some View {
        switch call.phase {
        case .incoming:
            HStack(spacing: 70) {
                roundButton("phone.down.fill", "拒绝", .red) { call.hangUp() }
                roundButton("phone.fill", "接听", .green) { call.answer() }
                    .disabled(call.answering)
            }
        case .outgoing, .active:
            VStack(spacing: 36) {
                HStack(spacing: 50) {
                    toggle("mic.slash.fill", "静音", on: call.muted) { call.toggleMute() }
                    toggle("speaker.wave.3.fill", "扬声器", on: call.speaker) { call.toggleSpeaker() }
                }
                roundButton("phone.down.fill", "挂断", .red) { call.hangUp() }
            }
        default:
            EmptyView()
        }
    }

    private func roundButton(_ icon: String, _ title: String, _ color: Color, action: @escaping () -> Void) -> some View {
        VStack(spacing: 8) {
            Button(action: action) {
                Image(systemName: icon).font(.system(size: 30)).foregroundStyle(.white)
                    .frame(width: 74, height: 74).background(color, in: Circle())
            }
            Text(title).font(.footnote).foregroundStyle(.white.opacity(0.85))
        }
    }

    private func toggle(_ icon: String, _ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        VStack(spacing: 8) {
            Button(action: action) {
                Image(systemName: icon).font(.system(size: 24))
                    .foregroundStyle(on ? Color.black : Color.white)
                    .frame(width: 62, height: 62)
                    .background(on ? Color.white : Color.white.opacity(0.18), in: Circle())
            }
            Text(title).font(.footnote).foregroundStyle(.white.opacity(0.85))
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.dismiss) private var dismiss

    @State private var editingName = false
    @State private var nameDraft = ""
    @State private var avatarItem: PhotosPickerItem?
    @State private var uploading = false
    @State private var note: String?
    @State private var testing = false
    @State private var testResult: String?
    @State private var showDelete = false

    var body: some View {
        NavigationStack {
            List {
                profileSection
                Section {
                    Toggle("让对方看到“正在输入…”", isOn: $settings.sendTyping)
                    Toggle("发送已读回执", isOn: $settings.sendReceipts)
                } header: { Text("聊天隐私") } footer: {
                    Text("关闭已读回执后，对方将看不到你是否已读你的消息。")
                }
                Section("通知") {
                    Toggle("显示消息内容预览", isOn: $settings.showPreview)
                    Toggle("消息提示音", isOn: $settings.notifySound)
                    Picker("聊天窗口内收到消息", selection: $settings.msgAlert) {
                        ForEach(MsgAlert.allCases) { Text($0.title).tag($0) }
                    }
                    Text("也可以在每个聊天右上角单独设置，并会记住。").font(.footnote).foregroundStyle(.secondary)
                    LabeledContent("系统通知权限", value: model.notificationAuth)
                    Button("打开系统通知设置") {
                        if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                    }
                }
                Section {
                    Picker("来电铃声", selection: $settings.ringtone) {
                        ForEach(RingtoneChoice.allCases) { Text($0.title).tag($0) }
                    }
                    Button("试听铃声") { settings.preview(settings.ringtone) }
                    Picker("来电震动", selection: $settings.vibration) {
                        ForEach(VibrationMode.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("省流量通话（音质稍低）", isOn: $settings.lowDataCalls)
                } header: {
                    Text("语音通话")
                } footer: {
                    Text("“持续震动”会在响铃期间不间断震动；静音铃声 + 持续震动即为仅震动。通话会按网络状况自动压缩，信号差时也能保持连通。")
                }
                Section("聊天与外观") {
                    Picker("主题", selection: $settings.theme) {
                        ForEach(ThemeChoice.allCases) { Text($0.title).tag($0) }
                    }
                    VStack(alignment: .leading) {
                        HStack {
                            Text("消息文字大小")
                            Spacer()
                            Text("\(Int(settings.chatFontSize))").foregroundStyle(.secondary)
                        }
                        Slider(value: $settings.chatFontSize, in: 13...24, step: 1)
                        Text("预览：这是一条消息 😀").font(.system(size: settings.chatFontSize))
                            .foregroundStyle(.secondary)
                    }
                }
                Section("安全与隐私") {
                    NavigationLink("已拉黑的用户") { BlockedUsersView() }
                    Link("用户协议", destination: Legal.terms)
                    Link("隐私政策", destination: Legal.privacy)
                    Link("联系我们 / 技术支持", destination: Legal.support)
                }
                Section("存储") {
                    Button("清除图片缓存") { MediaCache.shared.clear(); note = "已清除缓存" }
                }
                Section {
                    DisclosureGroup("高级诊断") {
                        LabeledContent("同步", value: model.syncState.isEmpty ? "-" : model.syncState)
                        LabeledContent("推送", value: model.pushStatus.isEmpty ? "未注册" : model.pushStatus)
                        if !model.apnsError.isEmpty {
                            Text("苹果推送注册失败：\(model.apnsError)").font(.footnote).foregroundStyle(.red)
                        }
                        LabeledContent("设备令牌", value: model.pushToken.isEmpty ? "未获取" : "…" + model.pushToken.suffix(8))
                        Text("最近通知：" + (Config.sharedDefaults.string(forKey: "lastPresent") ?? "无")).font(.footnote).foregroundStyle(.secondary)
                        LabeledContent("服务器", value: Config.homeserver.replacingOccurrences(of: "https://", with: ""))
                        Text("最近通话记录：\n" + ((UserDefaults.standard.stringArray(forKey: "callLog") ?? []).suffix(14).joined(separator: "\n")))
                            .font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                        Button(testing ? "发送中…" : "发送测试推送") {
                            Task {
                                testing = true
                                testResult = await model.sendTestPush()
                                testing = false
                            }
                        }
                        .disabled(testing)
                        if let r = testResult { Text(r).font(.footnote).foregroundStyle(.secondary) }
                    }
                }
                Section {
                    Button("删除账号", role: .destructive) { showDelete = true }
                } footer: { Text("永久删除账号及数据，无法恢复。") }
                Section {
                    Button("退出登录", role: .destructive) {
                        Task { await model.logout(); dismiss() }
                    }
                }
                Section {
                    LabeledContent("版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                }
            }
            .sheet(isPresented: $showDelete) { DeleteAccountView() }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .alert("修改昵称", isPresented: $editingName) {
                TextField("昵称", text: $nameDraft)
                Button("保存") { Task { await model.updateDisplayName(nameDraft) } }
                Button("取消", role: .cancel) {}
            }
            .alert("提示", isPresented: Binding(get: { note != nil }, set: { if !$0 { note = nil } })) {
                Button("好") { note = nil }
            } message: { Text(note ?? "") }
            .onChange(of: avatarItem) { item in
                guard let item else { return }
                Task {
                    uploading = true
                    defer { uploading = false; avatarItem = nil }
                    guard let data = try? await item.loadTransferable(type: Data.self),
                          let jpeg = Self.avatarJPEG(from: data) else { note = "读取图片失败"; return }
                    note = await model.uploadAvatar(jpeg) ? "头像已更新" : "头像上传失败，请稍后重试"
                }
            }
        }
    }

    private var profileSection: some View {
        Section {
            HStack(spacing: 16) {
                PhotosPicker(selection: $avatarItem, matching: .images) {
                    ZStack {
                        AvatarView(url: model.avatarUrl, name: model.displayName, size: 72)
                        if uploading { ProgressView().padding(20).background(.ultraThinMaterial, in: Circle()) }
                    }
                }
                .buttonStyle(.plain)
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.displayName).font(.title3.bold())
                    Text("用户名：\(Config.shortName(model.userId))").font(.subheadline).foregroundStyle(.secondary)
                    Text("点击头像更换").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
            Button("修改昵称") { nameDraft = model.displayName; editingName = true }
        }
    }

    /// Centre-crop to a square and shrink, so avatars stay small and quick to load.
    private static func avatarJPEG(from data: Data) -> Data? {
        guard let img = UIImage(data: data) else { return nil }
        let side = min(img.size.width, img.size.height)
        let target: CGFloat = 512
        let scale = min(1, target / side)
        let outSize = CGSize(width: side * scale, height: side * scale)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        let out = UIGraphicsImageRenderer(size: outSize, format: fmt).image { _ in
            let origin = CGPoint(x: -(img.size.width - side) / 2 * scale, y: -(img.size.height - side) / 2 * scale)
            img.draw(in: CGRect(origin: origin, size: CGSize(width: img.size.width * scale, height: img.size.height * scale)))
        }
        return out.jpegData(compressionQuality: 0.85)
    }
}
