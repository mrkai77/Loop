import CoreGraphics
@testable import Loop
import Testing

@MainActor
struct WindowDragManagerTests {
    private let frame = CGRect(x: 0, y: 0, width: 800, height: 900)

    @Test func releaseWithoutSnappingAllowsANewWindowLookup() {
        var drag = WindowDragManager.DragState(context: ResizeContext(padding: .zero), initialFrame: frame)
        #expect(!drag.needsWindowLookup)

        let snap = drag.finish(snappingEnabled: false)

        #expect(snap == nil)
        #expect(drag.initialFrame == nil)
        #expect(drag.needsWindowLookup)
    }

    @Test func missedLookupOnlySuppressesRetriesDuringTheSameDrag() {
        var drag = WindowDragManager.DragState(lookupFailed: true)
        #expect(!drag.needsWindowLookup)

        _ = drag.finish(snappingEnabled: false)

        #expect(drag.needsWindowLookup)
    }

    @Test func releasingDuringLookupCancelsThePendingTask() {
        // The task stays queued on this actor until the test finishes.
        let lookup = Task { @MainActor in }
        var drag = WindowDragManager.DragState(initialFrame: frame, lookupTask: lookup)
        #expect(!drag.needsWindowLookup)

        _ = drag.finish(snappingEnabled: false)

        #expect(lookup.isCancelled)
        #expect(drag.initialFrame == nil)
        #expect(drag.needsWindowLookup)
    }

    @Test func snappingPreservesTheFinishedDragAndClearsTracking() {
        let context = ResizeContext(padding: .zero, action: .init(.leftHalf))
        var drag = WindowDragManager.DragState(context: context, initialFrame: frame)

        let snap = drag.finish(snappingEnabled: true)

        #expect(snap?.context === context)
        #expect(snap?.initialFrame == frame)
        #expect(drag.needsWindowLookup)
    }
}
