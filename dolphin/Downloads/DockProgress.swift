import Foundation
#if os(macOS)
import AppKit
#endif

/// Shows the overall progress of the running downloads on the app's icon in the Dock, as a bar
/// under the count badge (`DownloadManager.updateDockBadge()`), and goes back to the plain icon
/// when nothing is running. Nothing on iOS.
///
/// Progress events come many times a second, and the Dock redraws the whole tile each time, so
/// it redraws at most a few times a second.
final class DockProgress {
    static let shared = DockProgress()

    #if os(macOS)
    private static let interval = Duration.milliseconds(250)

    private weak var manager: DownloadManager?
    private var scheduled: Task<Void, Never>?
    private var lastDrawn = ContinuousClock.now - .seconds(1)
    private var view: DockProgressView?
    #endif

    /// Redraws the tile soon, from the downloads of `manager`.
    func setNeedsUpdate(from manager: DownloadManager) {
        #if os(macOS)
        self.manager = manager
        guard scheduled == nil else { return }
        let wait = max(.zero, Self.interval - (ContinuousClock.now - lastDrawn))
        scheduled = Task { [weak self] in
            if wait > .zero {
                try? await Task.sleep(for: wait)
            }
            self?.draw()
        }
        #endif
    }

    #if os(macOS)
    private func draw() {
        scheduled = nil
        lastDrawn = .now
        let dockTile = NSApplication.shared.dockTile
        let active = manager?.downloads.filter { $0.state.isActive } ?? []
        guard !active.isEmpty else {
            if dockTile.contentView != nil {
                dockTile.contentView = nil
                view = nil
                dockTile.display()
            }
            return
        }
        // Every download counts the same, queued ones at zero: three downloads, the first at
        // half, are a sixth done. One whose streams are being combined is as good as done.
        let fractions = active.map { download -> Double in
            if download.state == .merging { return 1 }
            return min(max(download.progress ?? 0, 0), 1)
        }
        let fraction = fractions.reduce(0, +) / Double(fractions.count)

        let view = self.view ?? DockProgressView(frame: NSRect(origin: .zero, size: dockTile.size))
        guard self.view == nil || abs(view.fraction - fraction) >= 0.002 else { return }
        view.fraction = fraction
        if self.view == nil {
            self.view = view
            dockTile.contentView = view
        }
        dockTile.display()
    }
    #endif
}

#if os(macOS)
/// The app's icon with a progress bar along its bottom, inside the icon's shape.
private final class DockProgressView: NSView {
    var fraction = 0.0

    override func draw(_ dirtyRect: NSRect) {
        NSApplication.shared.applicationIconImage?.draw(in: bounds)

        // macOS icons leave a margin around their shape (100 of 1024 points on each side).
        let width = bounds.width * 0.62
        let height = max(bounds.height * 0.085, 6)
        let track = NSRect(x: bounds.midX - width / 2, y: bounds.height * 0.17, width: width, height: height)
        let radius = height / 2

        NSColor.black.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius).fill()

        let inset = max(height * 0.15, 1)
        let inner = track.insetBy(dx: inset, dy: inset)
        guard fraction > 0 else { return }
        // At least a circle, so that a sliver of progress still shows as a rounded bar.
        let filled = NSRect(x: inner.minX, y: inner.minY,
                            width: max(inner.width * fraction, inner.height), height: inner.height)
        NSColor.white.setFill()
        NSBezierPath(roundedRect: filled, xRadius: inner.height / 2, yRadius: inner.height / 2).fill()
    }
}
#endif
