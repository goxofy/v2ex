import SwiftUI

// Only the endpoint is substituted; the browser and evidence/state machine are production code.
enum V2EXEndpoint {
    static func url(_ path: String) -> URL {
        let arguments = ProcessInfo.processInfo.arguments
        let index = arguments.firstIndex(of: "--scenario")
        let scenario = index.flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil } ?? "same-path"
        var parts = URLComponents(string: "http://127.0.0.1:\(ProbeConfig.port)\(path)")!
        parts.queryItems = [URLQueryItem(name: "case", value: scenario)]
        return parts.url!
    }
}

@main
struct WebLoginProbe: App {
    var body: some Scene { WindowGroup { ProbeView() } }
}

private struct ProbeView: View {
    @StateObject private var proxy = WebLoginProxy()
    @State private var message = "waiting"
    @State private var open = true
    @State private var accepted = 0

    var body: some View {
        VStack {
            Text("accepted=\(accepted)").accessibilityIdentifier("accepted")
            Text(message).accessibilityIdentifier("message")
            HStack {
                Button("Confirm again") { proxy.confirmLogin() }
                Button("Close") { open = false; message = "closed" }
            }
            if open {
                WebLoginView(onLoggedIn: { cookie, name in
                    if cookie.contains("PB3_SESSION=fixture") && name == "fixture_user" {
                        accepted += 1
                        message = "saved"
                        open = false
                    } else { message = "invalid fixture credentials" }
                }, onVerifyingChanged: { busy in
                    if busy { message = "verifying" }
                }, onMessageChanged: { value in
                    if let value { message = value }
                }, proxy: proxy)
            }
        }
    }
}
