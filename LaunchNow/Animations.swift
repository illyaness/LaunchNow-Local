import SwiftUI

enum DragSettings {
    static let speedRange = 0.5...2.0
    static let delayRange = 0.2...2.0
    static let defaultSpeed = 1.0
    static let defaultDelay = 1.0

    static func speed(_ value: Double?) -> Double {
        guard let value, speedRange.contains(value) else { return defaultSpeed }
        return value
    }

    static func delay(_ value: Double?) -> Double {
        guard let value, delayRange.contains(value) else { return defaultDelay }
        return value
    }
}

enum LNAnimations {
    static let smooth: Animation = .smooth
    static let easeInOut: Animation = .easeInOut(duration: 0.3)
    static let folder: Animation = .smooth(duration: 0.35)

    static func drag(speed: Double) -> Animation {
        .smooth(duration: 0.36 / DragSettings.speed(speed))
    }

    static func absorb(speed: Double) -> Animation {
        .smooth(duration: 0.44 / DragSettings.speed(speed))
    }
}

