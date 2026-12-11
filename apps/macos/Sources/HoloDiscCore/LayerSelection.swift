import Foundation

/// Keyboard modifiers that affect layer selection semantics.
public struct SelectionModifiers: OptionSet, Sendable, Hashable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let shift = SelectionModifiers(rawValue: 1 << 0)
    public static let command = SelectionModifiers(rawValue: 1 << 1)
}

/// Pure multi-layer selection state supporting plain click, ⌘-click toggle,
/// ⇧-click contiguous range (pivoting around the preserved anchor), and ⇧⌘-click union.
public struct LayerSelection: Equatable, Sendable {
    public var ids: Set<UUID>
    public var primaryID: UUID?
    public var anchorID: UUID?

    public init(ids: Set<UUID> = [], primaryID: UUID? = nil, anchorID: UUID? = nil) {
        self.ids = ids
        self.primaryID = primaryID
        self.anchorID = anchorID
    }

    public var isEmpty: Bool { ids.isEmpty }
    public var count: Int { ids.count }
    public var isMultiple: Bool { ids.count > 1 }
    public var singleID: UUID? { ids.count == 1 ? (primaryID ?? ids.first) : nil }

    public func contains(_ id: UUID) -> Bool {
        ids.contains(id)
    }

    public func orderedIDs(in orderedIDs: [UUID]) -> [UUID] {
        orderedIDs.filter { ids.contains($0) }
    }

    public mutating func selectOnly(_ id: UUID?) {
        if let id {
            ids = [id]
            primaryID = id
            anchorID = id
        } else {
            ids = []
            primaryID = nil
            anchorID = nil
        }
    }

    public mutating func selectAll(_ orderedIDs: [UUID]) {
        guard !orderedIDs.isEmpty else {
            selectOnly(nil)
            return
        }
        ids = Set(orderedIDs)
        if let currentPrimary = primaryID, ids.contains(currentPrimary) {
            // Keep current primary.
        } else {
            primaryID = orderedIDs.first
        }
        if let currentAnchor = anchorID, ids.contains(currentAnchor) {
            // Keep current anchor.
        } else {
            anchorID = primaryID
        }
    }

    public mutating func set(_ newIDs: Set<UUID>, orderedIDs: [UUID]) {
        let validSet = Set(orderedIDs)
        ids = newIDs.intersection(validSet)
        guard !ids.isEmpty else {
            primaryID = nil
            anchorID = nil
            return
        }
        let ordered = orderedIDs.filter { ids.contains($0) }
        if let currentPrimary = primaryID, ids.contains(currentPrimary) {
            // Keep current primary.
        } else {
            primaryID = ordered.first
        }
        if let currentAnchor = anchorID, ids.contains(currentAnchor) {
            // Keep current anchor.
        } else {
            anchorID = primaryID
        }
    }

    public mutating func click(_ clickedID: UUID, orderedIDs: [UUID], modifiers: SelectionModifiers) {
        if modifiers.contains(.shift) {
            let anchor = anchorID ?? primaryID
            if let anchor,
               let anchorIndex = orderedIDs.firstIndex(of: anchor),
               let clickedIndex = orderedIDs.firstIndex(of: clickedID) {
                let low = min(anchorIndex, clickedIndex)
                let high = max(anchorIndex, clickedIndex)
                let rangeIDs = Set(orderedIDs[low...high])
                if modifiers.contains(.command) {
                    ids.formUnion(rangeIDs)
                } else {
                    ids = rangeIDs
                }
                primaryID = clickedID
                anchorID = anchor
            } else {
                selectOnly(clickedID)
            }
            return
        }

        if modifiers.contains(.command) {
            if ids.contains(clickedID) {
                ids.remove(clickedID)
                let remaining = orderedIDs.filter { ids.contains($0) }
                if primaryID == clickedID || (primaryID.map { !ids.contains($0) } ?? true) {
                    primaryID = remaining.first
                }
                if anchorID == clickedID || (anchorID.map { !ids.contains($0) } ?? true) {
                    anchorID = primaryID
                }
            } else {
                ids.insert(clickedID)
                primaryID = clickedID
                anchorID = clickedID
            }
            return
        }

        selectOnly(clickedID)
    }

    public mutating func reconcile(validOrderedIDs: [UUID], fallbackToLast: Bool) {
        let validSet = Set(validOrderedIDs)
        ids.formIntersection(validSet)
        if ids.isEmpty {
            if fallbackToLast {
                selectOnly(validOrderedIDs.last)
            } else {
                selectOnly(nil)
            }
            return
        }
        if primaryID == nil || !ids.contains(primaryID!) {
            primaryID = validOrderedIDs.last { ids.contains($0) }
        }
        if anchorID == nil || !ids.contains(anchorID!) {
            anchorID = primaryID
        }
    }
}

// MARK: - Multi-Layer Z-Order & Sidebar Drag Helpers

/// Returns true if moving `ids` by `delta` steps in back-to-front `layers` order would change the array.
public func canMoveLayers(_ ids: Set<UUID>, in layers: [DiscLayer], by delta: Int) -> Bool {
    guard !ids.isEmpty, delta != 0, layers.count >= 2 else { return false }
    if delta > 0 {
        for i in 0..<(layers.count - 1) {
            if ids.contains(layers[i].id) && !ids.contains(layers[i + 1].id) {
                return true
            }
        }
        return false
    } else {
        for i in 1..<layers.count {
            if ids.contains(layers[i].id) && !ids.contains(layers[i - 1].id) {
                return true
            }
        }
        return false
    }
}

/// Moves every layer in `ids` by `delta` steps in back-to-front `layers` order while preserving
/// relative z-order across contiguous and disjoint selections.
@discardableResult
public func moveLayers(_ ids: Set<UUID>, in layers: inout [DiscLayer], by delta: Int) -> Bool {
    guard !ids.isEmpty, delta != 0, layers.count >= 2 else { return false }
    var moved = false
    if delta > 0 {
        for _ in 0..<delta {
            var stepMoved = false
            for i in stride(from: layers.count - 2, through: 0, by: -1) {
                if ids.contains(layers[i].id) && !ids.contains(layers[i + 1].id) {
                    layers.swapAt(i, i + 1)
                    stepMoved = true
                }
            }
            if stepMoved {
                moved = true
            } else {
                break
            }
        }
    } else {
        for _ in 0..<(-delta) {
            var stepMoved = false
            for i in 1..<layers.count {
                if ids.contains(layers[i].id) && !ids.contains(layers[i - 1].id) {
                    layers.swapAt(i, i - 1)
                    stepMoved = true
                }
            }
            if stepMoved {
                moved = true
            } else {
                break
            }
        }
    }
    return moved
}

/// Expands sidebar drag offsets to include every selected row whenever a selected row is dragged
/// as part of a multi-layer selection.
public func expandedDisplayMoveOffsets(
    _ offsets: IndexSet,
    selectedIDs: Set<UUID>,
    displayLayers: [DiscLayer]
) -> IndexSet {
    guard selectedIDs.count > 1 else { return offsets }
    let draggingSelected = offsets.contains { index in
        displayLayers.indices.contains(index) && selectedIDs.contains(displayLayers[index].id)
    }
    guard draggingSelected else { return offsets }
    return IndexSet(displayLayers.indices.filter { selectedIDs.contains(displayLayers[$0].id) })
}
