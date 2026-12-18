import AppKit
import Foundation

enum MoveMatrix {
    private static let capacity = 35

    static func run() {
        var cases = 0
        let icon = NSImage(size: NSSize(width: 1, height: 1))
        for counts in [[35, 35, 35, 35], [35, 1, 35, 7], [1, 35, 3, 35], [17, 0, 35, 1]] {
            var slots: [LaunchpadItem] = []
            for page in counts.indices {
                let length = page == counts.count - 1 ? counts[page] : capacity
                for offset in 0..<length {
                    let id = String(slots.count)
                    let url = URL(fileURLWithPath: "/Synthetic/\(id).app", isDirectory: true)
                    let app = AppInfo(name: "Example", icon: icon, url: url)
                    if offset >= counts[page] {
                        slots.append(.empty(id))
                    } else if offset == 0 {
                        slots.append(.folder(FolderInfo(id: id, name: "Tools", apps: [app])))
                    } else {
                        slots.append(.app(app))
                    }
                }
            }

            for source in slots.indices where counts[source / capacity] > 0 {
                let offset = source % capacity
                guard offset == 0 || offset == counts[source / capacity] - 1 else { continue }
                for page in counts.indices where page != source / capacity {
                    let start = page * capacity
                    let end = min(start + capacity, slots.count) - 1
                    let targets = start == end ? [start] : [start, (start + end) / 2, end]
                    for target in targets {
                        cases += 1
                        check(slots, counts: counts, source: source, target: target)
                    }
                }
            }
        }
        print("Passed \(cases) cross-page moves")
    }

    private static func check(_ slots: [LaunchpadItem], counts: [Int], source: Int, target: Int) {
        let context = "\(counts), move \(source) → \(target)"
        guard let result = GridLayout.moving(slots[source], to: target, in: slots) else {
            preconditionFailure(context)
        }

        // Check the global order independently of the number of page boundaries crossed.
        let moving = slots[source]
        var order = slots.filter {
            if case .empty = $0 { return false }
            return $0 != moving
        }
        var sizes = counts
        let destination = target / capacity
        sizes[source / capacity] -= 1
        let insertion = sizes.prefix(destination).reduce(0, +) + min(target % capacity, sizes[destination])
        order.insert(moving, at: insertion)
        if case .folder(let original) = moving {
            guard case .folder(let moved) = result.first(where: { $0 == moving }) else {
                preconditionFailure(context)
            }
            precondition(moved.apps == original.apps && moved.name == original.name, context)
        }

        // Only a consecutive run of full pages can propagate an overflow.
        var page = destination
        while page < sizes.count && sizes[page] == capacity { page += 1 }
        if page == sizes.count { sizes.append(0) }
        sizes[page] += 1
        precondition((result.count + capacity - 1) / capacity == sizes.count, context)
        var index = 0
        for page in sizes.indices {
            let slice = result.dropFirst(page * capacity).prefix(capacity)
            let count = sizes[page]
            precondition(slice.prefix(count).elementsEqual(order[index..<(index + count)]), context)
            for slot in slice.dropFirst(count) {
                guard case .empty = slot else { preconditionFailure(context) }
            }
            index += count
        }
    }
}
