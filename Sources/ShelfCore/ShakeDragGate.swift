import Foundation

public enum ShakeSensitivity: String, CaseIterable, Identifiable, Sendable {
    case low, medium, high

    public var id: Self { self }
    public var title: String { rawValue.capitalized }

    fileprivate var classifier: ShakeClassifier {
        var classifier = ShakeClassifier()
        switch self {
        case .low:
            classifier.window = 0.9
            classifier.deadZone = 6
            classifier.minimumExcursion = 44
            classifier.requiredReversals = 2
        case .medium:
            classifier.window = 1.05
            classifier.deadZone = 5
            classifier.minimumExcursion = 28
            classifier.requiredReversals = 2
        case .high:
            classifier.window = 1.25
            classifier.deadZone = 3
            classifier.minimumExcursion = 22
            classifier.requiredReversals = 2
        }
        return classifier
    }
}

/// Cursor input establishes a candidate, never a file payload. The pasteboard
/// generation and declared type are hints; only the drop destination reads URLs.
public struct ShakeDragGate: Sendable {
    public enum SampleState: String, Sendable {
        case inactive, active, inputEnded, timedOut
    }

    package enum IdleOutcome: Sendable {
        case ignored, checkpointed, fileDragStarted
    }

    private struct Baseline: Sendable {
        let changeCount: Int
        let observedAt: TimeInterval
    }

    private struct Gesture: Sendable {
        var baseline: Int
        var earlierBaseline: Int?
        var startedAt: TimeInterval
        var lastDragEvent: TimeInterval?
        var lastSample: TimeInterval?
        var fileGeneration: Int?
        var finished = false

        func effectiveBaseline(for changeCount: Int) -> Int {
            if changeCount == baseline, let earlierBaseline { return earlierBaseline }
            return baseline
        }
    }

    private static let dragGrace: TimeInterval = 0.75
    private static let startGrace: TimeInterval = 3
    private static let maxEventDelay: TimeInterval = 1.0
    private static let finderCheckpointLifetime: TimeInterval = 0.5
    private static let browserCheckpointLifetime: TimeInterval = 2
    private var lastInput: TimeInterval = -.infinity
    private var checkpoint: Baseline?
    private var gesture: Gesture?
    private var candidateChangeCount: Int?
    private var lastSummonedChangeCount: Int?
    private var classifier: ShakeClassifier
    private let allowsLatchedGeneration: Bool

    public init(sensitivity: ShakeSensitivity = .medium, allowsLatchedGeneration: Bool = true) {
        classifier = sensitivity.classifier
        self.allowsLatchedGeneration = allowsLatchedGeneration
    }

    public var isSampling: Bool { gesture.map { !$0.finished } ?? false }

    package var checkpointChangeCount: Int? { checkpoint?.changeCount }

    /// Called only for a real unpressed pointer-moved event, not on a timer.
    /// A generation change that appears while the pointer is idle starts a
    /// candidate, which covers drags that never deliver a button event to us.
    package mutating func idleMove(
        timestamp: TimeInterval, observedAt: TimeInterval,
        readCheckpoint: () -> (changeCount: Int, hasFileType: Bool, completedAt: TimeInterval)
    ) -> IdleOutcome {
        guard validInput(timestamp, observedAt: observedAt) else { return .ignored }
        if let gesture {
            guard gesture.finished,
                  timestamp - (gesture.lastDragEvent ?? gesture.startedAt) > Self.dragGrace else { return .ignored }
            self.gesture = nil
        }
        lastInput = timestamp
        let reading = readCheckpoint()
        if allowsLatchedGeneration, let checkpoint,
           checkpoint.changeCount != reading.changeCount, reading.hasFileType,
           reading.completedAt - checkpoint.observedAt <= Self.finderCheckpointLifetime {
            self.checkpoint = nil
            clearMotion()
            gesture = Gesture(baseline: reading.changeCount, earlierBaseline: checkpoint.changeCount,
                              startedAt: timestamp)
            return .fileDragStarted
        }
        checkpoint = Baseline(changeCount: reading.changeCount, observedAt: reading.completedAt)
        return .checkpointed
    }

    @discardableResult
    public mutating func mouseDown(timestamp: TimeInterval, observedAt: TimeInterval, readChangeCount: () -> Int) -> Bool {
        guard validInput(timestamp, observedAt: observedAt) else { return false }
        lastInput = timestamp
        // A drag can publish before this callback runs. Keep the candidate that
        // already qualified instead of resetting its baseline to the drag itself.
        if let gesture, !gesture.finished, gesture.fileGeneration != nil { return true }
        begin(timestamp: timestamp, dragEvent: false, readChangeCount: readChangeCount)
        return true
    }

    public mutating func mouseDown(changeCount: Int, timestamp: TimeInterval) {
        mouseDown(timestamp: timestamp, observedAt: timestamp) { changeCount }
    }

    @discardableResult
    public mutating func nativeDrag(timestamp: TimeInterval, observedAt: TimeInterval, readChangeCount: () -> Int) -> Bool {
        guard validInput(timestamp, observedAt: observedAt) else { return false }
        lastInput = timestamp
        if let gesture {
            guard !gesture.finished else { return false }
            self.gesture?.lastDragEvent = timestamp
        } else {
            begin(timestamp: timestamp, dragEvent: true, readChangeCount: readChangeCount)
        }
        return isSampling
    }

    @discardableResult
    public mutating func mouseUp(timestamp: TimeInterval) -> Bool {
        guard timestamp >= lastInput else { return false }
        lastInput = timestamp
        checkpoint = nil
        gesture = nil
        clearMotion()
        return true
    }

    public mutating func finishSampling() {
        gesture?.finished = true
        checkpoint = nil
        clearMotion()
    }

    public mutating func updateSensitivity(_ sensitivity: ShakeSensitivity) {
        finishSampling()
        classifier = sensitivity.classifier
    }

    public mutating func prepareSample(at timestamp: TimeInterval, leftButtonDown: Bool) -> SampleState {
        guard let gesture, timestamp >= gesture.startedAt else { return .inactive }
        guard timestamp - gesture.startedAt <= 30 else {
            finishSampling()
            return .timedOut
        }
        // Three Finger Drag does not set the physical left button. A recently
        // delivered drag event or a fresh file generation is equally real input.
        let dragRecent = gesture.lastDragEvent.map { timestamp - $0 <= Self.dragGrace } ?? false
        if leftButtonDown || dragRecent || (allowsLatchedGeneration && gesture.fileGeneration != nil) { return .active }
        if !allowsLatchedGeneration, gesture.fileGeneration != nil {
            finishSampling()
            return .inputEnded
        }
        guard timestamp - gesture.startedAt <= Self.startGrace else {
            finishSampling()
            return .inputEnded
        }
        // Keep sampling briefly after a Finder press so the drag can publish.
        return .active
    }

    package func isFreshGeneration(_ changeCount: Int) -> Bool {
        guard let gesture, !gesture.finished else { return false }
        return changeCount != gesture.effectiveBaseline(for: changeCount)
            && changeCount != lastSummonedChangeCount
    }

    package mutating func noteFileGeneration(_ changeCount: Int) {
        guard isFreshGeneration(changeCount) else { return }
        gesture?.fileGeneration = changeCount
    }

    public mutating func mouseDragged(
        _ sample: ShakeSample, changeCount: Int, hasFileType: Bool, leftButtonDown: Bool
    ) -> Bool {
        guard prepareSample(at: sample.timestamp, leftButtonDown: leftButtonDown) == .active,
              let gesture else { return false }
        guard sample.timestamp >= (gesture.lastSample ?? gesture.startedAt) else { return false }
        if !allowsLatchedGeneration {
            let dragRecent = gesture.lastDragEvent.map { sample.timestamp - $0 <= Self.dragGrace } ?? false
            guard leftButtonDown || dragRecent else { clearMotion(); return false }
        }
        self.gesture?.lastSample = sample.timestamp
        guard hasFileType, isFreshGeneration(changeCount) else {
            clearMotion()
            return false
        }
        self.gesture?.fileGeneration = changeCount
        if candidateChangeCount != changeCount {
            clearMotion()
            candidateChangeCount = changeCount
        }
        guard classifier.ingest(sample, fileDragIsActive: true) else { return false }
        lastSummonedChangeCount = changeCount
        finishSampling()
        return true
    }

    private func validInput(_ timestamp: TimeInterval, observedAt: TimeInterval) -> Bool {
        let delay = observedAt - timestamp
        return timestamp >= lastInput && delay >= 0 && delay <= Self.maxEventDelay
    }

    private mutating func begin(timestamp: TimeInterval, dragEvent: Bool, readChangeCount: () -> Int) {
        let earlierBaseline: Int?
        // Chromium can publish a drag before the first observed callback.
        // Allow a short pause over its source, but still require a pre-event observation.
        let lifetime = allowsLatchedGeneration ? Self.finderCheckpointLifetime : Self.browserCheckpointLifetime
        if let checkpoint, checkpoint.observedAt < timestamp,
           timestamp - checkpoint.observedAt <= lifetime {
            earlierBaseline = checkpoint.changeCount
        } else {
            earlierBaseline = nil
        }
        checkpoint = nil
        clearMotion()
        gesture = Gesture(baseline: readChangeCount(), earlierBaseline: earlierBaseline,
                          startedAt: timestamp, lastDragEvent: dragEvent ? timestamp : nil)
    }

    private mutating func clearMotion() {
        candidateChangeCount = nil
        classifier.reset()
    }
}
