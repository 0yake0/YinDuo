import CodaCore
import Foundation

// 待播清单：队列编辑纯规则。单测 scripts/test-play-queue.sh（抽 enum PlayQueueEdit 编译跑）。
// 不变量：items 无重复 id；index 永远指着正在放的那首（它被挪动时 index 跟着走，不打断播放）。

enum PlayQueueEdit {
    struct State<T: Identifiable>: Equatable where T: Equatable {
        var items: [T]
        var index: Int
    }

    /// 插到当前这首后面；队列里已有就先挪走（不出重复）。空队列 = 只有它、index 0。
    static func playNext<T>(_ item: T, in s: State<T>) -> State<T> {
        guard s.items.indices.contains(s.index) else { return State(items: [item], index: 0) }
        let current = s.items[s.index].id
        if current == item.id { return s }
        var items = s.items.filter { $0.id != item.id }
        let at = (items.firstIndex { $0.id == current } ?? 0)
        items.insert(item, at: at + 1)
        return State(items: items, index: at)
    }

    /// 删一首；正在放的那首不删（返回 nil）。
    static func remove<T>(at i: Int, in s: State<T>) -> State<T>? {
        guard s.items.indices.contains(i), i != s.index else { return nil }
        var items = s.items
        items.remove(at: i)
        return State(items: items, index: i < s.index ? s.index - 1 : s.index)
    }

    /// 同 SwiftUI onMove(fromOffsets:toOffset:)；正在放的那首跟着挪。
    static func move<T>(_ source: [Int], to destination: Int, in s: State<T>) -> State<T> {
        let picked = source.filter(s.items.indices.contains).sorted()
        guard !picked.isEmpty, (0...s.items.count).contains(destination) else { return s }
        let currentID = s.items.indices.contains(s.index) ? s.items[s.index].id : nil
        let moving = picked.map { s.items[$0] }
        var rest = s.items.enumerated().filter { !picked.contains($0.offset) }.map(\.element)
        let at = destination - picked.filter { $0 < destination }.count
        rest.insert(contentsOf: moving, at: max(0, min(rest.count, at)))
        let index = currentID.flatMap { id in rest.firstIndex { $0.id == id } } ?? s.index
        return State(items: rest, index: index)
    }

    /// 清空当前这首后面的。
    static func clearAfter<T>(_ s: State<T>) -> State<T> {
        guard s.items.indices.contains(s.index) else { return s }
        return State(items: Array(s.items.prefix(s.index + 1)), index: s.index)
    }
}
