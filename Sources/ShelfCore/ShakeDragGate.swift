import Foundation

public enum ShakeSensitivity: String, CaseIterable, Identifiable, Sendable {
    case low, medium, high

    public var id: Self { self }
    public var title: String { rawValue.capitalized }

    fileprivate var classifier: ShakeClassifier {
        var classifier = ShakeClassifier()
        switch self {
        case .low:
            classifier.window = 0.6
            classifier.deadZone = 7
            classifier.minimumExcursion = 46
        case .medium:
            classifier.window = 0.72
            classifier.deadZone = 5
            classifier.minimumExcursion = 32
            classifier.requiredReversals = 2
        case .high:
            classifier.window = 0.85
            classifier.deadZone = 4
            classifier.minimumExcursion = 26
            classifier.requiredReversals = 2
        }
        return classifier
    }
}

/// A fresh file pasteboard can qualify a mouse gesture to show the panel.
/// Only the panel's drop destination can accept the files.
public struct ShakeDragGate: Sendable {
    private var start: (changeCount: Int, timestamp: TimeInterval)?
    private var candidateChangeCount: Int?
    private var classifier: ShakeClassifier
    private var didSummon = false

    public init(sensitivity: ShakeSensitivity = .medium) {
        classifier = sensitivity.classifier
    }

    public mutating func mouseDown(changeCount: Int, timestamp: TimeInterval) {
        mouseUp()
        start = (changeCount, timestamp)
    }

    public mutating func mouseUp() {
        start = nil
        candidateChangeCount = nil
        didSummon = false
        classifier.reset()
    }

    public mutating func mouseDragged(
        _ sample: ShakeSample, changeCount: Int, hasFileType: Bool, leftButtonDown: Bool
    ) -> Bool {
        guard let start, leftButtonDown, sample.timestamp >= start.timestamp,
              sample.timestamp - start.timestamp <= 30 else {
            mouseUp()
            return false
        }
        guard !didSummon else { return false }
        guard changeCount != start.changeCount, hasFileType else {
            candidateChangeCount = nil
            classifier.reset()
            return false
        }
        if candidateChangeCount != changeCount {
            classifier.reset()
            candidateChangeCount = changeCount
        }
        didSummon = classifier.ingest(sample, fileDragIsActive: true)
        return didSummon
    }
}
