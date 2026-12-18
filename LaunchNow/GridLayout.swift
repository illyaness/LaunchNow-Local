import Foundation

extension Array where Element: Identifiable {
    // 扫描目录可以重叠，旧布局也可能有相同路径的多条记录。保留首次出现的顺序。
    func uniqueByID() -> [Element] {
        var seen = Set<Element.ID>()
        return filter { seen.insert($0.id).inserted }
    }

    var firstByID: [Element.ID: Element] {
        Dictionary(map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
}

extension LaunchpadItem {
    var isEmptySlot: Bool {
        if case .empty = self { return true }
        return false
    }
}

enum GridLayout {
    static let columns = 7
    static let rows = 5
    static let itemsPerPage = columns * rows

    // 槽位 ID 只代表位置。文件夹成员优先，顶层同一路径或同一文件夹只保留首个槽位。
    // 不能用 filter 删除重复项，否则后面的页面会整体前移。
    static func uniqueSlots(_ items: [LaunchpadItem]) -> [LaunchpadItem] {
        var occupiedPaths = Set<String>()
        var folderIDs = Set<String>()
        var result = items
        for (index, item) in items.enumerated() {
            guard case .folder(let folder) = item else { continue }
            if folderIDs.insert(folder.id).inserted {
                occupiedPaths.formUnion(folder.apps.map(\.id))
            } else {
                result[index] = .empty(UUID().uuidString)
            }
        }
        for (index, item) in items.enumerated() {
            if case .app(let app) = item, !occupiedPaths.insert(app.id).inserted {
                result[index] = .empty(UUID().uuidString)
            }
        }
        return result
    }

    // 首次扫描和后续扫描共用同一个应用清单。仅未放置的应用可以进入补位队列。
    static func rebuilding(_ items: [LaunchpadItem], apps: [AppInfo], folders: [FolderInfo],
                           hiddenPaths: Set<String>, preferredPage: Int? = nil) -> [LaunchpadItem] {
        let appsByPath = apps.firstByID
        let foldersByID = folders.firstByID
        var placed = hiddenPaths
        for folder in folders { placed.formUnion(folder.apps.map(\.id)) }
        var placedFolders = Set<String>()

        var result = items.map { item -> LaunchpadItem in
            switch item {
            case .app(let app):
                if let current = appsByPath[app.id], placed.insert(app.id).inserted {
                    return .app(current)
                }
            case .folder(let folder):
                if let current = foldersByID[folder.id], placedFolders.insert(folder.id).inserted {
                    return .folder(current)
                }
            case .empty:
                return item
            }
            return .empty(UUID().uuidString)
        }

        var missing = apps.filter { placed.insert($0.id).inserted }[...]
        if items.isEmpty {
            result = missing.map { .app($0) } + folders.uniqueByID().map { .folder($0) }
            padLastPage(&result)
            return result
        }

        if let preferredPage, !missing.isEmpty {
            padLastPage(&result)
            let last = (result.count - 1) / itemsPerPage
            for page in [preferredPage, last] where (0...last).contains(page) {
                let start = page * itemsPerPage
                for index in start..<(start + itemsPerPage) where result[index].isEmptySlot {
                    guard let app = missing.popFirst() else { break }
                    result[index] = .app(app)
                }
            }
        }
        result.append(contentsOf: missing.map { .app($0) })
        return compacted(result)
    }

    // 页内稳定补位，保留已有空槽的标识。绝不把下一页的内容拉到上一页。
    static func compacted(_ items: [LaunchpadItem]) -> [LaunchpadItem] {
        var result = items
        for start in stride(from: 0, to: items.count, by: itemsPerPage) {
            let range = start..<min(start + itemsPerPage, items.count)
            let page = items[range]
            guard let firstEmpty = page.firstIndex(where: { $0.isEmptySlot }),
                  page[firstEmpty...].contains(where: { !$0.isEmptySlot }) else { continue }
            let ordered = page.filter { !$0.isEmptySlot } + page.filter { $0.isEmptySlot }
            result.replaceSubrange(range, with: ordered)
        }
        return result
    }

    // 预览与提交共用。按稳定 ID 在传入的布局中取最新的实体，找不到时取消移动。
    static func moving(_ item: LaunchpadItem, to target: Int, in items: [LaunchpadItem]) -> [LaunchpadItem]? {
        guard !item.isEmptySlot, target >= 0, target <= items.count else { return nil }
        var result = uniqueSlots(items)
        guard let source = result.firstIndex(of: item) else { return nil }
        let moving = result[source]
        let targetStart = target / itemsPerPage * itemsPerPage

        if source / itemsPerPage == target / itemsPerPage {
            result.remove(at: source)
            result.insert(moving, at: min(target, result.count))
        } else {
            result[source] = .empty(UUID().uuidString)
            // 一次插入即可让连续满页的尾项溢出到下一页。消耗目标页或其后首个有空位
            // 的页面中的一个空槽，包括反向拖动时刚腾出的源槽，避免无谓扩页。
            let vacancy = result[targetStart...].firstIndex { $0.isEmptySlot }
            result.insert(moving, at: target)
            if let vacancy {
                result.remove(at: vacancy < target ? vacancy : vacancy + 1)
            }
            padLastPage(&result)
        }
        return compacted(result)
    }

    static func preview(_ item: LaunchpadItem, to target: Int, in items: [LaunchpadItem]) -> [LaunchpadItem]? {
        guard var slots = moving(item, to: target, in: items),
              let destination = slots.firstIndex(of: item) else { return nil }
        slots[destination] = .empty("drag_placeholder_\(item.id)")
        return slots
    }

    // 翻页时 currentPage 已经更新。旧页的悬停索引不可作为新页的落点。
    static func dropIndex(on page: Int, count: Int, pending: Int?, pointer: Int?, atLeftEdge: Bool) -> Int? {
        let start = page * itemsPerPage
        guard start >= 0, start < count else { return nil }
        let range = start..<min(start + itemsPerPage, count)
        if let pending, range.contains(pending) { return pending }
        if let pointer, range.contains(pointer) { return pointer }
        return atLeftEdge ? start : range.upperBound - 1
    }

    static func appendingPage(to items: [LaunchpadItem]) -> [LaunchpadItem] {
        var result = items
        padLastPage(&result)
        for _ in 0..<itemsPerPage { result.append(.empty(UUID().uuidString)) }
        return result
    }

    private static func padLastPage(_ items: inout [LaunchpadItem]) {
        while items.count % itemsPerPage != 0 {
            items.append(.empty(UUID().uuidString))
        }
    }
}
