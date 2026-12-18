import AppKit
import Foundation

@main
struct GridLayoutTests {
    private static let icon = NSImage(size: NSSize(width: 1, height: 1))

    private static func app(_ n: Int) -> AppInfo {
        // Deliberately give different bundles the same display name.
        AppInfo(name: "Example", icon: icon,
                url: URL(fileURLWithPath: "/Synthetic/\(n)/Example.app", isDirectory: true))
    }

    private static func visible(_ items: [LaunchpadItem]) -> [LaunchpadItem] {
        items.filter { !$0.isEmptySlot }
    }

    static func main() {
        precondition(GridLayout.itemsPerPage == 35)
        firstScanAndRefresh()
        duplicateSlots()
        dragAndHandoff()
        folderHover()
        slowApproach()
        gapPlacement()
        dropAlignment()
        rowWrapping()
        folderLanding()
        dragPreferences()
        edgeFlips()
        MoveMatrix.run()
        print("Grid layout tests passed")
    }

    private static func firstScanAndRefresh() {
        for count in [0, 1, 17, 34, 35, 36, 70, 71] {
            let apps = (0..<count).map(app)
            let scan = apps + apps.reversed()
            let layout = GridLayout.rebuilding([], apps: scan, folders: [], hiddenPaths: [], preferredPage: 0)
            precondition(visible(layout) == apps.map { .app($0) })
            precondition(layout.count == (count + 34) / 35 * 35)
            let again = GridLayout.rebuilding(layout, apps: scan.reversed(), folders: [],
                                              hiddenPaths: [], preferredPage: 0)
            precondition(again == layout)
        }

        let folder = FolderInfo(id: "folder", name: "Work", apps: [app(2), app(1)])
        let layout = GridLayout.rebuilding([], apps: (0...4).map(app), folders: [folder],
                                           hiddenPaths: [app(3).id])
        precondition(visible(layout) == [.app(app(0)), .app(app(4)), .folder(folder)])
        let second = GridLayout.appendingPage(to: layout)
        let updated = GridLayout.rebuilding(second, apps: (0...5).map(app) + [app(5)],
                                            folders: [folder], hiddenPaths: [app(3).id], preferredPage: 1)
        precondition(Array(updated.prefix(35)) == layout && updated[35] == .app(app(5)))
        precondition(visible(updated).count == 4)
    }

    private static func duplicateSlots() {
        let a = app(0)
        let samePath = AppInfo(name: "Renamed", icon: icon, url: URL(fileURLWithPath: a.id, isDirectory: false))
        precondition(a == samePath && [a, samePath].uniqueByID().count == 1)
        precondition([a, samePath].firstByID[a.id]?.name == a.name)

        // Different slot IDs, same app path and same folder ID. Keep other page boundaries intact.
        let folder = FolderInfo(id: "keep", name: "Tools", apps: [app(3)])
        var dirty = (0..<70).map { LaunchpadItem.empty("slot-\($0)") }
        dirty[0] = .app(a)
        dirty[1] = .app(app(3))
        dirty[2] = .folder(folder)
        dirty[35] = .app(samePath)
        dirty[36] = .folder(folder)
        dirty[37] = .app(app(4))
        let clean = GridLayout.uniqueSlots(dirty)
        precondition(clean.count == dirty.count && clean[37] == dirty[37])
        precondition(clean[1].isEmptySlot && clean[35].isEmptySlot && clean[36].isEmptySlot)
        precondition(visible(clean) == [.app(a), .folder(folder), .app(app(4))])
        precondition(GridLayout.uniqueSlots(clean) == clean)
        let moved = GridLayout.moving(.app(a), to: 36, in: dirty)!
        precondition(visible(Array(moved.prefix(35))) == [.folder(folder)])
        precondition(visible(Array(moved.suffix(35))) == [.app(a), .app(app(4))])
    }

    private static func dragAndHandoff() {
        let full = (0..<70).map { LaunchpadItem.app(app($0)) }
        let reverse = GridLayout.moving(full[35], to: 0, in: full)!
        precondition(reverse.count == 70 && reverse[0] == full[35] && reverse[35] == full[34])
        let forward = GridLayout.moving(full[0], to: 35, in: full)!
        precondition(forward.count == 105 && forward[34].isEmptySlot && forward[70] == full[69])
        let rescanned = GridLayout.rebuilding(forward, apps: (0..<70).map(app), folders: [],
                                              hiddenPaths: [], preferredPage: 1)
        precondition(rescanned == forward)
        var sparse = full
        sparse[37] = .empty("gap")
        let lateDrop = GridLayout.moving(full[3], to: 47, in: sparse)!
        precondition(lateDrop.count == 70 && lateDrop[46] == full[3] && lateDrop[69] == full[69])
        precondition(visible(lateDrop).count == 69)
        let same = GridLayout.moving(full[0], to: 34, in: full)!
        precondition(same[34] == full[0] && same.suffix(35) == full.suffix(35))
        precondition(GridLayout.moving(.app(app(99)), to: 1, in: full) == nil)
        precondition(GridLayout.moving(full[0], to: -1, in: full) == nil)
        precondition(GridLayout.moving(full[0], to: 71, in: full) == nil)
        precondition(GridLayout.moving(.empty("0"), to: 0, in: full) == nil)

        // A preview must not mutate the snapshot, retain the source tile or displace unrelated pages.
        for (source, target) in [(0, 34), (0, 35), (52, 3), (69, 0)] {
            let preview = GridLayout.preview(full[source], to: target, in: full)!
            let final = GridLayout.moving(full[source], to: target, in: full)!
            precondition(preview.count == final.count && !preview.contains(full[source]))
            let destination = final.firstIndex(of: full[source])!
            precondition(preview[destination].isEmptySlot)
            for i in final.indices where i != destination {
                precondition(preview[i] == final[i] || (preview[i].isEmptySlot && final[i].isEmptySlot))
            }
        }

        // Drag out of a folder via its temporary top-level slot, then across an edge onto a new page.
        let folder = FolderInfo(id: "stable", name: "Work", apps: [app(77)])
        let short: [LaunchpadItem] = [.folder(folder), .app(app(78))]
        let extended = GridLayout.appendingPage(to: short)
        precondition(extended.count == 70 && short.count == 2)
        let handoff = GridLayout.moving(short[1], to: 69, in: extended)!
        precondition(handoff[35] == short[1] && visible(handoff) == short)
        // During a drag a rescan can add apps or change the folder snapshot.
        var latest = folder
        latest.apps.append(app(79))
        let current: [LaunchpadItem] = [.folder(latest), .app(app(78)), .app(app(80))]
        let moved = GridLayout.moving(short[0], to: 35, in: GridLayout.appendingPage(to: current))!
        guard case .folder(let result) = moved[35] else { preconditionFailure("Folder lost") }
        precondition(result.apps == latest.apps && moved[1] == .app(app(80)))
        precondition(GridLayout.moving(short[0], to: 0, in: [.app(app(80))]) == nil)
    }

    private static func folderHover() {
        let folder = LaunchpadItem.folder(FolderInfo(id: "folder", name: "Tools", apps: [app(50)]))
        var slots = (0..<70).map { LaunchpadItem.app(app($0)) }
        slots[2] = folder
        slots[69] = .empty("last")
        let center = CGPoint(x: 200, y: 100)
        // 80 pt icons start accepting folder drops 48 pt from the cell center.
        func hover(_ state: GridDragHover, _ x: CGFloat, at index: Int = 1,
                   source: Int = 0, option: Bool = false) -> GridDragHover {
            state.updated(dragging: slots[source], in: slots, at: index,
                          point: CGPoint(x: x, y: 100), center: center, iconSize: 80, folderOnly: option)
        }

        // A human passes through the outer zone first. Small tremors do not restart the timer,
        // while deliberate movement gives the user more time to reach the center.
        precondition(Duration.seconds(DragSettings.defaultDelay) == .seconds(1))
        let edge = hover(.none, 120)
        precondition(edge == .waiting(index: 1, anchor: CGPoint(x: 120, y: 100)))
        precondition(hover(edge, 125) == edge)
        let nearer = hover(edge, 145)
        precondition(nearer == .waiting(index: 1, anchor: CGPoint(x: 145, y: 100)))
        let active = hover(nearer, 154)
        precondition(active == .folder(index: 1) && hover(.none, 200) == active)
        precondition(hover(active, 142) == active && hover(active, 120) == edge)
        precondition(hover(active, 200, at: 2) == .folder(index: 2))
        precondition(hover(edge, 120, at: 36) != edge)
        precondition(hover(edge, 200, at: 36) == .folder(index: 36))

        // Once the timer has fired, a preview placeholder must not swallow a later center hit.
        let moved = GridDragHover.reorder(index: 1)
        let preview = GridLayout.preview(slots[0], to: 1, in: slots)!
        precondition(preview[1].isEmptySlot && hover(moved, 120) == moved)
        precondition(hover(moved, 200) == active)
        precondition(hover(moved, 120, option: true) == .none)
        precondition(hover(edge, 200, option: true) == active)
        precondition(hover(active, 200, at: 0) == .none)
        precondition(hover(edge, 200, at: 69) == .reorder(index: 69))
        precondition(hover(edge, 200, at: 69, option: true) == .none)
        precondition(hover(.none, 200, source: 2) == .reorder(index: 1))
        precondition(hover(.none, 200, source: 2, option: true) == .none)
        precondition(hover(.none, 200, at: 70) == .none)
        print("Folder hover tests passed")
    }

    // Replay a deliberately slow pointer at 60 Hz. A single direct jump to the center
    // cannot reproduce a reorder that happened on the way through the outer zone.
    private static func slowApproach() {
        let size = CGSize(width: 767, height: 464)
        let slots = (0..<35).map { LaunchpadItem.app(app($0)) }
        let target = 8
        func center(_ index: Int) -> CGPoint {
            GeometryUtils.cellCenter(for: index, containerSize: size, pageIndex: 0, columnWidth: 89,
                                     appHeight: 80, columns: 7, columnSpacing: 24, rowSpacing: 16,
                                     pageSpacing: 100, currentPage: 0)
        }
        let end = center(target)
        for source in [0, 1, 7, 9, 15, 16] {
            let start = center(source)
            for iconSize: CGFloat in [32, 64, 96] {
                var hover = GridDragHover.none
                var lastChange = 0
                for frame in 0...480 {
                    let t = CGFloat(frame) / 480
                    let p = CGPoint(x: start.x + t * (end.x - start.x), y: start.y + t * (end.y - start.y))
                    let index = GeometryUtils.indexAt(point: p, containerSize: size, pageIndex: 0,
                                                      columnWidth: 89, appHeight: 80, columns: 7,
                                                      columnSpacing: 24, rowSpacing: 16, pageSpacing: 100,
                                                      currentPage: 0, itemsPerPage: 35)!
                    // The view's cancellable task can only fire if its ID stays unchanged for a second.
                    if case .waiting = hover {
                        precondition(Duration.seconds(Double(frame - lastChange) / 60) < Duration.seconds(DragSettings.defaultDelay))
                    }
                    let next = hover.updated(dragging: slots[source], in: slots, at: index, point: p,
                                             center: center(index), iconSize: iconSize, folderOnly: false)
                    if case .reorder = next { preconditionFailure("Reordered during approach") }
                    if next != hover { lastChange = frame }
                    hover = next
                }
                precondition(hover == .folder(index: target))
            }
        }
        print("Passed 18 simulated eight-second approaches")
    }

    private static func gapPlacement() {
        let slots = (0..<70).map { LaunchpadItem.app(app($0)) }
        func gap(_ nearest: Int, _ delta: CGFloat, _ source: Int?) -> Int? {
            GeometryUtils.gapIndex(nearest: nearest, point: CGPoint(x: delta, y: 0),
                                   center: .zero, columnWidth: 90, columns: 7, count: slots.count, source: source)
        }
        for (source, destination) in [(0, 1), (4, 2), (36, 2)] {
            // Both halves of the space between B and C give A,B,C the same new order.
            let localSource = source < 35 ? source : nil
            for (nearest, delta) in [(1, CGFloat(53)), (2, -53)] {
                let index = gap(nearest, delta, localSource)
                precondition(index == destination)
                let hover = GridDragHover.none.updated(dragging: slots[source], in: slots, at: nearest,
                    point: CGPoint(x: delta, y: 0), center: .zero, iconSize: 96, folderOnly: false, gap: index)
                guard case .waiting = hover else { preconditionFailure("Gap mistaken for folder") }
                let quickDrop = GridLayout.dropIndex(on: 0, count: slots.count, pending: hover.index,
                                                     pointer: nearest, atLeftEdge: false)!
                let final = GridLayout.moving(slots[source], to: quickDrop, in: slots)!
                precondition(final[destination - 1] == slots[1] && final[destination] == slots[source])
                precondition(final[destination + 1] == slots[2])
            }
        }
        precondition(gap(6, 52, 0) == nil && gap(7, -52, 0) == nil)
        precondition(gap(2, 0, 0) == nil && gap(69, 52, 0) == nil)
        precondition(gap(1, 52, 1) == 1 && gap(2, -52, 2) == 2)
        print("Gap insertion tests passed")
    }

    @MainActor
    private static func dropAlignment() {
        let size = CGSize(width: 86, height: 96)
        let release = CGPoint(x: 627, y: 131)
        var placement = DragPlacement(pointer: release, travel: .zero)
        let start = placement.effectValue(size: size)
        precondition(start.m31 == 584 && start.m32 == 83)
        placement.travel = CGSize(width: -3, height: 9)
        let end = placement.effectValue(size: size)
        precondition(end.m31 == 581 && end.m32 == 92)
        print("Release alignment tests passed")
    }

    @MainActor
    private static func rowWrapping() {
        // A last-column tile travels at most half a cell to the edge. It is invisible
        // at the instant the position switches from one edge to the other.
        for columns: CGFloat in [6, 7] {
            for sample in 0...100 {
                let p = CGFloat(sample) / 100
                let wrap = GridRowWrap(row: 2 + p, rowWidth: columns * 110, rowHeight: 96)
                let x = (columns - 1) * 110 * (1 - p) + wrap.correction.width
                let y = p * 96 + wrap.correction.height
                precondition(abs(y) < 0.001 || abs(y - 96) < 0.001)
                precondition(x >= (columns - 1) * 110 || x <= 0.001)
                if sample == 50 { precondition(wrap.visibility == 0) }
                if sample == 0 || sample == 100 { precondition(wrap.visibility == 1) }
            }
        }
        print("Row wrap tests passed")
    }

    private static func folderLanding() {
        let apps = (0..<6).map(app)
        var folder = FolderInfo(name: "Tools", apps: Array(apps.prefix(2)))
        let target = LaunchpadItem.app(apps[1])
        let landing = FolderLanding(target: target, folder: folder, member: apps[0])!
        let committed = [LaunchpadItem.folder(folder), .app(apps[2])]
        precondition(landing.memberIndex == 0 && landing.visibleSlots(in: committed) == [target, .app(apps[2])])
        precondition(committed.first == .folder(folder))
        for index in 2...5 {
            let previous = LaunchpadItem.folder(folder)
            folder.apps.append(apps[index])
            let drop = FolderLanding(target: previous, folder: folder, member: apps[index])!
            guard case .folder(let shown) = drop.visibleSlots(in: [.folder(folder)])[0] else {
                preconditionFailure("Lost folder during flight")
            }
            precondition(shown.apps.count == index && drop.memberIndex == index)
        }
        for side: CGFloat in [24, 63.5, 64, 72, 117] {
            let layout = FolderIconLayout(side: side)
            let frames = (0..<4).compactMap { layout.frame(for: $0) }
            precondition(frames.count == 4 && layout.frame(for: 4) == nil)
            precondition(frames[0].maxX < frames[1].minX && frames[1].maxY < frames[3].minY)
            precondition(frames.allSatisfy { CGRect(x: 0, y: 0, width: side, height: side).contains($0) })
        }
        print("Folder landing tests passed")
    }

    private static func dragPreferences() {
        precondition(DragSettings.speed(nil) == 1 && DragSettings.delay(nil) == 1)
        precondition(DragSettings.speed(0) == 1 && DragSettings.delay(.nan) == 1)
        for speed in [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2] { precondition(DragSettings.speed(speed) == speed) }
        for delay in [0.2, 0.8, 1.6, 2] { precondition(DragSettings.delay(delay) == delay) }
    }

    private static func edgeFlips() {
        precondition(GridLayout.dropIndex(on: 1, count: 105, pending: 34, pointer: 40, atLeftEdge: false) == 40)
        precondition(GridLayout.dropIndex(on: 1, count: 105, pending: 72, pointer: nil, atLeftEdge: true) == 35)
        precondition(GridLayout.dropIndex(on: 1, count: 105, pending: nil, pointer: nil, atLeftEdge: false) == 69)
        precondition(GridLayout.dropIndex(on: 2, count: 71, pending: 60, pointer: nil, atLeftEdge: false) == 70)
        precondition(GridLayout.dropIndex(on: 1, count: 35, pending: 0, pointer: nil, atLeftEdge: false) == nil)
    }
}
