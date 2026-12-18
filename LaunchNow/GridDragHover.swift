import Foundation

/// The layout is saved on mouse-up. Keep the receiving tile's identity while the
/// dragged icon moves into it, then expose the committed folder in one handoff.
struct FolderLanding {
    let target: LaunchpadItem
    let folder: FolderInfo
    let memberIndex: Int

    init?(target: LaunchpadItem, folder: FolderInfo, member: AppInfo) {
        guard let index = folder.apps.firstIndex(of: member) else { return nil }
        self.target = target
        self.folder = folder
        memberIndex = index
    }

    func visibleSlots(in committed: [LaunchpadItem]) -> [LaunchpadItem] {
        guard let index = committed.firstIndex(of: .folder(folder)) else { return committed }
        var slots = committed
        slots[index] = target
        return slots
    }
}

/// 让位只改变预览。命中测试始终使用按下时的布局，不能被预览里的空槽遮住。
enum GridDragHover: Equatable {
    case none
    case waiting(index: Int, anchor: CGPoint)
    case reorder(index: Int)
    case folder(index: Int)

    private static let movementTolerance: CGFloat = 8
    private static let exitPadding: CGFloat = 12

    var index: Int? {
        switch self {
        case .none: return nil
        case .waiting(let index, _), .reorder(let index), .folder(let index): return index
        }
    }

    func updated(dragging: LaunchpadItem, in snapshot: [LaunchpadItem], at index: Int,
                 point: CGPoint, center: CGPoint, iconSize: CGFloat, folderOnly: Bool,
                 gap: Int? = nil) -> Self {
        if let gap, snapshot.indices.contains(gap) {
            guard !folderOnly else { return .none }
            if case .app = dragging { return waitingToReorder(at: gap, point: point) }
            return .reorder(index: gap)
        }
        guard snapshot.indices.contains(index), snapshot[index] != dragging else { return .none }
        guard case .app = dragging, !snapshot[index].isEmptySlot else {
            return folderOnly ? .none : .reorder(index: index)
        }

        // 叠到图标上就可以松手。退出范围稍大，避免手抖让高亮反复消失。
        let padding = self == .folder(index: index) ? Self.exitPadding : 0
        let distance = max(abs(point.x - center.x), abs(point.y - center.y))
        if distance <= iconSize * 0.6 + padding {
            return .folder(index: index)
        }
        guard !folderOnly else { return .none }
        return waitingToReorder(at: index, point: point)
    }

    private func waitingToReorder(at index: Int, point: CGPoint) -> Self {
        // 只有在同一格的外沿停稳才让位。缓慢靠近中心时继续留出瞄准时间。
        if self == .reorder(index: index) { return self }
        if case .waiting(index, let anchor) = self,
           hypot(point.x - anchor.x, point.y - anchor.y) <= Self.movementTolerance {
            return self
        }
        return .waiting(index: index, anchor: point)
    }
}
