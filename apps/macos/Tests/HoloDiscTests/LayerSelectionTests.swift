import Foundation
import Testing
@testable import HoloDiscCore

@Suite("Multi-layer selection & z-order engine")
struct LayerSelectionTests {
    private func makeLayers(_ names: [String]) -> [DiscLayer] {
        names.map { name in
            DiscLayer(name: name, content: .model3D(.empty))
        }
    }

    @Test func plainClickSelectsOnlyTargetAndSetsPrimaryAndAnchor() {
        let layers = makeLayers(["A", "B", "C"])
        let ordered = layers.map(\.id)
        var sel = LayerSelection()

        sel.click(ordered[1], orderedIDs: ordered, modifiers: [])
        #expect(sel.ids == [ordered[1]])
        #expect(sel.primaryID == ordered[1])
        #expect(sel.anchorID == ordered[1])
        #expect(sel.singleID == ordered[1])
        #expect(sel.count == 1)
        #expect(!sel.isMultiple)

        sel.click(ordered[2], orderedIDs: ordered, modifiers: [])
        #expect(sel.ids == [ordered[2]])
        #expect(sel.primaryID == ordered[2])
        #expect(sel.anchorID == ordered[2])
    }

    @Test func commandClickTogglesMembershipAndRepairsPrimaryAndAnchor() {
        let layers = makeLayers(["A", "B", "C", "D"])
        let ordered = layers.map(\.id)
        var sel = LayerSelection()

        sel.click(ordered[0], orderedIDs: ordered, modifiers: [])
        sel.click(ordered[2], orderedIDs: ordered, modifiers: .command)
        #expect(sel.ids == [ordered[0], ordered[2]])
        #expect(sel.primaryID == ordered[2])
        #expect(sel.anchorID == ordered[2])
        #expect(sel.isMultiple)
        #expect(sel.singleID == nil)
        #expect(sel.orderedIDs(in: ordered) == [ordered[0], ordered[2]])

        // Add third layer with Command.
        sel.click(ordered[3], orderedIDs: ordered, modifiers: .command)
        #expect(sel.ids == [ordered[0], ordered[2], ordered[3]])
        #expect(sel.primaryID == ordered[3])
        #expect(sel.anchorID == ordered[3])

        // Remove primary & anchor (ordered[3]) -> repairs to first remaining in orderedIDs (ordered[0]).
        sel.click(ordered[3], orderedIDs: ordered, modifiers: .command)
        #expect(sel.ids == [ordered[0], ordered[2]])
        #expect(sel.primaryID == ordered[0])
        #expect(sel.anchorID == ordered[0])

        // Remove non-primary (ordered[2]) -> keeps primary and anchor on ordered[0].
        sel.click(ordered[2], orderedIDs: ordered, modifiers: .command)
        #expect(sel.ids == [ordered[0]])
        #expect(sel.primaryID == ordered[0])
        #expect(sel.anchorID == ordered[0])
        #expect(sel.singleID == ordered[0])

        // Remove last selected layer -> empty selection.
        sel.click(ordered[0], orderedIDs: ordered, modifiers: .command)
        #expect(sel.isEmpty)
        #expect(sel.primaryID == nil)
        #expect(sel.anchorID == nil)
    }

    @Test func shiftClickSelectsContiguousRangeAndPreservesAnchorOnPivot() {
        let layers = makeLayers(["A", "B", "C", "D", "E"])
        let ordered = layers.map(\.id)
        var sel = LayerSelection()

        // Without anchor, Shift-click falls back to selectOnly.
        sel.click(ordered[2], orderedIDs: ordered, modifiers: .shift)
        #expect(sel.ids == [ordered[2]])
        #expect(sel.primaryID == ordered[2])
        #expect(sel.anchorID == ordered[2])

        // Shift-click downward to E -> selects C..E, preserves anchor C.
        sel.click(ordered[4], orderedIDs: ordered, modifiers: .shift)
        #expect(sel.ids == Set([ordered[2], ordered[3], ordered[4]]))
        #expect(sel.primaryID == ordered[4])
        #expect(sel.anchorID == ordered[2])

        // Shift-click upward to A -> pivots around preserved anchor C to select A..C.
        sel.click(ordered[0], orderedIDs: ordered, modifiers: .shift)
        #expect(sel.ids == Set([ordered[0], ordered[1], ordered[2]]))
        #expect(sel.primaryID == ordered[0])
        #expect(sel.anchorID == ordered[2])
    }

    @Test func shiftCommandClickUnionsDisjointRanges() {
        let layers = makeLayers(["A", "B", "C", "D", "E", "F"])
        let ordered = layers.map(\.id)
        var sel = LayerSelection()

        // Select A..B.
        sel.click(ordered[0], orderedIDs: ordered, modifiers: [])
        sel.click(ordered[1], orderedIDs: ordered, modifiers: .shift)
        #expect(sel.ids == Set([ordered[0], ordered[1]]))

        // Command-click D to add disjoint anchor D.
        sel.click(ordered[3], orderedIDs: ordered, modifiers: .command)
        #expect(sel.ids == Set([ordered[0], ordered[1], ordered[3]]))
        #expect(sel.anchorID == ordered[3])

        // Shift+Command-click F -> unions D..F with existing A..B, preserving anchor D.
        sel.click(ordered[5], orderedIDs: ordered, modifiers: [.shift, .command])
        #expect(sel.ids == Set([ordered[0], ordered[1], ordered[3], ordered[4], ordered[5]]))
        #expect(sel.primaryID == ordered[5])
        #expect(sel.anchorID == ordered[3])
        #expect(sel.orderedIDs(in: ordered) == [ordered[0], ordered[1], ordered[3], ordered[4], ordered[5]])
    }

    @Test func selectAllAndSetHandlePopulatedAndEmptyLists() {
        let layers = makeLayers(["A", "B", "C"])
        let ordered = layers.map(\.id)
        var sel = LayerSelection()

        sel.selectAll(ordered)
        #expect(sel.ids == Set(ordered))
        #expect(sel.primaryID == ordered.first)
        #expect(sel.anchorID == ordered.first)

        sel.set([ordered[1], ordered[2], UUID()], orderedIDs: ordered)
        #expect(sel.ids == Set([ordered[1], ordered[2]]))
        #expect(sel.primaryID == ordered[1])
        #expect(sel.anchorID == ordered[1])

        sel.selectAll([])
        #expect(sel.isEmpty)
        #expect(sel.primaryID == nil)
        #expect(sel.anchorID == nil)
    }

    @Test func reconcilePrunesStaleIDsAndRespectsFallbackToLast() {
        let layers = makeLayers(["A", "B", "C", "D"])
        let ordered = layers.map(\.id)
        var sel = LayerSelection(ids: [ordered[1], ordered[3]], primaryID: ordered[3], anchorID: ordered[3])

        // Remove D only: B remains selected and becomes primary/anchor.
        let withoutD = [ordered[0], ordered[1], ordered[2]]
        sel.reconcile(validOrderedIDs: withoutD, fallbackToLast: true)
        #expect(sel.ids == [ordered[1]])
        #expect(sel.primaryID == ordered[1])
        #expect(sel.anchorID == ordered[1])

        // Remove B too with fallbackToLast = true -> falls back to last valid (C).
        let onlyAC = [ordered[0], ordered[2]]
        sel.reconcile(validOrderedIDs: onlyAC, fallbackToLast: true)
        #expect(sel.ids == [ordered[2]])
        #expect(sel.primaryID == ordered[2])
        #expect(sel.anchorID == ordered[2])

        // Remove C with fallbackToLast = false -> clears selection.
        sel.reconcile(validOrderedIDs: [ordered[0]], fallbackToLast: false)
        #expect(sel.isEmpty)
        #expect(sel.primaryID == nil)
        #expect(sel.anchorID == nil)
    }

    @Test func moveLayersAndCanMoveLayersPreserveRelativeZOrderAndBounds() {
        var layers = makeLayers(["0", "1", "2", "3", "4"])
        let ids = layers.map(\.id)

        // Disjoint selection: 0 and 2.
        let disjoint: Set<UUID> = [ids[0], ids[2]]
        #expect(canMoveLayers(disjoint, in: layers, by: 1))
        #expect(canMoveLayers(disjoint, in: layers, by: -1))

        // Move forward by 1: [0, 1, 2, 3, 4] -> [1, 0, 3, 2, 4]
        #expect(moveLayers(disjoint, in: &layers, by: 1))
        #expect(layers.map(\.name) == ["1", "0", "3", "2", "4"])

        // Move forward by 1 again: [1, 0, 3, 2, 4] -> [1, 3, 0, 4, 2]
        #expect(moveLayers(disjoint, in: &layers, by: 1))
        #expect(layers.map(\.name) == ["1", "3", "0", "4", "2"])

        // Move forward by 1 again: 2 is at top, 0 slides up past 4 -> [1, 3, 4, 0, 2]
        #expect(moveLayers(disjoint, in: &layers, by: 1))
        #expect(layers.map(\.name) == ["1", "3", "4", "0", "2"])

        // Now 0 and 2 are packed at the top -> cannot move further forward.
        #expect(!canMoveLayers(disjoint, in: layers, by: 1))
        #expect(!moveLayers(disjoint, in: &layers, by: 1))
        #expect(layers.map(\.name) == ["1", "3", "4", "0", "2"])

        // Move backward by 2: [1, 3, 4, 0, 2] -> [1, 3, 0, 2, 4] -> [1, 0, 2, 3, 4]
        #expect(canMoveLayers(disjoint, in: layers, by: -2))
        #expect(moveLayers(disjoint, in: &layers, by: -2))
        #expect(layers.map(\.name) == ["1", "0", "2", "3", "4"])

        // Move backward by 5 (clamps at bottom): [0, 2, 1, 3, 4]
        #expect(moveLayers(disjoint, in: &layers, by: -5))
        #expect(layers.map(\.name) == ["0", "2", "1", "3", "4"])
        #expect(!canMoveLayers(disjoint, in: layers, by: -1))
        #expect(!moveLayers(disjoint, in: &layers, by: -1))
    }

    @Test func moveLayersSingleLayerMatchesDirectSwap() {
        var layers = makeLayers(["A", "B", "C"])
        let bID: Set<UUID> = [layers[1].id]

        #expect(moveLayers(bID, in: &layers, by: 1))
        #expect(layers.map(\.name) == ["A", "C", "B"])
        #expect(!canMoveLayers(bID, in: layers, by: 1))
        #expect(canMoveLayers(bID, in: layers, by: -1))
        #expect(moveLayers(bID, in: &layers, by: -1))
        #expect(layers.map(\.name) == ["A", "B", "C"])
    }

    @Test func expandedDisplayMoveOffsetsExpandsOnlyWhenDraggingSelectedInMultiSelection() {
        let displayLayers = makeLayers(["Top", "Mid1", "Mid2", "Bottom"])
        let ids = displayLayers.map(\.id)
        let multi: Set<UUID> = [ids[0], ids[2]]

        // Dragging a selected row expands to all selected display indices.
        let expanded = expandedDisplayMoveOffsets(IndexSet(integer: 2), selectedIDs: multi, displayLayers: displayLayers)
        #expect(expanded == IndexSet([0, 2]))

        // Dragging an unselected row leaves offsets unchanged.
        let unselected = expandedDisplayMoveOffsets(IndexSet(integer: 1), selectedIDs: multi, displayLayers: displayLayers)
        #expect(unselected == IndexSet(integer: 1))

        // Single selection leaves offsets unchanged.
        let single = expandedDisplayMoveOffsets(IndexSet(integer: 0), selectedIDs: [ids[0]], displayLayers: displayLayers)
        #expect(single == IndexSet(integer: 0))
    }
}
