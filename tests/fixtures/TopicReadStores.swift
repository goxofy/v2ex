import Foundation

// In-memory adapters for the standalone runner; no account data or disk caches are touched.
@MainActor
final class TopicDetailCacheStore {
    struct Snapshot {
        let topic: V2Topic
        let replies: [V2Reply]
        let appends: [TopicAppend]
        let topicViews: Int?
        let savedAt: Date
    }

    private var snapshots: [Int: Snapshot] = [:]
    private(set) var saveCount = 0

    func snapshot(for id: Int) -> Snapshot? { snapshots[id] }

    func save(topic: V2Topic, replies: [V2Reply], appends: [TopicAppend], topicViews: Int?) -> Void {
        saveCount += 1
        snapshots[topic.id] = Snapshot(topic: topic, replies: replies, appends: appends,
                                       topicViews: topicViews, savedAt: Date())
    }
}

@MainActor
final class OfflineStore {
    struct SavedTopic {
        let topic: V2Topic
        let replies: [V2Reply]
        let savedAt: Date
    }

    func bundle(for id: Int) -> SavedTopic? { nil }
}
