import Foundation
import ShelfCore

@main
enum ShelfCoreChecks {
    static func main() {
        checkAddAndDeduplicate()
        checkUndoMergeAndExpiry()
        checkOutboundSnapshots()
        checkCapacityDuringUndo()
        checkBrowserLedger()
        checkPanelPlacement()
        checkShakeClassification()
        checkShakeDragGate()
        checkNativeShakeEventOrdering()
        checkKeptCards()
        print("ShelfCoreChecks: 10 checks passed")
    }

    static func checkKeptCards() {
        var ledger = ShelfLedger()
        let photo = entry("image.jpg"), note = entry("note.txt"), later = entry("later")
        _ = ledger.add([note, photo])
        ledger.select(photo.id)
        ledger.toggleKeep(photo.id)
        let drag = ledger.beginOutbound(entryIDs: [note.id, photo.id])!
        expect(drag.copyOnly, "a kept local file prevents moving the stack")
        ledger.toggleKeep(photo.id)
        _ = ledger.add([later])
        let removed = ledger.finishOutbound(sessionID: drag.sessionID, acceptedMove: false, acceptedCopy: true)
        expect(removed == [note] && ledger.frontEntry?.id == photo.id && ledger.frontEntry?.isKept == true, "only delivered unpinned cards leave")
        let undo = ledger.remove(photo.id)!
        expect(ledger.undo(transactionID: undo.transactionID) && ledger.entries.first?.isKept == true, "Undo restores kept state")
        ledger.toggleKeep(photo.id)
        let single = ledger.beginOutbound(entryIDs: [photo.id])!
        expect(!single.copyOnly && ledger.finishOutbound(sessionID: single.sessionID, acceptedMove: true) == [photo], "unpin restores normal file transfer")
        ledger.toggleKeep(later.id)
        ledger.clear()
        _ = ledger.add([later])
        expect(ledger.entries == [later], "Clear forgets keep state")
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

    static func checkBrowserLedger() {
        var ledger = ShelfLedger(capacity: 3)
        let local = entry("original")
        let url = ShelfLedger.validWebURL(URL(string: "https://EXAMPLE.com/p?q=1#section")!)!
        let link = ShelfEntry(url: url, identityKey: "web:\(url.absoluteString)", kind: .webLink)
        let duplicate = ShelfEntry(url: url, identityKey: link.identityKey, kind: .webLink)
        let invalid = ShelfEntry(url: URL(string: "javascript:alert(1)")!, kind: .webLink)
        let result = ledger.add([local, link, duplicate, invalid])
        expect(result.added == 2 && result.duplicates == 1 && result.rejected == 1, "browser link validation and conservative identity")
        let mixed = ledger.beginOutbound(entryIDs: ledger.entries.map(\.id))!
        expect(mixed.copyOnly, "one AppKit operation means mixed deck is copy-only")
        expect(ledger.finishOutbound(sessionID: mixed.sessionID, acceptedMove: true).isEmpty && ledger.entries.count == 2,
               "unexpected move result cannot retire mixed deck")
        let original = ledger.beginOutbound(entryIDs: [local.id])!
        expect(!original.copyOnly && ledger.finishOutbound(sessionID: original.sessionID, acceptedMove: true).count == 1,
               "selected original remains move-only in mixed deck")
        let cancelledLink = ledger.beginOutbound(entryIDs: [link.id])!
        expect(ledger.finishOutbound(sessionID: cancelledLink.sessionID, acceptedMove: false).isEmpty && ledger.entries.count == 1,
               "cancelled link drag retains its card")
        let copiedLink = ledger.beginOutbound(entryIDs: [link.id])!
        let later = entry("added-during-drag")
        _ = ledger.add([later])
        expect(ledger.finishOutbound(sessionID: copiedLink.sessionID, acceptedMove: false, acceptedCopy: true).map(\.id) == [link.id],
               "accepted link copy retires exactly the delivered snapshot")
        expect(ledger.entries.map(\.id) == [later.id], "a later drop remains after accepted copy")
        expect(ledger.finishOutbound(sessionID: copiedLink.sessionID, acceptedMove: false, acceptedCopy: true).isEmpty, "duplicate copy result is harmless")
        expect(ShelfLedger.validWebURL(URL(string: "file:///tmp/a")!) == nil, "web validation does not accept a local URL")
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
        let horizontal = [0, 4, 8, 12, 16, 20, 16, 12, 8, 4, 0, 4, 8, 12, 16, 20, 16, 12, 8, 4, 0]

        func summonCount(_ gate: inout ShakeDragGate, from start: Double, count: Int,
                         files: Bool = true, pressed: Bool = true, vertical: Bool = false) -> Int {
            horizontal.enumerated().filter { step, offset in
                gate.mouseDragged(
                    ShakeSample(timestamp: start + Double(step) * 0.016,
                                x: vertical ? 5 : Double(offset), y: vertical ? Double(offset) : 5),
                    changeCount: count, hasFileType: files, leftButtonDown: pressed
                )
            }.count
        }

        var gate = ShakeDragGate()
        expect(summonCount(&gate, from: 1, count: 8) == 0, "motion without a candidate is ignored")
        gate.mouseDown(changeCount: 8, timestamp: 2)
        expect(summonCount(&gate, from: 2.05, count: 8) == 0, "stale file pasteboard is ignored")
        expect(summonCount(&gate, from: 2.5, count: 9, files: false) == 0, "fresh text-only drag is ignored")
        expect(summonCount(&gate, from: 3, count: 10, vertical: true) == 0, "vertical file drag is ignored")
        expect(summonCount(&gate, from: 3.6, count: 10) == 1, "smooth horizontal Finder trace opens Shelf once")
        expect(summonCount(&gate, from: 5, count: 10) == 0, "same held drag never summons twice")
        gate.mouseUp(timestamp: 5.5)

        // Three Finger Drag and trackpad drags do not set the physical button bit.
        var trackpad = ShakeDragGate()
        trackpad.mouseDown(changeCount: 30, timestamp: 10)
        expect(summonCount(&trackpad, from: 10.1, count: 31, pressed: false) == 1,
               "a missing physical button bit still qualifies a fresh file drag")
        trackpad.mouseUp(timestamp: 10.5)

        var second = ShakeDragGate()
        second.mouseDown(changeCount: 40, timestamp: 12)
        expect(summonCount(&second, from: 12.1, count: 41) == 1, "a later drag can summon again")
        second.mouseUp(timestamp: 12.5)
        expect(summonCount(&second, from: 13, count: 42) == 0, "release ends the candidate")

        var plainClick = ShakeDragGate()
        plainClick.mouseDown(changeCount: 50, timestamp: 20)
        expect(plainClick.prepareSample(at: 20.5, leftButtonDown: false) == .active,
               "sampling waits for a drag to publish")
        expect(plainClick.prepareSample(at: 23.1, leftButtonDown: false) == .inputEnded,
               "a plain click stops after the start grace")
        expect(summonCount(&plainClick, from: 23.2, count: 51, pressed: false) == 0,
               "no motion after the candidate ended")

        var expiry = ShakeDragGate()
        expiry.mouseDown(changeCount: 60, timestamp: 30)
        expect(expiry.prepareSample(at: 30.2, leftButtonDown: true) == .active, "held drag samples")
        expect(expiry.prepareSample(at: 61.2, leftButtonDown: true) == .timedOut, "held gesture has a bounded lifetime")
        expect(!expiry.nativeDrag(timestamp: 92, observedAt: 92) { 61 }, "an expired candidate cannot rearm")

        var idle = ShakeDragGate()
        expect(idle.idleMove(timestamp: 100, observedAt: 100.01) { (70, false, 100.02) } == .checkpointed,
               "idle pointer records a baseline")
        expect(idle.idleMove(timestamp: 100.2, observedAt: 100.21) { (71, true, 100.22) } == .fileDragStarted,
               "a new file generation while idle starts a candidate")
        expect(summonCount(&idle, from: 100.3, count: 71, pressed: false) == 1, "idle-started candidate can summon")
        idle.mouseUp(timestamp: 100.8)

        var textIdle = ShakeDragGate()
        _ = textIdle.idleMove(timestamp: 110, observedAt: 110.01) { (80, false, 110.02) }
        expect(textIdle.idleMove(timestamp: 110.2, observedAt: 110.21) { (81, false, 110.22) } == .checkpointed,
               "a new text generation does not start a candidate")

        var late = ShakeDragGate()
        _ = late.idleMove(timestamp: 120, observedAt: 120.01) { (90, false, 120.02) }
        late.mouseDown(timestamp: 120.2, observedAt: 120.21) { 91 }
        expect(summonCount(&late, from: 120.3, count: 91, pressed: false) == 1,
               "an earlier idle snapshot recovers a down that arrived after the drag")
        late.mouseUp(timestamp: 120.8)

        var delayed = ShakeDragGate()
        expect(!delayed.mouseDown(timestamp: 130, observedAt: 132) { 100 }, "a very late callback is rejected")

        func lightShake(sensitivity: ShakeSensitivity, step: Double, xPositions: [Double]) -> Bool {
            var gate = ShakeDragGate(sensitivity: sensitivity)
            gate.mouseDown(changeCount: 200, timestamp: 140)
            return xPositions.enumerated().contains { index, x in
                gate.mouseDragged(ShakeSample(timestamp: 140.1 + Double(index) * step, x: x, y: 0),
                                  changeCount: 201, hasFileType: true, leftButtonDown: true)
            }
        }
        expect(lightShake(sensitivity: .medium, step: 0.08, xPositions: [0, 12, 0, 12]), "medium permits two short reversals")
        expect(!lightShake(sensitivity: .medium, step: 0.08, xPositions: [0, 9, 0, 9, 0]), "medium filters very small reversals")
        expect(lightShake(sensitivity: .high, step: 0.08, xPositions: [0, 9, 0, 9]), "high permits shorter motion")
        expect(lightShake(sensitivity: .high, step: 0.25, xPositions: [0, 30, 0, 30]), "high permits slow trackpad reversals")
        expect(lightShake(sensitivity: .medium, step: 0.25, xPositions: [0, 30, 0, 30]), "medium permits slow reversals")
        expect(!lightShake(sensitivity: .high, step: 0.08, xPositions: [0, 4, 8, 12, 16, 20, 24]), "high still ignores a straight drag")
    }

    static func checkNativeShakeEventOrdering() {
        let positions = [0.0, 12.0, 0.0, 12.0]

        func trace(_ gate: inout ShakeDragGate, from start: Double, count: Int,
                   pressed: Bool = true, dragEvents: Bool = false) -> [Bool] {
            positions.enumerated().map { index, x in
                let time = start + Double(index) * 0.08
                if dragEvents {
                    gate.nativeDrag(timestamp: time - 0.01, observedAt: time) { count }
                }
                return gate.mouseDragged(ShakeSample(timestamp: time, x: x, y: 0),
                                         changeCount: count, hasFileType: true, leftButtonDown: pressed)
            }
        }

        let shake = [false, false, false, true]
        let ignored = [false, false, false, false]

        var gate = ShakeDragGate()
        expect(gate.nativeDrag(timestamp: 1, observedAt: 1.01) { 10 }, "fresh Finder drag event arms without a down")
        expect(trace(&gate, from: 1.02, count: 10, pressed: false, dragEvents: true) == ignored,
               "the first generation is ambiguous when the down was missed")
        expect(trace(&gate, from: 1.4, count: 11, pressed: false, dragEvents: true) == shake,
               "a new generation plus drag events bridges the missing button bit")
        expect(trace(&gate, from: 1.8, count: 12, pressed: false, dragEvents: true) == ignored,
               "a consumed candidate cannot reopen with a new generation")
        expect(gate.mouseUp(timestamp: 2.2), "release closes the consumed candidate")
        expect(!gate.nativeDrag(timestamp: 2.1, observedAt: 2.23) { 12 }, "a callback queued before release cannot rearm")

        var late = ShakeDragGate()
        _ = late.idleMove(timestamp: 3, observedAt: 3.01) { (12, false, 3.02) }
        late.mouseDown(timestamp: 3.08, observedAt: 3.15) { 13 }
        expect(trace(&late, from: 3.16, count: 13, pressed: false) == shake,
               "an earlier idle snapshot recovers a down that arrived after the drag")
        late.mouseUp(timestamp: 3.8)

        var ambiguous = ShakeDragGate()
        _ = ambiguous.idleMove(timestamp: 5.1, observedAt: 5.19) { (14, false, 5.25) }
        ambiguous.nativeDrag(timestamp: 5.2, observedAt: 5.26) { 15 }
        expect(trace(&ambiguous, from: 5.28, count: 15, pressed: false, dragEvents: true) == ignored,
               "an idle snapshot taken after the gesture started is not an earlier baseline")

        var expired = ShakeDragGate()
        _ = expired.idleMove(timestamp: 6, observedAt: 6.01) { (15, false, 6.02) }
        expired.nativeDrag(timestamp: 6.8, observedAt: 6.81) { 16 }
        expect(trace(&expired, from: 6.82, count: 16, pressed: false, dragEvents: true) == ignored,
               "an expired idle snapshot cannot qualify the first generation")

        var browserLate = ShakeDragGate(allowsLatchedGeneration: false)
        _ = browserLate.idleMove(timestamp: 7, observedAt: 7.01) { (16, false, 7.02) }
        browserLate.nativeDrag(timestamp: 8.1, observedAt: 8.17) { 17 }
        expect(trace(&browserLate, from: 8.18, count: 17, pressed: false, dragEvents: true) == shake,
               "a browser can publish before the first observed callback after a short pause over the drag source")
        browserLate.mouseUp(timestamp: 8.5)
        browserLate.nativeDrag(timestamp: 8.6, observedAt: 8.61) { 17 }
        expect(trace(&browserLate, from: 8.62, count: 17, pressed: true) == ignored,
               "release clears the earlier baseline and prevents reuse of the last drag board")

        var browserExpired = ShakeDragGate(allowsLatchedGeneration: false)
        _ = browserExpired.idleMove(timestamp: 9, observedAt: 9.01) { (17, false, 9.02) }
        browserExpired.nativeDrag(timestamp: 12, observedAt: 12.01) { 18 }
        expect(trace(&browserExpired, from: 12.02, count: 18, pressed: true) == ignored,
               "a browser's old observation cannot qualify an already-published generation")

        var mixed = ShakeDragGate()
        mixed.mouseDown(changeCount: 20, timestamp: 10)
        for (index, x) in positions.enumerated() {
            let time = 10.1 + Double(index) * 0.08
            expect(!mixed.mouseDragged(ShakeSample(timestamp: time, x: x, y: 0),
                                       changeCount: index < 2 ? 21 : 22, hasFileType: index != 1,
                                       leftButtonDown: true),
                   "motion cannot accumulate across an unsupported type or generation change")
        }

        var held = ShakeDragGate()
        held.mouseDown(changeCount: 30, timestamp: 20)
        expect(trace(&held, from: 20.1, count: 31, pressed: false) == shake, "a held trackpad drag can summon")
        held.updateSensitivity(.high)
        expect(!held.nativeDrag(timestamp: 20.9, observedAt: 20.91) { 32 }, "sensitivity change does not rearm the drag")

        var probe = ShakeDragGate()
        probe.mouseDown(changeCount: 40, timestamp: 30)
        expect(!probe.isFreshGeneration(40) && probe.isFreshGeneration(41), "only a fresh generation is probed for file types")
        expect(!probe.mouseDragged(ShakeSample(timestamp: 30.1, x: 12, y: 0),
                                   changeCount: 41, hasFileType: false, leftButtonDown: true),
               "a generation without a declared file URL cannot seed the motion trace")
        expect(trace(&probe, from: 30.2, count: 41) == shake,
               "a file URL published later in the same generation can qualify new motion")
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
