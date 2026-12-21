import AppKit
import QuartzCore

/// A click-through black layer covering one display. The layer's opacity is the dim level.
///
/// An overlay works on every kind of display (built-in, HDMI, DisplayPort, AirPlay, Sidecar,
/// DisplayLink), dims HDR content as well as SDR, and needs no permissions. Because it is just
/// a window, the system removes it the moment Brightside quits or crashes, so a display can
/// never be left stuck dark.
///
/// The fade runs as an explicit Core Animation on a layer this window owns. Animating the
/// window's own `alphaValue` through `animator()` silently does nothing on current macOS.
final class OverlayWindow: NSWindow {
    private let dimLayer = CALayer()

    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        // Above the menu bar, Dock and other apps' floating panels, below the lock screen.
        level = .screenSaver
        // On every Space, including full screen apps, and left alone by Mission Control.
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        // Keep the overlay out of screenshots and screen sharing where the system honors it.
        sharingType = .none

        dimLayer.backgroundColor = NSColor.black.cgColor
        dimLayer.opacity = 0
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        // Layer-hosting (layer set before wantsLayer) so AppKit never rewrites our opacity.
        view.layer = dimLayer
        view.wantsLayer = true
        view.autoresizingMask = [.width, .height]
        contentView = view
        setFrame(frame, display: false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Borderless windows are normally pushed below the menu bar. The overlay must cover it.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    /// The level currently on screen, including partway through a fade.
    var presentedLevel: Double {
        Double(dimLayer.presentation()?.opacity ?? dimLayer.opacity)
    }

    /// Fades from whatever is on screen now to `level`. `completion` runs when this fade ends,
    /// including when a newer fade interrupts it.
    func fade(to level: Double, duration: TimeInterval, completion: @escaping @MainActor () -> Void) {
        let from = Float(presentedLevel)
        let to = Float(level)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { MainActor.assumeIsolated(completion) }
        dimLayer.removeAnimation(forKey: "fade")
        dimLayer.opacity = to
        if duration > 0, from != to {
            let animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = from
            animation.toValue = to
            animation.duration = duration
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            dimLayer.add(animation, forKey: "fade")
        }
        CATransaction.commit()
    }
}
