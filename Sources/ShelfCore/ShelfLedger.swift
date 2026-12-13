import Foundation

public enum ShelfEntryKind: String, Sendable, Hashable { case local, webLink, ownedImage }

public struct ShelfImageSize: Hashable, Sendable {
    public let width: Int
    public let height: Int

    package init?(width: Int, height: Int) {
        guard width > 0, height > 0, width <= 16_384, height <= 16_384,
              width * height <= 40_000_000 else { return nil }
        self.width = width
        self.height = height
    }

    package var pixels: Int { width * height }
}

public struct ShelfEntry: Identifiable, Hashable, Sendable {
    public let kind: ShelfEntryKind
    public let sourceURL: URL?
    public let id: UUID
    public let url: URL
    public let identityKey: String
    public let displayName: String
    public let isDirectory: Bool
    public let byteCount: Int64?
    public let imageSize: ShelfImageSize?
    public fileprivate(set) var isKept = false
    public var requiresCopy: Bool { isKept || kind != .local }

    public init(
        id: UUID = UUID(),
        url: URL,
        identityKey: String? = nil,
        displayName: String? = nil,
        isDirectory: Bool = false,
        byteCount: Int64? = nil,
        kind: ShelfEntryKind = .local,
        sourceURL: URL? = nil,
        imageSize: ShelfImageSize? = nil
    ) {
        self.imageSize = imageSize
        self.kind = kind
        self.sourceURL = sourceURL
        self.id = id
        self.url = url
        self.identityKey = identityKey ?? url.standardizedFileURL.absoluteString
        self.displayName = displayName ?? url.lastPathComponent
        self.isDirectory = isDirectory
        self.byteCount = byteCount
    }
}

public struct ShelfUndoSnapshot: Sendable {
    public let transactionID: UUID
    public let entries: [ShelfEntry]
    public let originalIndices: [Int]
    public let expiresAt: Date
}

public struct OutboundSnapshot: Sendable {
    public let sessionID: UUID
    public let entryIDs: [UUID]
    public let identityKeys: [String]
    public let copyOnly: Bool
}

public struct AddResult: Equatable, Sendable {
    public var added = 0
    public var duplicates = 0
    public var rejected = 0

    public init(rejected: Int = 0) { self.rejected = rejected }
}

public struct ShelfLedger: Sendable {
    public static let defaultCapacity = 50
    public static let undoDuration: TimeInterval = 5

    public private(set) var entries: [ShelfEntry] = []
    public private(set) var undoSnapshot: ShelfUndoSnapshot?
    public private(set) var selectedEntryID: UUID?
    public private(set) var activeOutbound: [UUID: OutboundSnapshot] = [:]
    public let capacity: Int

    public init(capacity: Int = ShelfLedger.defaultCapacity) {
        self.capacity = max(1, capacity)
    }

    public var frontEntry: ShelfEntry? {
        if let selectedEntryID, let selected = entries.first(where: { $0.id == selectedEntryID }) {
            return selected
        }
        return entries.first
    }

    public var retainedIdentityKeys: Set<String> {
        var keys = Set(entries.map(\.identityKey))
        if let undoSnapshot { keys.formUnion(undoSnapshot.entries.map(\.identityKey)) }
        return keys
    }

    public var retainedReferenceCount: Int { retainedIdentityKeys.count }

    public static func validWebURL(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil else { return nil }
        parts.scheme = scheme
        parts.host = host.lowercased()
        return parts.url
    }

    @discardableResult
    public mutating func add(_ incoming: [ShelfEntry]) -> AddResult {
        var result = AddResult()
        var knownKeys = Set(entries.map(\.identityKey))
        if let undoSnapshot { knownKeys.formUnion(undoSnapshot.entries.map(\.identityKey)) }

        for entry in incoming {
            guard entry.kind == .webLink ? Self.validWebURL(entry.url) != nil : entry.url.isFileURL else {
                result.rejected += 1
                continue
            }
            guard knownKeys.insert(entry.identityKey).inserted else {
                result.duplicates += 1
                continue
            }
            guard retainedReferenceCount < capacity else {
                result.rejected += 1
                knownKeys.remove(entry.identityKey)
                continue
            }
            entries.append(entry)
            result.added += 1
        }
        if selectedEntryID == nil { selectedEntryID = entries.first?.id }
        return result
    }

    public mutating func select(_ id: UUID) {
        guard entries.contains(where: { $0.id == id }) else { return }
        selectedEntryID = id
    }

    public mutating func clear() {
        entries.removeAll()
        selectedEntryID = nil
        undoSnapshot = nil
    }

    public mutating func remove(_ id: UUID, now: Date = .now) -> ShelfUndoSnapshot? {
        remove(ids: [id], now: now)
    }

    public mutating func remove(ids: Set<UUID>, now: Date = .now) -> ShelfUndoSnapshot? {
        let indices = entries.indices.filter { ids.contains(entries[$0].id) }
        guard !indices.isEmpty else { return nil }
        let snapshot = ShelfUndoSnapshot(
            transactionID: UUID(),
            entries: indices.map { entries[$0] },
            originalIndices: indices,
            expiresAt: now.addingTimeInterval(Self.undoDuration)
        )
        entries.removeAll { ids.contains($0.id) }
        if let selectedEntryID, ids.contains(selectedEntryID) { self.selectedEntryID = entries.first?.id }
        undoSnapshot = snapshot
        return snapshot
    }

    @discardableResult
    public mutating func undo(transactionID: UUID, now: Date = .now) -> Bool {
        guard let snapshot = undoSnapshot,
              snapshot.transactionID == transactionID,
              now <= snapshot.expiresAt else { return false }

        var merged = entries
        for (offset, item) in snapshot.entries.enumerated() {
            guard !merged.contains(where: { $0.identityKey == item.identityKey }) else { continue }
            let requestedIndex = snapshot.originalIndices.indices.contains(offset)
                ? snapshot.originalIndices[offset]
                : merged.endIndex
            merged.insert(item, at: min(requestedIndex, merged.endIndex))
        }
        entries = merged
        if selectedEntryID == nil { selectedEntryID = snapshot.entries.first?.id }
        undoSnapshot = nil
        return true
    }

    public mutating func expireUndo(transactionID: UUID) {
        guard undoSnapshot?.transactionID == transactionID else { return }
        undoSnapshot = nil
    }

    public mutating func update(_ entry: ShelfEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index] = entry
    }

    public mutating func toggleKeep(_ id: UUID) {
        // Keep the operation offered at drag start consistent through completion.
        guard !activeOutbound.values.contains(where: { $0.entryIDs.contains(id) }),
              let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].isKept.toggle()
    }

    public mutating func beginOutbound(entryIDs: [UUID]) -> OutboundSnapshot? {
        let selected = entries.filter { entryIDs.contains($0.id) }
        guard !selected.isEmpty else { return nil }
        let snapshot = OutboundSnapshot(
            sessionID: UUID(),
            entryIDs: selected.map(\.id),
            identityKeys: selected.map(\.identityKey),
            copyOnly: selected.contains(where: \.requiresCopy)
        )
        activeOutbound[snapshot.sessionID] = snapshot
        return snapshot
    }

    @discardableResult
    public mutating func finishOutbound(sessionID: UUID, acceptedMove: Bool, acceptedCopy: Bool = false) -> [ShelfEntry] {
        guard let snapshot = activeOutbound.removeValue(forKey: sessionID) else { return [] }
        guard acceptedCopy || (!snapshot.copyOnly && acceptedMove) else { return [] }
        let ids = Set(snapshot.entryIDs).subtracting(entries.lazy.filter(\.isKept).map(\.id))
        let retired = entries.filter { ids.contains($0.id) }
        entries.removeAll { ids.contains($0.id) }
        if let selectedEntryID, ids.contains(selectedEntryID) { self.selectedEntryID = entries.first?.id }
        return retired
    }
}

public enum ShelfTheme: String, CaseIterable, Codable, Sendable {
    case light
    case dark
}

package enum ShelfAppearancePreference: String, CaseIterable, Sendable {
    case system
    case light
    case dark

    package init(savedValue: String?) {
        self = savedValue == "liquidGlass" ? .dark : Self(rawValue: savedValue ?? "") ?? .system
    }

    package func resolve(systemTheme: ShelfTheme) -> ShelfTheme {
        switch self {
        case .system: systemTheme
        case .light: .light
        case .dark: .dark
        }
    }
}

public struct ShelfPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

public struct ShelfRect: Equatable, Sendable {
    public var minX: Double
    public var minY: Double
    public var width: Double
    public var height: Double
    public init(minX: Double, minY: Double, width: Double, height: Double) {
        self.minX = minX; self.minY = minY; self.width = width; self.height = height
    }
    public var maxX: Double { minX + width }
    public var maxY: Double { minY + height }
}

public enum PanelPlacement {
    public static func origin(pointer: ShelfPoint, visibleFrame: ShelfRect, panelWidth: Double = 261, panelHeight: Double = 326, margin: Double = 12, offset: Double = 18) -> ShelfPoint {
        var x = pointer.x + offset
        var y = pointer.y - panelHeight - offset
        if x + panelWidth > visibleFrame.maxX - margin { x = pointer.x - panelWidth - offset }
        if y < visibleFrame.minY + margin { y = pointer.y + offset }
        x = min(max(x, visibleFrame.minX + margin), visibleFrame.maxX - panelWidth - margin)
        y = min(max(y, visibleFrame.minY + margin), visibleFrame.maxY - panelHeight - margin)
        return ShelfPoint(x: x, y: y)
    }
}

public struct ShakeSample: Equatable, Sendable {
    public let timestamp: TimeInterval
    public let x: Double
    public let y: Double
    public init(timestamp: TimeInterval, x: Double, y: Double) {
        self.timestamp = timestamp; self.x = x; self.y = y
    }
}

public struct ShakeClassifier: Sendable {
    public var window: TimeInterval = 0.5
    public var deadZone: Double = 6
    public var minimumExcursion: Double = 36
    public var requiredReversals: Int = 3
    public var cooldown: TimeInterval = 0.8
    private var samples: [ShakeSample] = []
    private var lastTrigger: TimeInterval = -.infinity

    public init() {}

    public mutating func reset() { samples.removeAll(keepingCapacity: true) }

    public mutating func ingest(_ sample: ShakeSample, fileDragIsActive: Bool) -> Bool {
        guard fileDragIsActive else { reset(); return false }
        samples.append(sample)
        samples.removeAll { sample.timestamp - $0.timestamp > window }
        if samples.count > 128 { samples.removeFirst(samples.count - 128) }
        guard sample.timestamp - lastTrigger >= cooldown, let first = samples.first else { return false }

        var reversals = 0
        var direction = 0
        var extremeX = first.x
        var horizontalTravel = 0.0
        var verticalTravel = 0.0
        var previousY = first.y
        for point in samples.dropFirst() {
            verticalTravel += abs(point.y - previousY)
            previousY = point.y
            let delta = point.x - extremeX
            let nextDirection = delta > 0 ? 1 : -1
            // Keep tracking the extremum through small samples. A movement in the
            // opposite direction counts only after it clears the reversal threshold.
            if direction == nextDirection || abs(delta) >= deadZone * 2 {
                if direction != 0 && direction != nextDirection { reversals += 1 }
                direction = nextDirection
                horizontalTravel += abs(delta)
                extremeX = point.x
            }
        }
        // Reversals already reject vertical motion. Keep only a weak dominance
        // check so a diagonal or slightly vertical shake is not discarded.
        guard reversals >= requiredReversals, horizontalTravel >= minimumExcursion,
              horizontalTravel > verticalTravel * 0.5 else { return false }
        lastTrigger = sample.timestamp
        reset()
        return true
    }
}
