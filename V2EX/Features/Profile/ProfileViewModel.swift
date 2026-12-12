import Foundation
import Combine

@MainActor
final class ProfileViewModel: ObservableObject {
    @Published private(set) var member: V2Member?
    @Published private(set) var recentTopics: [V2Topic] = []
    @Published private(set) var isLoading = false
    @Published private(set) var loadFailed = false
    @Published private(set) var warning: String?
    @Published private(set) var usesPublicProfile = false

    private struct Identity: Equatable {
        let token: String
        let username: String
    }

    private let client: V2EXClient
    private var identity: Identity?
    private var generation = 0

    init(client: V2EXClient = .shared) {
        self.client = client
    }

    func load(token: String, sessionUsername: String) async -> Void {
        let next = Identity(token: token, username: sessionUsername)
        if identity != next {
            identity = next
            member = nil
            recentTopics = []
            warning = nil
            usesPublicProfile = false
        }
        generation += 1
        let request = generation
        isLoading = true
        loadFailed = false
        defer { if request == generation { isLoading = false } }
        guard !token.isEmpty || !sessionUsername.isEmpty else { return }

        var tokenFailure: String?
        do {
            try Task.checkCancellation()
            let fresh: V2Member
            let isPublic: Bool
            if !token.isEmpty {
                do {
                    fresh = try await client.currentMember(token: token)
                    isPublic = false
                } catch {
                    if error.isCancellation { throw error }
                    try Task.checkCancellation()
                    guard request == generation else { return }
                    tokenFailure = error.localizedDescription
                    guard !sessionUsername.isEmpty else { throw error }
                    fresh = try await client.member(username: sessionUsername)
                    isPublic = true
                }
            } else {
                fresh = try await client.member(username: sessionUsername)
                isPublic = true
            }
            try Task.checkCancellation()
            guard request == generation else { return }
            if member?.username.caseInsensitiveCompare(fresh.username) != .orderedSame {
                recentTopics = []
            }
            member = fresh
            usesPublicProfile = isPublic
            warning = tokenFailure.map { $0 + " 当前显示网页登录账号的公开资料，Token 尚未验证成功。" }

            do {
                let topics = try await client.topics(byMember: fresh.username)
                try Task.checkCancellation()
                guard request == generation else { return }
                recentTopics = topics
            } catch {
                guard !error.isCancellation, !Task.isCancelled, request == generation else { return }
                warning = [warning, "最近话题加载失败：" + error.localizedDescription].compactMap { $0 }.joined(separator: " ")
            }
        } catch {
            guard !error.isCancellation, !Task.isCancelled, request == generation else { return }
            loadFailed = member == nil
            if let tokenFailure, !sessionUsername.isEmpty {
                warning = tokenFailure + " 公开资料也未能加载：" + error.localizedDescription
            } else {
                warning = error.localizedDescription
            }
        }
    }
}
