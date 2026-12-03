import Foundation
import SwitcherCore

struct RecentWindows {
    private struct Promotion {
        let id: UUID
        let target: WindowID
        var priorOrder: RecentList
    }

    private var list = RecentList()
    private var observedFocus: WindowID?
    private var promotion: Promotion?
    private var awaitingSnapshot = true
    private(set) var space = UUID()

    var orderedWindows: [WindowInfo] { list.orderedWindows }
    var canOpen: Bool { !awaitingSnapshot && !orderedWindows.isEmpty }

    mutating func changeSpace() {
        space = UUID()
        awaitingSnapshot = true
        promotion = nil
    }

    mutating func applySnapshot(_ windows: [WindowInfo], for space: UUID) -> Bool {
        guard space == self.space else { return false }
        awaitingSnapshot = false
        list.reconcile(with: windows)
        promotion?.priorOrder.reconcile(with: windows)
        if let observedFocus, windows.contains(where: { $0.id == observedFocus }) {
            if promotion == nil {
                list.recordFocus(of: observedFocus)
            }
            promotion?.priorOrder.recordFocus(of: observedFocus)
        }
        return true
    }

    mutating func recordFocus(_ id: WindowID) {
        observedFocus = id
        list.recordFocus(of: id)
        promotion = nil
    }

    mutating func beginActivation(of id: WindowID) -> UUID {
        let activationID = UUID()
        promotion = Promotion(id: activationID, target: id, priorOrder: list)
        list.recordFocus(of: id)
        return activationID
    }

    mutating func finishActivation(_ id: UUID, error: (any Error)? = nil) {
        guard let promotion, promotion.id == id else { return }
        if error == nil {
            observedFocus = promotion.target
        } else if let error, !(error is CancellationError) {
            list = promotion.priorOrder
        }
        self.promotion = nil
    }
}
