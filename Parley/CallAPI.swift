import Foundation

/// Thin client for the Parley call service (https://im.koifortune.top/call/v1).
enum CallAPI {
    struct Reply {
        let status: Int
        let json: [String: Any]
    }

    /// Returns the HTTP status and decoded JSON. Only transport problems throw.
    static func send(_ path: String, method: String = "POST", body: [String: Any]? = nil,
                     timeout: TimeInterval = 8) async throws -> Reply {
        guard let token = SessionStore.load()?.accessToken,
              let url = URL(string: Config.callBase + path) else {
            return Reply(status: 401, json: ["error": "unauthorized"])
        }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.timeoutInterval = timeout
        r.cachePolicy = .reloadIgnoringLocalCacheData
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if method != "GET" {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body ?? [:])
        }
        let (data, resp) = try await URLSession.shared.data(for: r)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return Reply(status: status, json: obj)
    }
}
