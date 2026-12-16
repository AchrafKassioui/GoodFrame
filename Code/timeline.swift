/**
 
 # Timeline
 
 Written by GPT 6.1 Sol, GPT 6 Astra, and Opus 5.5.
 
 Achraf Kassioui
 Created 20 Oct 2026
 Updated 16 Dec 2026
 
 */
import AppKit
import SwiftUI

struct PlaybackTimeline: NSViewRepresentable {
    let playback: PlaybackState
    let history: EditHistory
    @Environment(\.isEnabled) private var isEnabled
    
    func makeNSView(context: Context) -> FrameTimelineView {
        let view = FrameTimelineView()
        view.slider.setAccessibilityLabel("Video frame")
        return view
    }
    
    func updateNSView(_ view: FrameTimelineView, context: Context) {
        let slider = view.slider
        slider.playback = playback
        slider.history = history
        slider.speeds = history.speeds
        slider.selectedKeyframe = history.selectedSpeedIndex
        let maximum = Double(max(1, playback.frameCount - 1))
        if slider.maxValue != maximum {
            slider.maxValue = maximum
            slider.keyframesChanged()
        }
        slider.updatePosition()
        if slider.isEnabled != isEnabled {
            slider.isEnabled = isEnabled
            if !isEnabled { slider.cancelInteraction() }
        }
        slider.updateTimeBubble()
    }
    
    /// Fits the handles' click areas
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FrameTimelineView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 160, height: nsView.slider.intrinsicContentSize.height / 2 + FrameTimelineSlider.handleReach)
    }
    
    static func dismantleNSView(_ view: FrameTimelineView, coordinator: ()) {
        view.slider.cancelInteraction()
    }
}

/// Holds the slider at its natural height, at the top, with room below for the keyframe handles.
/// Left clicks on the track or thumb scrub, and on a handle grab the keyframe. Right-clicks anywhere open the speed menu.
final class FrameTimelineView: NSView {
    let slider = FrameTimelineSlider()
    private let keyframes = FrameTimelineKeyframes()
    
    override init(frame: NSRect) {
        super.init(frame: frame)
        /// Clipped, so a narrower timeline leaves no old track behind
        slider.clipsToBounds = true
        addSubview(slider)
        keyframes.slider = slider
        slider.keyframeLayer = keyframes
        addSubview(keyframes)
    }
    
    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }
    
    override func layout() {
        super.layout()
        let height = slider.intrinsicContentSize.height
        slider.frame = NSRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
        keyframes.frame = bounds
    }
    
    /// The keyboard comes here while a keyframe is selected. The selection shows it, so there's no focus ring.
    override var acceptsFirstResponder: Bool { slider.selectedKeyframe != nil }
    override var focusRingType: NSFocusRingType {
        get { .none }
        set { }
    }
    
    override func keyDown(with event: NSEvent) {
        if !slider.handleKeyframeKey(event) { super.keyDown(with: event) }
    }
    
    /// Clicking elsewhere in the window deselects.
    override func resignFirstResponder() -> Bool {
        slider.keyboardLeft()
        return super.resignFirstResponder()
    }
    
    /// Hovering the space below the track previews a new keyframe.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    
    override func mouseMoved(with event: NSEvent) {
        slider.hover(at: slider.isEnabled ? slider.convert(event.locationInWindow, from: nil) : nil)
    }
    
    override func mouseExited(with event: NSEvent) {
        slider.hover(at: nil)
    }
    
    override func resetCursorRects() {
        removeAllToolTips()
        for bar in slider.keyframeBars() {
            let rect = convert(bar.handle.insetBy(dx: -FrameTimelineSlider.handleHitMargin, dy: -FrameTimelineSlider.handleHitMargin), from: slider)
            addCursorRect(rect, cursor: .openHand)
            addToolTip(rect, owner: String(localized: "Drag to move, ⌥ for finer steps, ⌫ to remove") as NSString, userData: nil)
        }
    }
    
    /// The slider takes every click and sorts them
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else { return nil }
        return slider
    }
}

/// Keyframe bars above the slider
final class FrameTimelineKeyframes: NSView {
    weak var slider: FrameTimelineSlider?
    
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    
    override func draw(_ dirtyRect: NSRect) {
        guard let slider else { return }
        let outside = NSBezierPath(rect: bounds)
        outside.append(NSBezierPath(rect: convert(slider.bounds, from: slider)))
        outside.windingRule = .evenOdd
        outside.addClip()
        for bar in slider.keyframeShapes() {
            FrameTimelineSlider.drawKeyframe(line: convert(bar.line, from: slider), handle: convert(bar.handle, from: slider), style: bar.style)
        }
    }
}

final class FrameTimelineCell: NSSliderCell {
    override func drawBar(inside rect: NSRect, flipped: Bool) {
        guard let slider = controlView as? FrameTimelineSlider else { return super.drawBar(inside: rect, flipped: flipped) }
        slider.drawTrack(centeredAt: rect.midY)
    }
}

/// Native thumb and keys, with instant seeking
final class FrameTimelineSlider: NSSlider {
    weak var playback: PlaybackState?
    weak var history: EditHistory?
    /// The model's keyframes. Cursor areas follow them.
    var speeds: [SpeedChange] = [] {
        didSet { if speeds != oldValue { keyframesChanged() } }
    }
    weak var keyframeLayer: NSView?
    fileprivate(set) var selectedKeyframe: Int? {
        didSet { if selectedKeyframe != oldValue { redraw() } }
    }
    /// The view's height comes from this
    static let trackHeight: CGFloat = 12
    static let handleGap: CGFloat = 4
    static let handleRadius: CGFloat = 4.5
    static let handleHitMargin: CGFloat = 3
    /// From the track's center to the bottom of a handle's click area.
    static let handleReach = trackHeight / 2 + handleGap + handleRadius * 2 + handleHitMargin
    private var trackHeight: CGFloat { Self.trackHeight }
    private var scrubbing = false
    private var hovering = false
    /// Like the thumb: the model changes on release
    private var drag: (index: Int, frame: Int)? {
        didSet { redraw() }
    }
    private var shownSpeeds: [SpeedChange] {
        guard let drag, speeds.indices.contains(drag.index) else { return speeds }
        var shown = speeds
        shown[drag.index].frame = drag.frame
        return shown
    }
    private var hoverArea: NSTrackingArea?
    private var resignObserver: NSObjectProtocol?
    private let timeBubble = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let timeLabel = NSTextField(labelWithString: "")
    
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        target = self
        action = #selector(changeFrame(_:))
        isContinuous = true
        minValue = 0
        numberOfTickMarks = 0
        timeLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        timeLabel.alignment = .center
        /// The time bubble never takes focus from the slider or playback controls.
        timeBubble.isReleasedWhenClosed = false
        timeBubble.isOpaque = false
        timeBubble.backgroundColor = .clear
        timeBubble.hasShadow = true
        timeBubble.animationBehavior = .none
        timeBubble.ignoresMouseEvents = true
        timeBubble.hidesOnDeactivate = true
        timeBubble.isExcludedFromWindowsMenu = true
        let background = NSVisualEffectView()
        background.material = .toolTip
        background.blendingMode = .withinWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 6
        background.layer?.masksToBounds = true
        background.addSubview(timeLabel)
        timeBubble.contentView = background
    }
    
    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }
    
    override class var cellClass: AnyClass? {
        get { FrameTimelineCell.self }
        set { }
    }
    
    /// The thumb never shows focus
    func select(_ index: Int?) {
        selectedKeyframe = index
        history?.selectedSpeedChange = index
        guard let container = superview else { return }
        if index != nil {
            window?.makeFirstResponder(container)
        } else if window?.firstResponder === container {
            window?.makeFirstResponder(nil)
        }
    }
    
    /// Clears the selection when the timeline view loses the keyboard.
    func keyboardLeft() {
        selectedKeyframe = nil
        history?.selectedSpeedChange = nil
    }
    
    /// Faded keyframe where a click adds one
    var phantomFrame: Int? {
        didSet {
            guard phantomFrame != oldValue else { return }
            redraw()
            updateTimeBubble()
        }
    }
    
    /// The space below the track, outside the thumb.
    private func isInLane(_ point: NSPoint) -> Bool {
        guard let sliderCell = cell as? NSSliderCell, !sliderCell.knobRect(flipped: isFlipped).contains(point) else { return false }
        return (point.y - trackMidY) * (isFlipped ? 1 : -1) > trackHeight / 2
    }
    
    private func newKeyframeFrame(at point: NSPoint) -> Int? {
        guard isInLane(point), keyframe(at: point) == nil else { return nil }
        let frame = frame(atX: point.x)
        return frame > 0 && !speeds.contains { $0.frame == frame } ? frame : nil
    }
    
    func hover(at point: NSPoint?) {
        phantomFrame = point.flatMap { newKeyframeFrame(at: $0) }
    }
    
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        cancelInteraction()
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        guard let window else { return }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancelInteraction() }
        }
    }
    
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        hoverArea = area
        addTrackingArea(area)
    }
    
    override func mouseEntered(with event: NSEvent) {
        hovering = true
        updateTimeBubble()
    }
    
    override func mouseExited(with event: NSEvent) {
        hovering = false
        updateTimeBubble()
    }
    
    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let sliderCell = cell as? NSSliderCell else { return }
        let point = convert(event.locationInWindow, from: nil)
        if let index = keyframe(at: point) {
            dragKeyframe(index, from: event)
            return
        }
        /// Adding a keyframe drags it right away. Both are one undo step.
        if isInLane(point) {
            guard let frame = newKeyframeFrame(at: point), let history else { return }
            history.begin()
            history.splitSpeed(at: frame)
            phantomFrame = nil
            speeds = history.speeds
            if let index = history.selectedSpeedIndex { dragKeyframe(index, from: event) } else { select(nil) }
            history.end()
            return
        }
        guard accepts(point) else { return }
        select(nil)
        scrubbing = true
        playback?.setScrubbing(true)
        
        /// Jump to a clicked frame before AppKit starts dragging the thumb.
        if !sliderCell.knobRect(flipped: isFlipped).contains(point) {
            let travel = bounds.insetBy(dx: sliderCell.knobThickness / 2, dy: 0)
            let fraction = min(1, max(0, (point.x - travel.minX) / max(1, travel.width)))
            doubleValue = (minValue + Double(fraction) * (maxValue - minValue)).rounded()
            changeFrame(self)
            displayIfNeeded()
        }
        
        /// AppKit tracks the thumb until the mouse button is released.
        super.mouseDown(with: event)
        guard scrubbing else { return }
        scrubbing = false
        playback?.setScrubbing(false)
        updatePosition()
        updateTimeBubble()
    }
    
    /// Let AppKit move the thumb during a drag. Playback uses whole frames.
    func updatePosition() {
        guard !scrubbing, let playback else { return }
        if doubleValue != playback.framePosition { doubleValue = playback.framePosition }
    }
    
    @objc private func changeFrame(_ sender: Any?) {
        if !scrubbing { playback?.pause() }
        playback?.framePosition = doubleValue
        updatePosition()
        updateTimeBubble()
    }
    
    /// Position the time bubble at the selected frame before the slider redraws.
    private var thumbRect: NSRect {
        guard let sliderCell = cell as? NSSliderCell else { return .zero }
        var knob = sliderCell.knobRect(flipped: isFlipped)
        let fraction = min(1, max(0, (doubleValue - minValue) / max(1, maxValue - minValue)))
        let travel = bounds.insetBy(dx: sliderCell.knobThickness / 2, dy: 0)
        knob.origin.x = travel.minX + CGFloat(fraction) * max(0, travel.width) - knob.width / 2
        return knob
    }
    
    /// One time: dragged keyframe, hover, then thumb
    private var bubbleSubject: (seconds: Double, anchor: NSRect)? {
        guard isEnabled, let playback else { return nil }
        let keyframe = drag?.frame ?? phantomFrame
        if let keyframe, playback.frames.times.indices.contains(keyframe) {
            let x = x(forValue: Double(keyframe))
            return (playback.frames.times[keyframe].seconds, NSRect(x: x - 1, y: bounds.minY, width: 2, height: bounds.height))
        }
        return hovering || scrubbing ? (playback.position, thumbRect) : nil
    }
    
    func updateTimeBubble() {
        guard let subject = bubbleSubject, let window else {
            hideTimeBubble()
            return
        }
        timeLabel.stringValue = "\(subject.seconds.formatted(CropFormatting.seconds)) s"
        let size = timeLabel.fittingSize
        timeLabel.frame = NSRect(x: 8, y: 6, width: size.width, height: size.height)
        let knob = window.convertToScreen(convert(subject.anchor, to: nil))
        let frame = NSRect(x: knob.midX - (size.width + 16) / 2, y: knob.maxY + 6, width: size.width + 16, height: size.height + 12)
        if timeBubble.appearance !== window.effectiveAppearance {
            timeBubble.appearance = window.effectiveAppearance
        }
        timeBubble.setFrame(frame, display: true)
        if timeBubble.parent !== window {
            timeBubble.parent?.removeChildWindow(timeBubble)
            window.addChildWindow(timeBubble, ordered: .above)
        }
        if !timeBubble.isVisible { timeBubble.orderFront(nil) }
    }
    
    private func hideTimeBubble() {
        guard timeBubble.isVisible || timeBubble.parent != nil else { return }
        timeBubble.orderOut(nil)
        timeBubble.parent?.removeChildWindow(timeBubble)
    }
    
    // MARK: Speed Track
    
    /// Where a frame sits on the track, matching the thumb's travel.
    private func x(forValue value: Double) -> CGFloat {
        let knob = (cell as? NSSliderCell)?.knobThickness ?? 20
        let travel = bounds.insetBy(dx: knob / 2, dy: 0)
        return travel.minX + CGFloat(min(1, max(0, value / max(1, maxValue)))) * travel.width
    }
    
    private func frame(atX x: CGFloat) -> Int {
        let knob = (cell as? NSSliderCell)?.knobThickness ?? 20
        let travel = bounds.insetBy(dx: knob / 2, dy: 0)
        return Int((min(1, max(0, (x - travel.minX) / max(1, travel.width))) * maxValue).rounded())
    }
    
    /// One step from blue toward red per speed. Skipped is gray
    static func color(for pace: SpeedChange.Pace) -> NSColor {
        guard case .speed(let speed) = pace else { return .systemGray }
        let steps = SpeedChange.steps
        let index = steps.firstIndex { $0 >= speed } ?? steps.count - 1
        let blue = NSColor.systemBlue.usingColorSpace(.sRGB) ?? .systemBlue
        let red = NSColor(CropAppearance.exportAccent).usingColorSpace(.sRGB) ?? .systemRed
        return blue.blended(withFraction: CGFloat(index) / CGFloat(steps.count - 1), of: red) ?? blue
    }
    
    func drawTrack(centeredAt midY: CGFloat) {
        /// Spans the thumb's travel
        let start = x(forValue: 0)
        let track = NSRect(x: start, y: midY - trackHeight / 2, width: x(forValue: maxValue) - start, height: trackHeight)
        /// The video plays at 1× until the first keyframe.
        let shown = shownSpeeds
        let starts: [SpeedChange] = shown.first?.frame == 0 ? shown : [SpeedChange(frame: 0, pace: .speed(1))] + shown
        let edges = starts.indices.map { index in
            (left: index == 0 ? track.minX : x(forValue: Double(starts[index].frame)),
             right: index + 1 < starts.count ? x(forValue: Double(starts[index + 1].frame)) : track.maxX)
        }
        
        let playhead = x(forValue: doubleValue)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: track, xRadius: 3, yRadius: 3).addClip()
        for (index, start) in starts.enumerated() {
            let color = Self.color(for: start.pace)
            let section = NSRect(x: edges[index].left, y: track.minY, width: edges[index].right - edges[index].left, height: track.height)
            color.withAlphaComponent(0.25).setFill()
            section.fill()
            color.setFill()
            section.intersection(NSRect(x: track.minX, y: track.minY, width: max(0, playhead - track.minX), height: track.height)).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        
        for (index, start) in starts.enumerated() where edges[index].right - edges[index].left > 30 {
            let center = (edges[index].left + edges[index].right) / 2
            let label = NSAttributedString(
                string: SpeedInspectorSection.label(start.pace),
                attributes: [
                    .font: NSFont.systemFont(ofSize: 9, weight: .semibold),
                    .foregroundColor: center < playhead ? NSColor.white : NSColor.secondaryLabelColor,
                ])
            let size = label.size()
            label.draw(at: NSPoint(x: center - size.width / 2, y: midY - size.height / 2))
        }
        
        /// Before the thumb, so it stays on top
        for bar in keyframeShapes() {
            Self.drawKeyframe(line: bar.line, handle: bar.handle, style: bar.style)
        }
    }
    
    enum KeyframeStyle { case normal, selected, phantom }
    
    static func drawKeyframe(line: NSRect, handle: NSRect, style: KeyframeStyle) {
        let shape = NSBezierPath(roundedRect: line, xRadius: line.width / 2, yRadius: line.width / 2)
        shape.append(NSBezierPath(ovalIn: style == .selected ? handle.insetBy(dx: -1.5, dy: -1.5) : handle))
        let opacity: CGFloat = style == .phantom ? 0.35 : 1
        NSColor.white.withAlphaComponent(opacity).setStroke()
        shape.lineWidth = 3
        shape.stroke()
        (style == .selected ? NSColor.controlAccentColor : NSColor.black).withAlphaComponent(opacity).setFill()
        shape.fill()
    }
    
    /// AppKit only redraws the thumb and its own thinner bar, which leaves old pieces of the track behind
    override func setNeedsDisplay(_ invalidRect: NSRect) { super.setNeedsDisplay(bounds) }
    
    func redraw() {
        needsDisplay = true
        keyframeLayer?.needsDisplay = true
    }
    
    func keyframesChanged() {
        redraw()
        if let container = superview { window?.invalidateCursorRects(for: container) }
    }
    
    private var trackMidY: CGFloat { (cell as? NSSliderCell)?.barRect(flipped: isFlipped).midY ?? bounds.midY }
    
    /// In slider coordinates
    func keyframeBars() -> [(line: NSRect, handle: NSRect, selected: Bool)] {
        shownSpeeds.enumerated().map { index, keyframe in
            let shape = keyframeShape(at: keyframe.frame)
            return (shape.line, shape.handle, index == selectedKeyframe)
        }
    }
    
    /// The keyframes to draw, with the hover preview last.
    func keyframeShapes() -> [(line: NSRect, handle: NSRect, style: KeyframeStyle)] {
        let bars = keyframeBars().map { ($0.line, $0.handle, $0.selected ? KeyframeStyle.selected : .normal) }
        guard let phantomFrame else { return bars }
        let phantom = keyframeShape(at: phantomFrame)
        return bars + [(phantom.line, phantom.handle, .phantom)]
    }
    
    private func keyframeShape(at frame: Int) -> (line: NSRect, handle: NSRect) {
        let down: CGFloat = isFlipped ? 1 : -1
        let radius = Self.handleRadius
        let top = trackMidY - down * (trackHeight / 2 + 2)
        let handleCenter = trackMidY + down * (trackHeight / 2 + Self.handleGap + radius)
        let x = x(forValue: Double(frame))
        let line = NSRect(x: x - 1, y: min(top, handleCenter), width: 2, height: abs(handleCenter - top))
        let handle = NSRect(x: x - radius, y: handleCenter - radius, width: radius * 2, height: radius * 2)
        return (line, handle)
    }
    
    /// The thumb, the track, and the keyframe handles take left clicks. The space around them only opens the menu.
    func accepts(_ point: NSPoint) -> Bool {
        guard point.x >= bounds.minX && point.x <= bounds.maxX else { return false }
        if let sliderCell = cell as? NSSliderCell, sliderCell.knobRect(flipped: isFlipped).contains(point) { return true }
        return abs(point.y - trackMidY) <= trackHeight / 2 || keyframe(at: point) != nil
    }
    
    /// The track and thumb always scrub
    private func keyframe(at point: NSPoint) -> Int? {
        guard let sliderCell = cell as? NSSliderCell, !sliderCell.knobRect(flipped: isFlipped).contains(point) else { return nil }
        guard abs(point.y - trackMidY) > trackHeight / 2 else { return nil }
        let bars = keyframeBars()
        return bars.indices
            .filter { bars[$0].handle.insetBy(dx: -Self.handleHitMargin, dy: -Self.handleHitMargin).contains(point) }
            .min { abs(bars[$0].handle.midX - point.x) < abs(bars[$1].handle.midX - point.x) }
    }
    
    /// A click that moves less than this only selects
    static let dragThreshold: CGFloat = 3
    
    /// One drag, one undo step. Option moves ten times slower
    private func dragKeyframe(_ index: Int, from event: NSEvent) {
        guard speeds.indices.contains(index), let frameCount = playback?.frameCount else { return }
        let follows = playback?.followsMovedKeyframe == true
        let start = speeds[index].frame
        select(index)
        NSCursor.closedHand.push()
        drag = (index, start)
        if follows {
            playback?.setScrubbing(true)
            showFrame(start)
        }
        updateTimeBubble()
        defer {
            NSCursor.pop()
            if follows { playback?.setScrubbing(false) }
            updateTimeBubble()
        }
        
        /// Follow the mouse once it has moved past the threshold, from there. Only the timeline and the playhead change.
        var position = Double(start)
        let pressX = convert(event.locationInWindow, from: nil).x
        var lastX: CGFloat?
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type == .leftMouseDragged {
            let x = convert(next.locationInWindow, from: nil).x
            guard let previousX = lastX else {
                if abs(x - pressX) >= Self.dragThreshold { lastX = x }
                continue
            }
            let knob = (cell as? NSSliderCell)?.knobThickness ?? 20
            let pointsPerFrame = (bounds.width - knob) / CGFloat(max(1, maxValue)) * (next.modifierFlags.contains(.option) ? 10 : 1)
            position += Double((x - previousX) / max(0.01, pointsPerFrame))
            lastX = x
            let frame = speeds.moving(index, to: Int(position.rounded()), frameCount: frameCount)[index].frame
            guard frame != drag?.frame else { continue }
            drag = (index, frame)
            if follows { showFrame(frame) }
            updateTimeBubble()
        }
        
        /// On release, the model changes once. That is one undo step.
        if let drag, drag.frame != start { moveKeyframe(index, to: drag.frame) }
        drag = nil
    }
    
    /// Updates before SwiftUI passes the keyframes back
    private func moveKeyframe(_ index: Int, to frame: Int) {
        guard let history, let playback else { return }
        let moved = history.speeds.moving(index, to: frame, frameCount: playback.frameCount)
        guard moved != history.speeds else { return }
        history.speeds = moved
        speeds = moved
    }
    
    private func nudgeKeyframe(_ index: Int, by amount: Int) {
        moveKeyframe(index, to: speeds[index].frame + amount)
        if playback?.followsMovedKeyframe == true { showFrame(speeds[index].frame) }
    }
    
    /// Put the playhead and thumb on a frame, so the canvas shows it.
    private func showFrame(_ frame: Int) {
        guard let playback else { return }
        playback.framePosition = Double(frame)
        updatePosition()
    }
    
    /// The section joins the one before it.
    private func removeKeyframe(_ index: Int) {
        guard let history, history.speeds.indices.contains(index) else { return }
        history.speeds.remove(at: index)
        select(nil)
    }
    
    /// False for other keys
    func handleKeyframeKey(_ event: NSEvent) -> Bool {
        guard let index = selectedKeyframe, speeds.indices.contains(index) else { return false }
        switch event.keyCode {
        case 123: nudgeKeyframe(index, by: -1)
        case 124: nudgeKeyframe(index, by: 1)
        case 51, 117: removeKeyframe(index)
        case 53: select(nil)
        default: return false
        }
        return true
    }
    
    /// Right-click sets the speed of the clicked section or skips it, and adds or removes a keyframe.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard isEnabled, history != nil else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        let menu = NSMenu()
        let clickedIndex = keyframe(at: point)
        let clickedFrame = clickedIndex.map { speeds[$0].frame } ?? frame(atX: point.x)
        
        let current = speeds.pace(at: clickedFrame)
        for pace in SpeedChange.paces {
            if pace == .skip { menu.addItem(.separator()) }
            let item = NSMenuItem(title: SpeedInspectorSection.label(pace), action: #selector(setPaceFromMenu(_:)), keyEquivalent: "")
            item.representedObject = (frame: clickedFrame, pace: pace)
            item.target = self
            item.state = pace == current ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        
        if let index = clickedIndex {
            let item = NSMenuItem(title: String(localized: "Remove Speed Change"), action: #selector(removeFromMenu(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
            menu.addItem(item)
        } else {
            let item = NSMenuItem(title: String(localized: "Add Speed Change Here"), action: #selector(addFromMenu(_:)), keyEquivalent: "")
            item.tag = frame(atX: point.x)
            item.target = self
            item.isEnabled = item.tag > 0 && !speeds.contains { $0.frame == item.tag }
            menu.autoenablesItems = false
            menu.addItem(item)
        }
        return menu
    }
    
    @objc private func addFromMenu(_ item: NSMenuItem) {
        guard let history else { return }
        history.splitSpeed(at: item.tag)
        select(history.selectedSpeedIndex)
    }
    
    @objc private func removeFromMenu(_ item: NSMenuItem) {
        removeKeyframe(item.tag)
    }
    
    @objc private func setPaceFromMenu(_ item: NSMenuItem) {
        guard let history, let (frame, pace) = item.representedObject as? (frame: Int, pace: SpeedChange.Pace) else { return }
        history.speeds = history.speeds.settingPace(pace, forSectionAt: frame)
    }
    
    /// Stop scrubbing and hide the time when leaving the window or closing the video.
    func cancelInteraction() {
        hovering = false
        if scrubbing {
            scrubbing = false
            playback?.pause()
            playback?.setScrubbing(false)
        }
        hideTimeBubble()
    }
    
    deinit {
        timeBubble.close()
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
    }
}
