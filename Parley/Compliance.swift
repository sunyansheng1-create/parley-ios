import SwiftUI
import MatrixRustSDK

enum Legal {
    static let terms = URL(string: "https://im.koifortune.top/terms.html")!
    static let privacy = URL(string: "https://im.koifortune.top/privacy.html")!
    static let support = URL(string: "https://im.koifortune.top/support.html")!
    static let reportReasons = ["垃圾广告或诈骗", "骚扰、辱骂或威胁", "色情或低俗内容", "暴力、仇恨或违法内容", "其他"]
}

/// People you blocked; tap "解除" to let them contact you again.
struct BlockedUsersView: View {
    @EnvironmentObject var model: AppModel
    @State private var loading = true

    var body: some View {
        List {
            if model.ignored.isEmpty {
                Text(loading ? "加载中…" : "你还没有拉黑任何人。").foregroundStyle(.secondary)
            }
            ForEach(model.ignored, id: \.self) { id in
                HStack {
                    VStack(alignment: .leading) {
                        Text(Config.shortName(id))
                        Text(id).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("解除") { Task { await model.unblockUser(id) } }
                        .buttonStyle(.bordered)
                }
            }
        }
        .navigationTitle("已拉黑的用户")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.loadIgnored(); loading = false }
    }
}

/// Permanently delete the account (required by App Store guideline 5.1.1(v)).
struct DeleteAccountView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?
    @State private var confirm = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("删除账号后，你的账号将被永久停用，无法恢复：聊天记录、好友关系、群聊成员身份都会消失，用户名也不能再次使用。")
                        .font(.subheadline)
                } header: { Text("请先确认") }
                Section("输入密码确认是你本人操作") {
                    SecureField("密码", text: $password)
                        .textContentType(.password)
                }
                if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                Section {
                    Button(role: .destructive) { confirm = true } label: {
                        HStack { Spacer(); if busy { ProgressView() } else { Text("永久删除我的账号").bold() }; Spacer() }
                    }
                    .disabled(password.isEmpty || busy)
                }
            }
            .navigationTitle("删除账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .alert("真的要删除账号吗？", isPresented: $confirm) {
                Button("取消", role: .cancel) {}
                Button("永久删除", role: .destructive) {
                    Task {
                        busy = true
                        defer { busy = false }
                        if let e = await model.deleteAccount(password: password) { error = e }
                        else { dismiss() }
                    }
                }
            } message: { Text("此操作无法撤销。") }
        }
    }
}
