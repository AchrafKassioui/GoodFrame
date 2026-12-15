/**
 
 # Video and Crop Overlay
 
 Written by GPT 6.1 Sol, GPT 6 Astra, and Opus 5.5.
 
 Achraf Kassioui
 Created 20 Oct 2026
 Updated 15 Dec 2026
 
 */
@preconcurrency import AVFoundation
import AppKit
import SwiftUI

/// Display the video with the crop rectangle and its controls.
final class VideoCanvasView: NSView {
    
    let videoLayer = AVPlayerLayer()
    /// Above the still frame, shown while playing
    let reelLayer = AVPlayerLayer()
    private let mediaLayer = CALayer()
    private let imageLayer = CALayer()
    var image: CGImage? {
        didSet {
            guard image !== oldValue else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            imageLayer.contents = image
            imageLayer.isHidden = image == nil
            videoLayer.isHidden = image != nil
            CATransaction.commit()
        }
    }
    let overlay = CropOverlayView()
    private let videoSurface = NSView()
    /// The export background, only where the crop extends past the media.
    private let fillLayer = CAShapeLayer()
    var exportFill: NSColor? {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fillLayer.fillColor = exportFill?.cgColor
            CATransaction.commit()
        }
    }
    private let cropMask = CALayer()
    private let retainedMask = CALayer()
    private var displayedPreview = false
    var previewOnly = false
    var onFit: (() -> Void)?
    override var isFlipped: Bool { true }
    
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(fillLayer)
        videoSurface.wantsLayer = true
        videoLayer.videoGravity = .resize
        reelLayer.videoGravity = .resize
        reelLayer.opacity = 0
        videoSurface.layer?.addSublayer(mediaLayer)
        mediaLayer.addSublayer(videoLayer)
        mediaLayer.addSublayer(reelLayer)
        mediaLayer.addSublayer(imageLayer)
        imageLayer.contentsGravity = .resize
        imageLayer.magnificationFilter = .nearest
        imageLayer.isHidden = true
        cropMask.backgroundColor = NSColor.white.cgColor
        cropMask.masksToBounds = true
        retainedMask.backgroundColor = NSColor.white.cgColor
        cropMask.addSublayer(retainedMask)
        mediaLayer.mask = cropMask
        addSubview(videoSurface)
        addSubview(overlay)
    }
    
    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }
    
    func positionVideo(in imageFrame: CGRect, retained: CGRect, scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        /// Background strips on padded sides, reaching under the media
        let cropFrame = CGRect(x: imageFrame.minX + retained.minX * scale, y: imageFrame.minY + retained.minY * scale, width: retained.width * scale, height: retained.height * scale)
        fillLayer.frame = cropFrame
        let fillBounds = CGRect(origin: .zero, size: cropFrame.size)
        let media = imageFrame.offsetBy(dx: -cropFrame.minX, dy: -cropFrame.minY)
        let fillPath = CGMutablePath()
        if media.minX > 0 { fillPath.addRect(CGRect(x: 0, y: 0, width: media.minX + 1, height: fillBounds.height)) }
        if media.minY > 0 { fillPath.addRect(CGRect(x: 0, y: 0, width: fillBounds.width, height: media.minY + 1)) }
        if media.maxX < fillBounds.maxX { fillPath.addRect(CGRect(x: media.maxX - 1, y: 0, width: fillBounds.maxX - media.maxX + 1, height: fillBounds.height)) }
        if media.maxY < fillBounds.maxY { fillPath.addRect(CGRect(x: 0, y: media.maxY - 1, width: fillBounds.width, height: fillBounds.maxY - media.maxY + 1)) }
        fillLayer.path = fillPath
        videoSurface.frame = imageFrame
        mediaLayer.frame = videoSurface.bounds
        videoLayer.frame = mediaLayer.bounds
        reelLayer.frame = mediaLayer.bounds
        imageLayer.frame = mediaLayer.bounds
        /// The media layers measure from the bottom. Crop fields measure from the top.
        let retainedFrame = CGRect(
            x: retained.minX * scale, y: imageFrame.height - retained.maxY * scale,
            width: retained.width * scale, height: retained.height * scale)
        cropMask.frame = mediaLayer.bounds
        retainedMask.frame = retainedFrame
        CATransaction.commit()
        if displayedPreview != previewOnly {
            /// Fade the crop controls and outside video together. Allow reversing the fade mid-animation.
            let startTime = CACurrentMediaTime()
            let targetOpacity: Float = previewOnly ? 0 : 1
            let currentOpacity = overlay.layer?.presentation()?.opacity ?? overlay.layer?.opacity ?? 1
            let currentColor = cropMask.presentation()?.backgroundColor ?? cropMask.backgroundColor
            let targetColor = NSColor.white.withAlphaComponent(CGFloat(targetOpacity)).cgColor
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            overlay.layer?.opacity = targetOpacity
            cropMask.backgroundColor = targetColor
            CATransaction.commit()
            let controlsFade = CABasicAnimation(keyPath: "opacity")
            controlsFade.fromValue = currentOpacity
            controlsFade.toValue = targetOpacity
            let maskFade = CABasicAnimation(keyPath: "backgroundColor")
            maskFade.fromValue = currentColor
            maskFade.toValue = targetColor
            for (targetLayer, fade) in [(overlay.layer, controlsFade), (Optional(cropMask), maskFade)] {
                guard let targetLayer else { continue }
                fade.beginTime = targetLayer.convertTime(startTime, from: nil)
                fade.duration = 0.22
                fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                targetLayer.add(fade, forKey: "previewFade")
            }
            displayedPreview = previewOnly
        }
        overlay.frame = bounds
        overlay.imageFrame = imageFrame
        overlay.updateFields()
        overlay.needsDisplay = true
        window?.invalidateCursorRects(for: overlay)
    }
    
    override func mouseDown(with event: NSEvent) {
        if let scroll = enclosingScrollView as? CanvasScrollView, scroll.handToolHeld {
            scroll.beginPan(with: event)
            return
        }
        if event.clickCount == 2 {
            onFit?()
            return
        }
        if previewOnly { window?.makeFirstResponder(enclosingScrollView) } else { super.mouseDown(with: event) }
    }
    
    override func mouseDragged(with event: NSEvent) { (enclosingScrollView as? CanvasScrollView)?.dragPan(with: event) }
    
    override func mouseUp(with event: NSEvent) { (enclosingScrollView as? CanvasScrollView)?.endPan() }
    
}

/// A floating crop margin field beside the crop rectangle.
struct CropCanvasField: View {
    let title: String
    @Binding var value: Int
    let history: EditHistory
    
    init(title: String, value: Binding<Int>, history: EditHistory) {
        self.title = title
        _value = value
        self.history = history
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(LocalizedStringKey(title))
                .font(.caption)
                .foregroundStyle(.secondary)
            CropNumberField(value: $value, label: title, history: history)
                .frame(width: 62, height: 22)
        }
        .cropPanel()
    }
}

/// Remember the crop field positions so they only update when needed.
private struct CropFieldState: Equatable {
    let crop: CropMargins
    let size: CGSize
    let imageFrame: CGRect
}

/// Draw the crop rectangle, resize handles, and darkened area outside the crop.
final class CropOverlayView: NSView {
    
    enum Handle: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
        
        var cursor: NSCursor {
            let position: NSCursor.FrameResizePosition =
            switch self {
            case .topLeft: .topLeft
            case .top: .top
            case .topRight: .topRight
            case .right: .right
            case .bottomRight: .bottomRight
            case .bottom: .bottom
            case .bottomLeft: .bottomLeft
            case .left: .left
            }
            return .frameResize(position: position, directions: .all)
        }
        
        var edges: [CropMargins.Edge] {
            switch self {
            case .topLeft: [.top, .left]
            case .top: [.top]
            case .topRight: [.top, .right]
            case .right: [.right]
            case .bottomRight: [.bottom, .right]
            case .bottom: [.bottom]
            case .bottomLeft: [.bottom, .left]
            case .left: [.left]
            }
        }
    }
    var sourceSize = CGSize.zero
    var imageFrame = CGRect.zero
    var crop = CropMargins()
    var onChange: ((CropMargins) -> Void)?
    var onEditBegan: (() -> Void)?
    var onEditEnded: (() -> Void)?
    var onFit: (() -> Void)?
    private var dragOrigin = CGPoint.zero
    private var dragCrop = CropMargins()
    private var activeHandle: Handle?
    private var moving = false
    /// Kept until release
    private var dragCursor: NSCursor?
    var editingEnabled = true
    var history: EditHistory?
    private var fields: [CropMargins.Edge: NSHostingView<CropCanvasField>] = [:]
    private var displayedFieldState: CropFieldState?
    
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    private var scale: CGFloat { imageFrame.width / max(1, sourceSize.width) }
    private var selection: CGRect {
        let rectangle = crop.rectangle(in: sourceSize)
        return CGRect(
            x: imageFrame.minX + rectangle.minX * scale, y: imageFrame.minY + rectangle.minY * scale,
            width: rectangle.width * scale, height: rectangle.height * scale)
    }
    
    override func hitTest(_ point: NSPoint) -> NSView? { editingEnabled ? super.hitTest(point) : nil }
    
    /// Position the four margin fields around the crop rectangle.
    func updateFields() {
        guard let history else { return }
        let state = CropFieldState(crop: crop, size: sourceSize, imageFrame: imageFrame)
        guard displayedFieldState != state else { return }
        displayedFieldState = state
        for edge in CropMargins.Edge.allCases {
            let title = String(describing: edge).capitalized
            let value = Binding<Int>(
                get: { [weak self] in -(self?.crop[edge] ?? 0) },
                set: { [weak self] value in
                    guard let self else { return }
                    var updated = self.crop
                    updated.set(edge, to: CropMargins.inset(for: value), in: self.sourceSize, multiple: history.pixelStep)
                    self.crop = updated
                    self.onChange?(updated)
                    self.updateFields()
                    self.needsDisplay = true
                })
            let content = CropCanvasField(title: title, value: value, history: history)
            let field: NSHostingView<CropCanvasField>
            if let existing = fields[edge] {
                field = existing
                field.rootView = content
            } else {
                field = NSHostingView(rootView: content)
                fields[edge] = field
                addSubview(field)
            }
            let rectangle = selection
            let origin: CGPoint =
            switch edge {
            case .left: CGPoint(x: rectangle.minX - 108, y: rectangle.midY - 31)
            case .right: CGPoint(x: rectangle.maxX + 22, y: rectangle.midY - 31)
            case .top: CGPoint(x: rectangle.midX - 43, y: rectangle.minY - 80)
            case .bottom: CGPoint(x: rectangle.midX - 43, y: rectangle.maxY + 18)
            }
            field.frame = CGRect(origin: origin, size: CGSize(width: 86, height: 62))
            field.isHidden = sourceSize.width == 0
        }
    }
    
    /// Place resize handles outside the crop rectangle.
    private func handleRect(_ handle: Handle) -> CGRect {
        let rectangle = selection
        switch handle {
        case .topLeft: return CGRect(x: rectangle.minX - 12, y: rectangle.minY - 12, width: 12, height: 12)
        case .top: return CGRect(x: rectangle.midX - 12, y: rectangle.minY - 8, width: 24, height: 8)
        case .topRight: return CGRect(x: rectangle.maxX, y: rectangle.minY - 12, width: 12, height: 12)
        case .right: return CGRect(x: rectangle.maxX, y: rectangle.midY - 12, width: 8, height: 24)
        case .bottomRight: return CGRect(x: rectangle.maxX, y: rectangle.maxY, width: 12, height: 12)
        case .bottom: return CGRect(x: rectangle.midX - 12, y: rectangle.maxY, width: 24, height: 8)
        case .bottomLeft: return CGRect(x: rectangle.minX - 12, y: rectangle.maxY, width: 12, height: 12)
        case .left: return CGRect(x: rectangle.minX - 8, y: rectangle.midY - 12, width: 8, height: 24)
        }
    }
    
    override func draw(_ dirtyRect: NSRect) {
        /// Clear the previous drawing so old crop outlines do not remain on screen.
        NSGraphicsContext.current?.cgContext.clear(dirtyRect)
        guard sourceSize.width > 0, sourceSize.height > 0 else { return }
        let rectangle = selection
        /// Protect the inside of the crop from the border, handles, and dark overlay.
        NSGraphicsContext.saveGraphicsState()
        let outside = NSBezierPath(rect: bounds)
        outside.appendRect(rectangle)
        outside.windingRule = .evenOdd
        outside.addClip()
        CropAppearance.excludedArea.setFill()
        imageFrame.fill()
        CropAppearance.cropBorder.setFill()
        rectangle.insetBy(dx: -2, dy: -2).fill()
        CropAppearance.cropHandles.setFill()
        for handle in Handle.allCases { handleRect(handle).fill() }
        NSGraphicsContext.restoreGraphicsState()
    }
    
    override func resetCursorRects() {
        guard editingEnabled, sourceSize.width > 0 else { return }
        if let dragCursor {
            addCursorRect(bounds, cursor: dragCursor)
            return
        }
        if let scroll = enclosingScrollView as? CanvasScrollView, scroll.handToolHeld || scroll.showingPanCursor {
            addCursorRect(bounds, cursor: scroll.showingPanCursor ? .closedHand : .openHand)
            return
        }
        addCursorRect(selection, cursor: CropCursors.moveCrop)
        let rectangle = selection
        addCursorRect(CGRect(x: rectangle.minX, y: rectangle.minY - 6, width: rectangle.width, height: 9), cursor: .resizeUpDown)
        addCursorRect(CGRect(x: rectangle.minX, y: rectangle.maxY - 3, width: rectangle.width, height: 9), cursor: .resizeUpDown)
        addCursorRect(CGRect(x: rectangle.minX - 6, y: rectangle.minY, width: 9, height: rectangle.height), cursor: .resizeLeftRight)
        addCursorRect(CGRect(x: rectangle.maxX - 3, y: rectangle.minY, width: 9, height: rectangle.height), cursor: .resizeLeftRight)
        for handle in Handle.allCases {
            addCursorRect(handleRect(handle).insetBy(dx: -3, dy: -3), cursor: handle.cursor)
        }
    }
    
    override func mouseDown(with event: NSEvent) {
        guard sourceSize.width > 0 else { return }
        if let scroll = enclosingScrollView as? CanvasScrollView, scroll.handToolHeld {
            scroll.beginPan(with: event)
            return
        }
        if event.clickCount == 2 {
            onFit?()
            return
        }
        window?.makeFirstResponder(self)
        dragOrigin = convert(event.locationInWindow, from: nil)
        dragCrop = crop
        activeHandle = Handle.allCases.first { handleRect($0).insetBy(dx: -4, dy: -4).contains(dragOrigin) }
        dragCursor = activeHandle?.cursor
        if activeHandle == nil {
            let rectangle = selection
            if CGRect(x: rectangle.minX, y: rectangle.minY - 6, width: rectangle.width, height: 9).contains(dragOrigin) {
                activeHandle = .top
                dragCursor = .resizeUpDown
            } else if CGRect(x: rectangle.minX, y: rectangle.maxY - 3, width: rectangle.width, height: 9).contains(dragOrigin) {
                activeHandle = .bottom
                dragCursor = .resizeUpDown
            } else if CGRect(x: rectangle.minX - 6, y: rectangle.minY, width: 9, height: rectangle.height).contains(dragOrigin) {
                activeHandle = .left
                dragCursor = .resizeLeftRight
            } else if CGRect(x: rectangle.maxX - 3, y: rectangle.minY, width: 9, height: rectangle.height).contains(dragOrigin) {
                activeHandle = .right
                dragCursor = .resizeLeftRight
            }
        }
        moving = activeHandle == nil && selection.contains(dragOrigin)
        if moving { dragCursor = CropCursors.moveCrop }
        if activeHandle != nil || moving { onEditBegan?() }
        dragCursor?.set()
        window?.invalidateCursorRects(for: self)
    }
    
    /// Convert a drag distance into video pixels to move or resize the crop.
    override func mouseDragged(with event: NSEvent) {
        if let scroll = enclosingScrollView as? CanvasScrollView, scroll.isPanning {
            scroll.dragPan(with: event)
            return
        }
        guard scale > 0, activeHandle != nil || moving else { return }
        let point = convert(event.locationInWindow, from: nil)
        let horizontal = Int(((point.x - dragOrigin.x) / scale).rounded())
        let vertical = Int(((point.y - dragOrigin.y) / scale).rounded())
        var updated = dragCrop
        if let activeHandle, activeHandle.edges.count == 2, event.modifierFlags.contains(.shift) {
            updated = dragCrop.resizedKeepingRatio(
                horizontal: (point.x - dragOrigin.x) / scale, vertical: (point.y - dragOrigin.y) / scale,
                edges: activeHandle.edges, in: sourceSize, multiple: history?.pixelStep ?? 2)
        } else if let activeHandle {
            for edge in activeHandle.edges {
                let delta =
                switch edge {
                case .left: horizontal
                case .right: -horizontal
                case .top: vertical
                case .bottom: -vertical
                }
                updated.set(edge, to: dragCrop[edge] + delta, in: sourceSize, multiple: history?.pixelStep ?? 2)
            }
        } else {
            updated = dragCrop.translated(horizontal: horizontal, vertical: vertical)
        }
        crop = updated
        updateFields()
        needsDisplay = true
        onChange?(updated)
    }
    
    override func mouseUp(with event: NSEvent) {
        if let scroll = enclosingScrollView as? CanvasScrollView, scroll.isPanning {
            scroll.endPan()
            return
        }
        onEditEnded?()
        activeHandle = nil
        moving = false
        dragCursor = nil
        window?.invalidateCursorRects(for: self)
    }
    
    /// Move the crop with arrow keys. Hold Shift to move ten pixels at a time.
    override func keyDown(with event: NSEvent) {
        let step = event.modifierFlags.contains(.shift) ? 10 : 1
        let updated: CropMargins
        switch event.keyCode {
        case 123: updated = crop.translated(horizontal: -step, vertical: 0)
        case 124: updated = crop.translated(horizontal: step, vertical: 0)
        case 125: updated = crop.translated(horizontal: 0, vertical: step)
        case 126: updated = crop.translated(horizontal: 0, vertical: -step)
        default:
            super.keyDown(with: event)
            return
        }
        crop = updated
        updateFields()
        needsDisplay = true
        onChange?(updated)
    }
    
}
