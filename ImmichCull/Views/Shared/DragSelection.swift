import SwiftUI
import UIKit

/// Photos-app style "paint" selection: press and hold a cell, then slide the
/// finger to extend the selection to everything between that cell and the one
/// under the finger — so dragging onto a second row takes the rest of the first
/// row with it. Dragging back up again releases what it passes.
///
/// Cells publish their frames through a preference; the container hit-tests the
/// drag location against them and works in **index ranges**, not individual
/// cells, so a fast drag can't skip anything it flew over.
enum DragSelection {
    static let coordinateSpace = "dragSelection"
    /// Long enough not to fire while flicking through the grid, short enough
    /// that it doesn't feel like a stall.
    static let pressDuration = 0.3
}

/// Frames of the currently laid-out cells, keyed by selection ID. `LazyVGrid`
/// only builds visible cells, so this holds the on-screen ones.
struct DragSelectionFrameKey: PreferenceKey {
    static var defaultValue: [String: CGRect] { [:] }

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    /// Registers this cell's frame so a drag can find it by location.
    func dragSelectCell(id: String) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: DragSelectionFrameKey.self,
                    value: [id: proxy.frame(in: .named(DragSelection.coordinateSpace))]
                )
            }
        }
        .id(id)
    }

    /// Enables paint selection over the cells inside this scrollable container.
    ///
    /// - Parameters:
    ///   - ids: every cell's ID **in display order** — the order the range is
    ///     filled in. Only the on-screen ones need to be laid out.
    ///   - isEnabled: `false` leaves the container's gestures untouched.
    ///   - isSelected: current state of a cell, used to decide whether the
    ///     gesture selects or deselects.
    ///   - onPaint: called for each cell entering or leaving the dragged range,
    ///     with the state that cell should take.
    ///   - autoScroll: when `true`, holding the finger against the top or bottom
    ///     edge scrolls the container and keeps painting the rows that come into
    ///     view — the Photos behaviour. Off by default so the paged grids, which
    ///     have nothing to scroll, are untouched.
    func dragSelection(
        ids: [String],
        isEnabled: Bool = true,
        autoScroll: Bool = false,
        isSelected: @escaping (String) -> Bool,
        onPaint: @escaping (String, Bool) -> Void
    ) -> some View {
        modifier(DragSelectionModifier(
            ids: ids,
            isEnabled: isEnabled,
            autoScroll: autoScroll,
            isSelected: isSelected,
            onPaint: onPaint
        ))
    }
}

/// Height of the scrollable container, so the modifier knows where its top and
/// bottom edges are for the auto-scroll bands.
private struct DragContainerHeightKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Drives edge auto-scroll off a display link on the main run loop.
@MainActor
final class DragAutoScroller: NSObject {
    weak var scrollView: UIScrollView?
    /// Called after each scroll step so the caller can re-paint at the last
    /// finger location against the rows that just came into view.
    var onScroll: (() -> Void)?

    /// Points per second; positive scrolls down, negative up, zero stops.
    private var velocity: CGFloat = 0
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0

    func setVelocity(_ newValue: CGFloat) {
        velocity = newValue
        if newValue == 0 {
            stop()
        } else if link == nil {
            lastTimestamp = 0
            let link = CADisplayLink(target: self, selector: #selector(step(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    func stop() {
        velocity = 0
        lastTimestamp = 0
        link?.invalidate()
        link = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let scrollView, velocity != 0 else { return }
        let dt: CGFloat
        if lastTimestamp == 0 {
            dt = 1.0 / 60.0
        } else {
            dt = min(CGFloat(link.timestamp - lastTimestamp), 1.0 / 20.0)
        }
        lastTimestamp = link.timestamp

        let minY = -scrollView.adjustedContentInset.top
        let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height
                       + scrollView.adjustedContentInset.bottom)
        let target = min(max(minY, scrollView.contentOffset.y + velocity * dt), maxY)
        guard target != scrollView.contentOffset.y else { return }
        scrollView.contentOffset.y = target
        onScroll?()
    }
}

/// Non-observable reference storage for geometry and drag tracking so scroll
/// preference updates never invalidate SwiftUI view bodies.
@MainActor
private final class DragSelectionStore {
    var frames: [String: CGRect] = [:]
    var containerHeight: CGFloat = 0
    var lastLocation: CGPoint = .zero
    var paintMode: Bool?
    var anchorIndex: Int?
    var paintedRange: ClosedRange<Int>?
    /// Pre-drag selection state of cells touched during this gesture so
    /// shrinking the drag restores their original state rather than inverting.
    var originalSelection: [String: Bool] = [:]
    var idToIndex: [String: Int] = [:]
    var cachedIDs: [String] = []

    func updateIndexMap(for ids: [String]) {
        guard ids != cachedIDs else { return }
        cachedIDs = ids
        idToIndex = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
    }

    func resetDrag() {
        paintMode = nil
        anchorIndex = nil
        paintedRange = nil
        originalSelection.removeAll(keepingCapacity: true)
    }
}

private struct DragSelectionModifier: ViewModifier {
    let ids: [String]
    let isEnabled: Bool
    let autoScroll: Bool
    let isSelected: (String) -> Bool
    let onPaint: (String, Bool) -> Void

    /// Distance from an edge at which auto-scroll kicks in, and the top speed
    /// (points per second) reached at the very edge (840 pt/s = 14 pt/frame @ 60Hz).
    private static let edgeBand: CGFloat = 90
    private static let maxSpeedPerSecond: CGFloat = 840

    @State private var store = DragSelectionStore()
    @State private var scroller = DragAutoScroller()
    @State private var feedback = 0
    /// `@GestureState` guarantees reset to `false` even when iOS cancels the
    /// gesture (incoming call, notification, edge swipe), preventing permanent
    /// scroll lock.
    @GestureState private var isPainting = false

    func body(content: Content) -> some View {
        content
            // No `scrollDisabled` here on purpose: UIKit ignores a scroll
            // view being disabled mid-touch once its pan is already
            // tracking, so the lock never worked. The gesture below keeps
            // the touch away from the scroll view instead.
            .coordinateSpace(.named(DragSelection.coordinateSpace))
            // Pins the grid for the duration of a paint drag. This is what
            // `.scrollDisabled` could not do — see ScrollPanDisabler. When
            // auto-scroll is on, it also hands us the scroll view to drive.
            .background {
                ScrollPanDisabler(isPaused: isPainting) { scrollView in
                    if autoScroll { scroller.scrollView = scrollView }
                }
            }
            // The container's own size, for locating the auto-scroll edge bands.
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(key: DragContainerHeightKey.self, value: proxy.size.height)
                }
            }
            .onPreferenceChange(DragContainerHeightKey.self) { store.containerHeight = $0 }
            .onAppear {
                store.updateIndexMap(for: ids)
                // Re-paint at the held location as new rows scroll under it.
                scroller.onScroll = { extendSelection(to: store.lastLocation) }
            }
            .onChange(of: ids) { _, newIDs in
                store.updateIndexMap(for: newIDs)
            }
            .onChange(of: isPainting) { _, painting in
                if !painting {
                    scroller.stop()
                    store.resetDrag()
                }
            }
            .onDisappear {
                // The display link outlives the view otherwise — `onEnded` isn't
                // guaranteed to fire if the drag is interrupted by dismissal.
                scroller.stop()
                store.resetDrag()
            }
            .onPreferenceChange(DragSelectionFrameKey.self) { store.frames = $0 }
            // Stays `simultaneousGesture` so taps still reach the cells' own
            // buttons; `highPriorityGesture` would pin the grid too, but it
            // swallows every tap. The pan recognizer above does the pinning.
            .simultaneousGesture(paintGesture, including: isEnabled ? .all : .subviews)
            .sensoryFeedback(.selection, trigger: feedback)
    }

    private var paintGesture: some Gesture {
        LongPressGesture(minimumDuration: DragSelection.pressDuration)
            .sequenced(before: DragGesture(
                minimumDistance: 0,
                coordinateSpace: .named(DragSelection.coordinateSpace)
            ))
            .updating($isPainting) { value, state, _ in
                if case .second = value {
                    state = true
                }
            }
            .onChanged { value in
                // `.second` means the press was held long enough. Lock scrolling
                // here, while the finger is still stationary — the drag hasn't
                // reported a location yet (`nil`), so there's nothing to paint.
                guard case .second(_, let drag) = value else { return }
                if let drag {
                    store.lastLocation = drag.location
                    extendSelection(to: drag.location)
                    updateAutoScroll(for: drag.location)
                }
            }
            .onEnded { value in
                // Covers a press-and-lift with no movement at all.
                if case .second(_, let drag?) = value {
                    extendSelection(to: drag.location)
                }
                scroller.stop()
                store.resetDrag()
            }
    }

    // MARK: - Painting

    private func extendSelection(to location: CGPoint) {
        store.updateIndexMap(for: ids)
        guard let index = index(at: location), ids.indices.contains(index) else { return }

        guard let anchorIndex = store.anchorIndex, let paintMode = store.paintMode else {
            // First cell decides the direction: land on an unselected photo and
            // the drag selects, land on a selected one and it clears.
            let initial = isSelected(ids[index])
            let mode = !initial
            store.originalSelection[ids[index]] = initial
            store.anchorIndex = index
            store.paintMode = mode
            apply(mode, to: index...index)
            store.paintedRange = index...index
            feedback += 1
            return
        }

        let clampedAnchor = min(anchorIndex, ids.count - 1)
        let range = min(clampedAnchor, index)...max(clampedAnchor, index)
        guard range != store.paintedRange else { return }

        // Anything the drag no longer covers goes back to how it started.
        if let paintedRange = store.paintedRange {
            for i in paintedRange where !range.contains(i) && ids.indices.contains(i) {
                let id = ids[i]
                let original = store.originalSelection[id] ?? !paintMode
                onPaint(id, original)
            }
        }
        // Snapshot pre-drag state for newly entered cells before painting.
        for i in range where ids.indices.contains(i) {
            let id = ids[i]
            if store.originalSelection[id] == nil {
                store.originalSelection[id] = isSelected(id)
            }
        }
        apply(paintMode, to: range)
        store.paintedRange = range
        feedback += 1
    }

    private func apply(_ mode: Bool, to range: ClosedRange<Int>) {
        for i in range where ids.indices.contains(i) {
            onPaint(ids[i], mode)
        }
    }

    /// Sets the auto-scroll speed from how deep the finger is into the top or
    /// bottom edge band. Zero (and stop) anywhere in the middle.
    private func updateAutoScroll(for location: CGPoint) {
        guard autoScroll, store.containerHeight > 0 else { return }
        let band = Self.edgeBand
        let velocity: CGFloat
        if location.y < band {
            // Deeper past the edge → faster; ramps 0…1 across the band.
            velocity = -Self.maxSpeedPerSecond * min(1, (band - location.y) / band)
        } else if location.y > store.containerHeight - band {
            velocity = Self.maxSpeedPerSecond * min(1, (location.y - (store.containerHeight - band)) / band)
        } else {
            velocity = 0
        }
        scroller.setVelocity(velocity)
    }

    /// Nearest cell centre rather than `contains`. A point in the gap between
    /// cells belongs to no frame at all, and a point on a shared edge belongs to
    /// two — and `Dictionary.first(where:)` would pick between them arbitrarily,
    /// which is how a press on the first cell could anchor on its neighbour.
    private func index(at location: CGPoint) -> Int? {
        var best: (index: Int, distance: CGFloat)?
        for (id, frame) in store.frames {
            guard let index = store.idToIndex[id] else { continue }
            let dx = location.x - frame.midX
            let dy = location.y - frame.midY
            let distance = (dx * dx) + (dy * dy)
            if best == nil || distance < best!.distance {
                best = (index, distance)
            }
        }
        return best?.index
    }

}
