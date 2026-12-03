import AppKit
import CoreGraphics
import Foundation
import MyDisplayCore

@MainActor
final class BrightnessHUD {
    private let hudSize = NSSize(width: 200, height: 200)
    private let bottomOffset: CGFloat = 140
    private let visibleDuration: TimeInterval = 1.2
    private let fadeOutDuration: TimeInterval = 0.28

    private let panel: NSPanel
    private let iconView: NSImageView
    private let segmentsView: BrightnessSegmentsView
    private let captionLabel: NSTextField

    private var hideTimer: Timer?
    private var animationGeneration: UInt64 = 0

    init() {
        let frame = NSRect(origin: .zero, size: hudSize)
        panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false

        let effectView = NSVisualEffectView(frame: frame)
        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 18
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 0.5
        effectView.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor

        iconView = NSImageView(frame: NSRect(x: 56, y: 74, width: 88, height: 88))
        iconView.imageAlignment = .alignCenter
        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = NSColor.labelColor.withAlphaComponent(0.92)
        effectView.addSubview(iconView)

        segmentsView = BrightnessSegmentsView(frame: NSRect(x: 22, y: 24, width: 156, height: 8))
        effectView.addSubview(segmentsView)

        captionLabel = NSTextField(labelWithString: "")
        captionLabel.frame = NSRect(x: 16, y: 42, width: 168, height: 18)
        captionLabel.alignment = .center
        captionLabel.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        captionLabel.textColor = NSColor.labelColor.withAlphaComponent(0.65)
        captionLabel.lineBreakMode = .byTruncatingTail
        effectView.addSubview(captionLabel)

        panel.contentView = effectView
    }

    func show(update: BrightnessUpdate) {
        animationGeneration &+= 1
        hideTimer?.invalidate()

        updateIcon(normalized: update.normalizedBrightness)
        segmentsView.progress = update.normalizedBrightness

        if NSScreen.screens.count > 1 {
            captionLabel.stringValue = update.displayName
            captionLabel.isHidden = false
        } else {
            captionLabel.stringValue = ""
            captionLabel.isHidden = true
        }

        positionPanel(on: update.displayID)

        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0.0
        panel.animator().alphaValue = 1.0
        NSAnimationContext.endGrouping()
        panel.alphaValue = 1.0
        panel.orderFrontRegardless()

        let currentGeneration = animationGeneration
        hideTimer = Timer.scheduledTimer(withTimeInterval: visibleDuration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.fadeOut(expectedGeneration: currentGeneration)
            }
        }
    }

    private func updateIcon(normalized: Double) {
        let symbolName = normalized <= 0.001 ? "sun.min" : "sun.max.fill"
        let config = NSImage.SymbolConfiguration(pointSize: 64, weight: .regular)
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Brightness")?
            .withSymbolConfiguration(config)
        iconView.image = image
    }

    private func positionPanel(on displayID: CGDirectDisplayID) {
        let targetScreen = NSScreen.screens.first(where: { screen in
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return false
            }
            return CGDirectDisplayID(num.uint32Value) == displayID
        }) ?? NSScreen.main ?? NSScreen.screens.first

        guard let screen = targetScreen else { return }
        let x = screen.frame.midX - (hudSize.width / 2.0)
        let y = screen.frame.minY + bottomOffset
        panel.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
    }

    private func fadeOut(expectedGeneration: UInt64) {
        guard expectedGeneration == animationGeneration else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = fadeOutDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 0.0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.animationGeneration == expectedGeneration else { return }
                self.panel.orderOut(nil)
            }
        })
    }
}

private final class BrightnessSegmentsView: NSView {
    private let segmentCount = 16
    private let segmentGap: CGFloat = 2.0

    var progress: Double = 0.5 {
        didSet {
            needsDisplay = true
        }
    }

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        // Subtle dark backing bar matching native macOS HUD
        let bgPath = NSBezierPath(roundedRect: bounds, xRadius: 2.0, yRadius: 2.0)
        NSColor.black.withAlphaComponent(0.28).setFill()
        bgPath.fill()

        let insetBounds = bounds.insetBy(dx: 1.5, dy: 1.5)
        let totalGap = segmentGap * CGFloat(segmentCount - 1)
        let segmentWidth = (insetBounds.width - totalGap) / CGFloat(segmentCount)
        let filledSegments = BrightnessMath.clamp(progress) * Double(segmentCount)

        let fillColor = NSColor.labelColor.withAlphaComponent(0.92)
        fillColor.setFill()

        for index in 0..<segmentCount {
            let segmentFill = min(max(filledSegments - Double(index), 0.0), 1.0)
            guard segmentFill > 0.001 else { continue }

            let x = insetBounds.minX + CGFloat(index) * (segmentWidth + segmentGap)
            let width = segmentWidth * CGFloat(segmentFill)
            let rect = NSRect(x: x, y: insetBounds.minY, width: width, height: insetBounds.height)
            NSBezierPath(rect: rect).fill()
        }
    }
}
