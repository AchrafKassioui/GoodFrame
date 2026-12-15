/**
 
 # Canvas Navigation
 
 Written by GPT 6.1 Sol, GPT 6 Astra, and Opus 5.5.
 
 Achraf Kassioui
 Created 20 Oct 2026
 Updated 15 Dec 2026
 
 */
@preconcurrency import AVFoundation
import AppKit
import SwiftUI

/// Connect the SwiftUI window to the AppKit video canvas.
struct CropCanvas: NSViewRepresentable {
    let player: AVPlayer?
    let image: CGImage?
    let sourceSize: CGSize
    @Binding var crop: CropMargins
    @Binding var zoom: Double
    @Binding var fit: Bool
    let previewOnly: Bool
    let cameraRequest: Int
    let centerCameraOnRequest: Bool
    let framingInsets: NSEdgeInsets
    let history: EditHistory
    let playback: PlaybackState?
    let windowIdentity: UUID
    let canvasColor: NSColor
    let exportFill: NSColor?
    let onFit: () -> Void
    let onExitPreview: () -> Void
    
    func makeNSView(context: Context) -> CanvasScrollView {
        let view = CanvasScrollView()
        view.windowIdentity = windowIdentity
        return view
    }
    
    func updateNSView(_ view: CanvasScrollView, context: Context) {
        view.backgroundColor = canvasColor
        view.exportFill = exportFill
        view.onZoom = { value, fitted in
            zoom = value
            fit = fitted
        }
        view.onFit = onFit
        view.onExitPreview = onExitPreview
        view.history = history
        view.playback = playback
        view.update(
            player: player, image: image, size: sourceSize, crop: crop, zoom: zoom, fit: fit,
            previewOnly: previewOnly, request: cameraRequest, insets: framingInsets, centerCameraOnRequest: centerCameraOnRequest
        ) { crop = $0 }
    }
}

final class CanvasScrollView: NSScrollView {
    
    var windowIdentity: UUID?
    private let canvas = VideoCanvasView()
    var exportFill: NSColor? {
        didSet { canvas.exportFill = exportFill }
    }
    private var sourceSize = CGSize.zero
    private var zoom = 1.0
    private var fit = true
    private var fitBounds = CGRect.zero
    private var previewOnly = false
    private var layingOut = false
    private var eventMonitor: Any?
    private var resignKeyObserver: NSObjectProtocol?
    private var heldFrameKey: UInt16?
    weak var playback: PlaybackState? {
        didSet {
            playback?.attach(still: canvas.videoLayer, reel: canvas.reelLayer)
            if oldValue !== playback {
                oldValue?.endFrameHold()
                heldFrameKey = nil
            }
        }
    }
    private var animationTimer: Timer?
    private var scrollCursorReset: DispatchWorkItem?
    private var trackpadPanning = false
    var showingPanCursor: Bool { isPanning || trackpadPanning }
    private var animatedScale: CGFloat?
    private var request = 0
    private var insets = NSEdgeInsets()
    private var publishedZoom = -1.0
    private var lastViewportSize = CGSize.zero
    private var heldHandKey: UInt16?
    var handToolHeld: Bool { heldHandKey != nil }
    private(set) var isPanning = false
    private var panOrigin = CGPoint.zero
    private var panScrollOrigin = CGPoint.zero
    var history: EditHistory?
    var onZoom: ((Double, Bool) -> Void)?
    var onFit: (() -> Void)?
    var onExitPreview: (() -> Void)?
    override var acceptsFirstResponder: Bool { true }
    
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        hasHorizontalScroller = true
        hasVerticalScroller = true
        autohidesScrollers = true
        backgroundColor = CropAppearance.canvas
        canvas.overlay.wantsLayer = true
        documentView = canvas
    }
    
    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }
    
    func update(
        player: AVPlayer?, image: CGImage?, size: CGSize, crop: CropMargins, zoom: Double, fit: Bool, previewOnly: Bool, request: Int, insets: NSEdgeInsets,
        centerCameraOnRequest: Bool = true, onChange: @escaping (CropMargins) -> Void
    ) {
        let newSource = canvas.videoLayer.player !== player || canvas.image !== image
        let changedPreview = self.previewOnly != previewOnly
        let changedScale = self.zoom != zoom || self.fit != fit || sourceSize != size
        let changedCrop = canvas.overlay.crop != crop
        let animate = self.request != request && !newSource
        self.request = request
        self.insets = insets
        sourceSize = size
        if newSource || animate { fitBounds = CGRect(origin: .zero, size: size).union(crop.rectangle(in: size)) }
        self.zoom = zoom
        self.fit = fit
        if !fit || newSource { publishedZoom = -1 }
        self.previewOnly = previewOnly
        canvas.videoLayer.player = player
        canvas.image = image
        canvas.overlay.history = history
        canvas.overlay.sourceSize = size
        canvas.overlay.crop = crop
        canvas.overlay.onChange = onChange
        canvas.overlay.onEditBegan = { [weak self] in self?.history?.begin() }
        canvas.overlay.onEditEnded = { [weak self] in self?.history?.end() }
        canvas.overlay.onFit = onFit
        canvas.onFit = onFit
        canvas.previewOnly = previewOnly
        canvas.overlay.editingEnabled = !previewOnly
        canvas.overlay.setAccessibilityHidden(previewOnly)
        if newSource || (changedScale && !animate) { stopAnimation() }
        if animate {
            animateCamera(centerSource: centerCameraOnRequest)
        } else if changedScale || newSource || changedPreview || changedCrop {
            layoutCanvas(centerSource: newSource)
        }
        if changedCrop || newSource || changedScale || changedPreview {
            canvas.overlay.updateFields()
            canvas.overlay.needsDisplay = true
            window?.invalidateCursorRects(for: canvas.overlay)
        }
    }
    
    /// Handle mouse-wheel zoom, trackpad zoom, and canvas keyboard shortcuts.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        stopCanvasKeys()
        if let resignKeyObserver { NotificationCenter.default.removeObserver(resignKeyObserver) }
        resignKeyObserver = nil
        guard let window else {
            stopAnimation()
            return
        }
        
        resignKeyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopCanvasKeys() }
        }
        if let windowIdentity { CropWindowRegistry.shared.attach(window, identity: windowIdentity) }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .scrollWheel, .magnify, .smartMagnify]) { [weak self] event in
            guard let self, event.window === self.window || self.window?.isKeyWindow == true else { return event }
            /// Key-up ends the hold even if focus or modifier keys changed meanwhile.
            if event.type == .keyUp, self.heldFrameKey == event.keyCode {
                self.stopFrameKey()
                return nil
            }
            if event.type == .keyDown, self.window?.isKeyWindow == true,
               !(self.window?.firstResponder is NSTextView),
               event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
               let playback = self.playback, playback.frameCount > 0,
               let character = event.charactersIgnoringModifiers, character == "[" || character == "]" {
                if !event.isARepeat {
                    self.stopFrameKey()
                    self.heldFrameKey = event.keyCode
                    playback.beginFrameHold(direction: character == "[" ? -1 : 1)
                }
                return nil
            }
            let command = event.modifierFlags.contains(.command) || NSEvent.modifierFlags.contains(.command)
            if event.type == .scrollWheel && command {
                self.commandScroll(event)
                return nil
            }
            if event.type == .smartMagnify {
                self.onFit?()
                return nil
            }
            if event.type == .magnify {
                self.zoomAroundPointer(event, factor: max(0.1, 1 + event.magnification))
                return nil
            }
            /// Hold H to pan the canvas.
            if event.type == .keyUp, self.heldHandKey == event.keyCode {
                self.setHandToolKey(nil)
                return nil
            }
            if event.type == .keyDown, self.window?.isKeyWindow == true,
               !(self.window?.firstResponder is NSTextView),
               event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
               event.charactersIgnoringModifiers?.lowercased() == "h" {
                self.setHandToolKey(event.keyCode)
                return nil
            }
            if event.type == .keyDown {
                if self.previewOnly && event.keyCode == 53 {
                    self.onExitPreview?()
                    return nil
                }
            }
            return event
        }
    }
    
    private func setHandToolKey(_ keyCode: UInt16?) {
        guard heldHandKey != keyCode else { return }
        heldHandKey = keyCode
        window?.invalidateCursorRects(for: self)
        window?.invalidateCursorRects(for: canvas.overlay)
    }
    
    /// Release held controls when leaving the canvas window.
    private func stopCanvasKeys() {
        stopFrameKey()
        setHandToolKey(nil)
        endPan()
    }
    
    private func stopFrameKey() {
        heldFrameKey = nil
        playback?.endFrameHold()
    }
    
    deinit {
        if let resignKeyObserver { NotificationCenter.default.removeObserver(resignKeyObserver) }
        animationTimer?.invalidate()
        scrollCursorReset?.cancel()
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
    }
    
    override func resetCursorRects() {
        super.resetCursorRects()
        if showingPanCursor || handToolHeld { addCursorRect(bounds, cursor: showingPanCursor ? .closedHand : .openHand) }
    }
    
    override func layout() {
        super.layout()
        /// Center a fitted image or video when opening the inspector changes the canvas size.
        let resized = lastViewportSize != contentView.bounds.size
        lastViewportSize = contentView.bounds.size
        layoutCanvas(centerSource: fit && resized && animationTimer == nil)
    }
    
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        layoutCanvas(centerSource: false)
    }
    
    private var framing: CGRect {
        CGRect(origin: .zero, size: sourceSize).union(canvas.overlay.crop.rectangle(in: sourceSize))
    }
    
    private var anchor: CGPoint {
        let size = contentView.bounds.size
        return CGPoint(
            x: insets.left + max(1, size.width - insets.left - insets.right) / 2, y: insets.top + max(1, size.height - insets.top - insets.bottom) / 2)
    }
    
    private var fittedScale: CGFloat {
        min(
            max(1, contentView.bounds.width - insets.left - insets.right - 240) / max(1, fitBounds.width),
            max(1, contentView.bounds.height - insets.top - insets.bottom - 192) / max(1, fitBounds.height))
    }
    
    /// Size and position the video on the canvas.
    private func layoutCanvas(centerSource: Bool, centerOverride: CGPoint? = nil) {
        guard !layingOut else { return }
        layingOut = true
        defer { layingOut = false }
        let viewport = contentView.bounds.size
        guard viewport.width > 0, viewport.height > 0 else { return }
        let oldImage = canvas.overlay.imageFrame
        let visibleAnchor = CGPoint(x: contentView.bounds.minX + anchor.x, y: contentView.bounds.minY + anchor.y)
        let relative =
        centerOverride
        ?? CGPoint(
            x: centerSource || oldImage.width == 0 ? framing.midX / max(1, sourceSize.width) : (visibleAnchor.x - oldImage.minX) / oldImage.width,
            y: centerSource || oldImage.height == 0 ? framing.midY / max(1, sourceSize.height) : (visibleAnchor.y - oldImage.minY) / oldImage.height)
        let scale = animatedScale ?? (fit ? fittedScale : zoom / (window?.backingScaleFactor ?? 1))
        let framedSize = CGSize(width: framing.width * scale, height: framing.height * scale)
        let documentSize = CGSize(
            width: max(viewport.width, framedSize.width + viewport.width),
            height: max(viewport.height, framedSize.height + viewport.height))
        let origin = CGPoint(
            x: insets.left + (documentSize.width - insets.left - insets.right - framedSize.width) / 2,
            y: insets.top + (documentSize.height - insets.top - insets.bottom - framedSize.height) / 2)
        let imageFrame = CGRect(
            x: origin.x - framing.minX * scale, y: origin.y - framing.minY * scale,
            width: sourceSize.width * scale, height: sourceSize.height * scale)
        canvas.frame = CGRect(origin: .zero, size: documentSize)
        canvas.positionVideo(in: imageFrame, retained: canvas.overlay.crop.rectangle(in: sourceSize), scale: scale)
        scrollDocument(
            to: CGPoint(
                x: imageFrame.minX + relative.x * imageFrame.width - anchor.x,
                y: imageFrame.minY + relative.y * imageFrame.height - anchor.y))
        /// Update the zoom slider and percentage after fitting the video.
        if fit && animationTimer == nil && sourceSize.width > 0 {
            let actualZoom = scale * (window?.backingScaleFactor ?? 1)
            if abs(actualZoom - publishedZoom) > 0.0001 {
                publishedZoom = actualZoom
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.fit, self.animationTimer == nil else { return }
                    self.onZoom?(actualZoom, true)
                }
            }
        }
    }
    
    private func scrollDocument(to point: CGPoint) {
        contentView.scroll(
            to: CGPoint(
                x: min(max(0, point.x), max(0, canvas.bounds.width - contentView.bounds.width)),
                y: min(max(0, point.y), max(0, canvas.bounds.height - contentView.bounds.height))))
        reflectScrolledClipView(contentView)
    }
    
    private func stopAnimation() {
        animationTimer?.invalidate()
        animationTimer = nil
        animatedScale = nil
    }
    
    /// Animate zooming and fitting the video.
    private func animateCamera(centerSource: Bool) {
        let oldImage = canvas.overlay.imageFrame
        guard oldImage.width > 0, sourceSize.width > 0 else {
            layoutCanvas(centerSource: true)
            return
        }
        let startScale = oldImage.width / sourceSize.width
        let startCenter = CGPoint(
            x: (contentView.bounds.minX + anchor.x - oldImage.minX) / oldImage.width,
            y: (contentView.bounds.minY + anchor.y - oldImage.minY) / oldImage.height)
        let targetCenter = centerSource ? CGPoint(x: framing.midX / sourceSize.width, y: framing.midY / sourceSize.height) : startCenter
        let targetScale = fit ? fittedScale : zoom / (window?.backingScaleFactor ?? 1)
        stopAnimation()
        let began = Date.timeIntervalSinceReferenceDate
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            let fraction = min(1, (Date.timeIntervalSinceReferenceDate - began) / 0.25)
            let eased = fraction * fraction * (3 - 2 * fraction)
            self.animatedScale = startScale + (targetScale - startScale) * eased
            let center = CGPoint(
                x: startCenter.x + (targetCenter.x - startCenter.x) * eased,
                y: startCenter.y + (targetCenter.y - startCenter.y) * eased)
            self.layoutCanvas(centerSource: false, centerOverride: center)
            if fraction >= 1 {
                self.stopAnimation()
                self.layoutCanvas(centerSource: false, centerOverride: targetCenter)
            }
        }
        animationTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    
    private func commandScroll(_ event: NSEvent) {
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.deltaY
        let amount = delta == 0 ? event.scrollingDeltaY : delta
        zoomAroundPointer(event, factor: exp(amount * (event.hasPreciseScrollingDeltas ? 0.008 : 0.12)))
    }
    
    /// Zoom toward the mouse pointer.
    private func zoomAroundPointer(_ event: NSEvent, factor: Double) {
        let oldImage = canvas.overlay.imageFrame
        guard oldImage.width > 0, sourceSize.width > 0 else { return }
        stopAnimation()
        let pointer = canvas.convert(event.locationInWindow, from: nil)
        let relative = CGPoint(x: (pointer.x - oldImage.minX) / oldImage.width, y: (pointer.y - oldImage.minY) / oldImage.height)
        let viewportPoint = CGPoint(x: pointer.x - contentView.bounds.minX, y: pointer.y - contentView.bounds.minY)
        zoom = min(CropZoomStops.maximum, max(CropZoomStops.minimum, oldImage.width / sourceSize.width * (window?.backingScaleFactor ?? 1) * factor))
        fit = false
        layoutCanvas(centerSource: false)
        let image = canvas.overlay.imageFrame
        scrollDocument(
            to: CGPoint(
                x: image.minX + relative.x * image.width - viewportPoint.x,
                y: image.minY + relative.y * image.height - viewportPoint.y))
        onZoom?(zoom, false)
    }
    
    /// Start panning the canvas.
    func beginPan(with event: NSEvent) {
        guard event.buttonNumber == 2 || event.buttonNumber == 1 || handToolHeld else { return }
        stopAnimation()
        isPanning = true
        panOrigin = event.locationInWindow
        panScrollOrigin = contentView.bounds.origin
        window?.makeFirstResponder(self)
        NSCursor.closedHand.set()
    }
    
    func dragPan(with event: NSEvent) {
        guard isPanning else { return }
        scrollDocument(
            to: CGPoint(
                x: panScrollOrigin.x - event.locationInWindow.x + panOrigin.x,
                y: panScrollOrigin.y + event.locationInWindow.y - panOrigin.y))
    }
    
    func endPan() {
        isPanning = false
        window?.invalidateCursorRects(for: self)
        window?.invalidateCursorRects(for: canvas.overlay)
    }
    
    /// Pan with the right mouse button.
    override func rightMouseDown(with event: NSEvent) { beginPan(with: event) }
    override func rightMouseDragged(with event: NSEvent) { dragPan(with: event) }
    override func rightMouseUp(with event: NSEvent) { endPan() }
    override func otherMouseDown(with event: NSEvent) { beginPan(with: event) }
    override func otherMouseDragged(with event: NSEvent) { dragPan(with: event) }
    override func otherMouseUp(with event: NSEvent) { endPan() }
    
    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) || NSEvent.modifierFlags.contains(.command) {
            commandScroll(event)
        } else {
            super.scrollWheel(with: event)
            guard event.hasPreciseScrollingDeltas else { return }
            trackpadPanning = true
            NSCursor.closedHand.set()
            scrollCursorReset?.cancel()
            let reset = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.trackpadPanning = false
                self.window?.invalidateCursorRects(for: self)
                self.window?.invalidateCursorRects(for: self.canvas.overlay)
                NSCursor.arrow.set()
                self.window?.resetCursorRects()
            }
            scrollCursorReset = reset
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: reset)
        }
    }
    
    override func magnify(with event: NSEvent) { zoomAroundPointer(event, factor: max(0.1, 1 + event.magnification)) }
    
    override func smartMagnify(with event: NSEvent) { onFit?() }
    
}
