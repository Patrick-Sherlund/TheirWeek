import Foundation

enum LiveUpdates {
    static func listen(client: BackendClient, user: String, changed: @escaping @Sendable () async -> Void) async {
        while !Task.isCancelled {
            do { try await subscribe(client:client,user:user,changed:changed) } catch { }
            if Task.isCancelled { return }
            try? await Task.sleep(for:.seconds(5))
        }
    }

    private static func subscribe(client: BackendClient, user: String, changed: @escaping @Sendable () async -> Void) async throws {
        guard var url = URLComponents(url:client.base,resolvingAgainstBaseURL:false) else { throw URLError(.badURL) }
        url.scheme = "wss"
        url.path = "/realtime/v1/websocket"
        url.queryItems = [URLQueryItem(name:"apikey",value:client.key),URLQueryItem(name:"vsn",value:"1.0.0")]
        guard let endpoint = url.url else { throw URLError(.badURL) }
        let socket = URLSession(configuration:.ephemeral).webSocketTask(with:endpoint)
        let topic = "realtime:mailbox-" + user
        let access = try await client.accessToken()
        let join: [String:Any] = ["topic":topic,"event":"phx_join","ref":"1","payload":["access_token":access,"config":["postgres_changes":[["event":"INSERT","schema":"public","table":"family_invalidations","filter":"recipient_id=eq."+user]]]]]
        socket.resume()
        try await withTaskCancellationHandler {
            defer { socket.cancel(with:.goingAway,reason:nil) }
            try await socket.send(.string(String(decoding:try JSONSerialization.data(withJSONObject:join),as:UTF8.self)))
            let heartbeat = Task {
                var sequence = 2
                while !Task.isCancelled {
                    try await Task.sleep(for:.seconds(20))
                    try await socket.send(.string("{\"topic\":\"phoenix\",\"event\":\"heartbeat\",\"payload\":{},\"ref\":\"\(sequence)\"}"))
                    sequence += 1
                    let token = try await client.accessToken()
                    let renew = ["topic":topic,"event":"access_token","payload":["access_token":token],"ref":"\(sequence)"] as [String:Any]
                    try await socket.send(.string(String(decoding:try JSONSerialization.data(withJSONObject:renew),as:UTF8.self)))
                    sequence += 1
                }
            }
            defer { heartbeat.cancel() }
            while !Task.isCancelled {
                let message = try await socket.receive()
                let data: Data
                switch message { case .data(let bytes): data = bytes; case .string(let text): data = Data(text.utf8); @unknown default: continue }
                let json = try JSONSerialization.jsonObject(with:data) as? [String:Any]
                switch json?["event"] as? String {
                case "postgres_changes": await changed()
                case "phx_close","phx_error": return
                default: break
                }
            }
        } onCancel: { socket.cancel(with:.goingAway,reason:nil) }
    }
}
