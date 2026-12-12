import Foundation

struct ReplyReadResult {
    let replies: [V2Reply]
    let warning: String?
    let isComplete: Bool

    func keepingMoreComplete(_ cached: [V2Reply]) -> [V2Reply] {
        !isComplete && cached.count > replies.count ? cached : replies
    }
}

extension V2EXClient {
    /// Reads only. A failed refresh must never retry the reply submission.
    func readReplies(topicID: Int, expectedCount: Int, token: String) async throws -> ReplyReadResult {
        let expected = max(0, expectedCount)
        if token.isEmpty {
            let publicReplies = try await replies(topicID: topicID)
            return ReplyReadResult(replies: Self.orderedReplies(publicReplies),
                                   warning: publicReplies.count < expected
                                       ? "公开接口返回的回复不完整，可能尚未包含最新回复。可在设置中配置并验证 Access Token。" : nil,
                                   isComplete: publicReplies.count >= expected)
        }

        let pageCount = min(20, max(1, Int(ceil(Double(expected) / 20.0))))
        var pages: [Int: [V2Reply]] = [:]
        var failures: [Int: String] = [:]
        // Check the first page before fanning out, so a rejected token does not cause 20 failures.
        do {
            pages[1] = try await topicRepliesPaged(id: topicID, page: 1, token: token)
        } catch {
            if error.isCancellation { throw error }
            try Task.checkCancellation()
            failures[1] = error.localizedDescription
        }
        if failures.isEmpty, pageCount > 1 {
            try await withThrowingTaskGroup(of: ReplyReadPage.self) { group in
                for page in 2...pageCount {
                    group.addTask {
                        do {
                            let replies = try await self.topicRepliesPaged(id: topicID, page: page, token: token)
                            return ReplyReadPage(page: page, replies: replies, failure: nil)
                        } catch {
                            if error.isCancellation { throw error }
                            try Task.checkCancellation()
                            return ReplyReadPage(page: page, replies: [], failure: error.localizedDescription)
                        }
                    }
                }
                for try await result in group {
                    if let failure = result.failure { failures[result.page] = failure }
                    else { pages[result.page] = result.replies }
                }
            }
        }
        try Task.checkCancellation()

        // Floors are derived from array positions: never compress a missing page into the list.
        var prefix: [V2Reply] = []
        for page in 1...pageCount {
            guard let batch = pages[page] else { break }
            prefix.append(contentsOf: batch)
            if batch.count < 20 { break }
        }
        let collected = Self.orderedReplies(prefix)
        if failures.isEmpty {
            let complete = collected.count >= expected
            return ReplyReadResult(replies: collected,
                                   warning: complete ? nil : "回复尚未加载完整（本次最多读取 400 条），最新回复可能未显示，请重试或到网页查看。",
                                   isComplete: complete)
        }

        let firstFailedPage = failures.keys.min() ?? 1
        let reason = failures[firstFailedPage] ?? "回复接口暂时不可用。"
        do {
            let fallback = Self.orderedReplies(try await replies(topicID: topicID))
            try Task.checkCancellation()
            // Keep one contiguous source, rather than merging snapshots with incompatible floors.
            let selected = fallback.count > collected.count ? fallback : collected
            return ReplyReadResult(replies: selected,
                                   warning: reason + " 当前仅显示可读取的回复；公开接口可能延迟或不完整，刚发表的回复可能尚未显示。请重试读取，不要重复发表。",
                                   isComplete: false)
        } catch {
            if error.isCancellation { throw error }
            try Task.checkCancellation()
            return ReplyReadResult(replies: collected,
                                   warning: reason + " 公开回复读取也失败：" + error.localizedDescription + " 请重试读取，不要重复发表。",
                                   isComplete: false)
        }
    }

    private static func orderedReplies(_ replies: [V2Reply]) -> [V2Reply] {
        var byID: [Int: V2Reply] = [:]
        for reply in replies { byID[reply.id] = reply }
        return byID.values.sorted { $0.id < $1.id }
    }
}

private struct ReplyReadPage {
    let page: Int
    let replies: [V2Reply]
    let failure: String?
}
