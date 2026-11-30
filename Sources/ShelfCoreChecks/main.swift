import Foundation
import ShelfCore

@main
enum ShelfCoreChecks {
    static func main() {
        checkAddAndDeduplicate()
        checkUndoMergeAndExpiry()
        checkOutboundSnapshots()
        checkCapacityDuringUndo()
        checkPanelPlacement()
        checkShakeClassification()
        checkShakeDragGate()
        print("ShelfCoreChecks: 7 checks passed")
    }

    static func checkAddAndDeduplicate() {
        let first = entry("first")
        let second = entry("second")
        var ledger = ShelfLedger(capacity: 2)
        let result = ledger.add([first, second, first])
        expect(result.added == 2 && result.duplicates == 1, "ordered add/dedup")
        expect(ledger.entries.map(\.id) == [first.id, second.id], "stable insertion order")
        let sameNameA = entry("folder-a/report.pdf", name: "report.pdf")
        let sameNameB = entry("folder-b/report.pdf", name: "report.pdf")
        expect(ShelfLedger().adding([sameNameA, sameNameB]).added == 2, "same names remain distinct")
    }

    static func checkUndoMergeAndExpiry() {
        var ledger = ShelfLedger()
        let first = entry("a"), second = entry("b"), later = entry("c")
        _ = ledger.add([first, second])
        let snapshot = ledger.remove(ids: [first.id, second.id], now: Date(timeIntervalSince1970: 100))!
        _ = ledger.add([later])
        expect(ledger.undo(transactionID: snapshot.transactionID, now: Date(timeIntervalSince1970: 101)), "undo succeeds")
        expect(ledger.entries.map(\.id) == [first.id, second.id, later.id], "undo restores order and keeps new entries")

        let latest = ledger.remove(first.id, now: Date(timeIntervalSince1970: 200))!
        expect(!ledger.undo(transactionID: latest.transactionID, now: Date(timeIntervalSince1970: 206)), "expired undo rejected")
        ledger.clear()
        expect(ledger.entries.isEmpty && ledger.selectedEntryID == nil && ledger.undoSnapshot == nil, "Clear All empties the deck and drops an earlier Undo")
        expect(!ledger.undo(transactionID: latest.transactionID, now: Date(timeIntervalSince1970: 201)), "an earlier Undo cannot resurrect cleared items")
    }

    static func checkOutboundSnapshots() {
        var ledger = ShelfLedger()
        let first = entry("outbound-a"), second = entry("outbound-b")
        _ = ledger.add([first])
        let cancelled = ledger.beginOutbound(entryIDs: [first.id])!
        _ = ledger.finishOutbound(sessionID: cancelled.sessionID, acceptedMove: false)
        expect(ledger.entries.count == 1, "cancel preserves staged file")
        let accepted = ledger.beginOutbound(entryIDs: [first.id])!
        _ = ledger.add([second])
        expect(ledger.finishOutbound(sessionID: accepted.sessionID, acceptedMove: true).map(\.id) == [first.id], "accepted move retires snapshot")
        expect(ledger.entries.map(\.id) == [second.id], "new drop survives older session")
        expect(ledger.finishOutbound(sessionID: accepted.sessionID, acceptedMove: true).isEmpty, "duplicate callback is harmless")
    }

    static func checkCapacityDuringUndo() {
        var ledger = ShelfLedger(capacity: 2)
        _ = ledger.add([entry("cap-a"), entry("cap-b")])
        _ = ledger.remove(ids: Set(ledger.entries.map(\.id)))
        let result = ledger.add([entry("cap-c")])
        expect(result.rejected == 1 && ledger.entries.isEmpty, "undo references reserve capacity")
    }

    static func checkPanelPlacement() {
        let frame = ShelfRect(minX: -1440, minY: 0, width: 1440, height: 900)
        let point = PanelPlacement.origin(pointer: ShelfPoint(x: -5, y: 40), visibleFrame: frame)
        expect(point.x >= frame.minX + 12 && point.x + 261 <= frame.maxX - 12, "panel horizontal clamp")
        expect(point.y >= frame.minY + 12 && point.y + 326 <= frame.maxY - 12, "panel vertical clamp")
    }

    static func checkShakeClassification() {
        var classifier = ShakeClassifier()
        for (time, x) in [(0.0, 0.0), (0.08, 20.0), (0.16, 0.0), (0.24, 20.0), (0.32, 0.0)] {
            expect(!classifier.ingest(ShakeSample(timestamp: time, x: x, y: 10), fileDragIsActive: false), "shake requires current drag")
        }
        let trace = [(1.0, 0.0), (1.08, 20.0), (1.16, 0.0), (1.24, 20.0), (1.32, 0.0)]
        let results = trace.map { classifier.ingest(ShakeSample(timestamp: $0.0, x: $0.1, y: 10), fileDragIsActive: true) }
        expect(results.last == true, "horizontal reversals trigger shake")
    }

    static func checkShakeDragGate() {
        var gate = ShakeDragGate()
        let horizontal = [0, 4, 8, 12, 16, 20, 16, 12, 8, 4, 0, 4, 8, 12, 16, 20, 16, 12, 8, 4, 0]

        func trace(at start: Double, changeCount: Int, hasFiles: Bool = true, leftButtonDown: Bool = true, vertical: Bool = false) -> Int {
            horizontal.enumerated().filter { step, offset in
                gate.mouseDragged(
                    ShakeSample(timestamp: start + Double(step) * 0.016,
                                x: vertical ? 5 : Double(offset), y: vertical ? Double(offset) : 5),
                    changeCount: changeCount, hasFileType: hasFiles, leftButtonDown: leftButtonDown
                )
            }.count
        }

        expect(trace(at: 1, changeCount: 8) == 0, "motion without a new mouse-down is ignored")
        gate.mouseDown(changeCount: 8, timestamp: 2)
        expect(trace(at: 2.05, changeCount: 8) == 0, "stale file pasteboard is ignored")
        expect(trace(at: 2.5, changeCount: 9, hasFiles: false) == 0, "fresh text-only drag is ignored")
        expect(trace(at: 3, changeCount: 10, vertical: true) == 0, "vertical file drag is ignored")
        expect(trace(at: 3.6, changeCount: 10) == 1, "smooth horizontal Finder trace opens Shelf once")
        expect(trace(at: 5, changeCount: 10) == 0, "same held drag never summons twice")
        gate.mouseDown(changeCount: 10, timestamp: 6)
        expect(trace(at: 6.1, changeCount: 11, leftButtonDown: false) == 0, "released button clears pending gesture")
        expect(trace(at: 6.8, changeCount: 11) == 0, "old candidate cannot recover without a new click")
        gate.mouseDown(changeCount: 11, timestamp: 7)
        expect(trace(at: 7.1, changeCount: 12) == 1, "new held file drag can summon again")
        gate.mouseDown(changeCount: 12, timestamp: 9)
        expect(trace(at: 40, changeCount: 13) == 0, "old clicks expire")

        func lightShake(sensitivity: ShakeSensitivity, xPositions: [Double]) -> Bool {
            var gate = ShakeDragGate(sensitivity: sensitivity)
            gate.mouseDown(changeCount: 20, timestamp: 50)
            return xPositions.enumerated().contains { index, x in
                gate.mouseDragged(ShakeSample(timestamp: 50.1 + Double(index) * 0.08, x: x, y: 0),
                                  changeCount: 21, hasFileType: true, leftButtonDown: true)
            }
        }
        expect(lightShake(sensitivity: .medium, xPositions: [0, 12, 0, 12]), "medium permits two short reversals")
        expect(!lightShake(sensitivity: .medium, xPositions: [0, 9, 0, 9, 0]), "medium filters very small reversals")
        expect(lightShake(sensitivity: .high, xPositions: [0, 9, 0, 9]), "high permits shorter trackpad motion")
        expect(!lightShake(sensitivity: .high, xPositions: [0, 4, 8, 12, 16, 20, 24]), "high still ignores a straight drag")
    }

    private static func entry(_ path: String, name: String? = nil) -> ShelfEntry {
        ShelfEntry(url: URL(fileURLWithPath: "/tmp/\(path)"), identityKey: path, displayName: name)
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else { fputs("FAIL: \(message)\n", stderr); exit(1) }
    }
}

private extension ShelfLedger {
    func adding(_ entries: [ShelfEntry]) -> AddResult {
        var copy = self
        return copy.add(entries)
    }
}
