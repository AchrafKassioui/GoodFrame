/**
 
 # Playback
 
 Written by GPT 6.1 Sol, GPT 6 Astra, and Opus 5.5.
 
 Achraf Kassioui
 Created 20 Oct 2026
 Updated 11 Dec 2026
 
 */
@preconcurrency import AVFoundation
import AppKit
import Observation
import SwiftUI

/// The presentation time of every video frame, including variable-frame-rate recordings.
struct VideoFrameIndex: Sendable {
    let times: [CMTime]
    
    /// Read frame positions without decoding the video pixels.
    static func load(asset: AVAsset, track: AVAssetTrack, duration: Double) throws -> VideoFrameIndex {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ImageError.unreadableFrame }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? ImageError.unreadableFrame }
        defer { reader.cancelReading() }
        var times: [CMTime] = []
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            for sampleIndex in 0..<CMSampleBufferGetNumSamples(sample) {
                var timing = CMSampleTimingInfo()
                guard CMSampleBufferGetSampleTimingInfo(sample, at: sampleIndex, timingInfoOut: &timing) == noErr else {
                    throw ImageError.unreadableFrame
                }
                let time = timing.presentationTimeStamp
                if time.isNumeric, time.seconds >= 0, time.seconds < duration { times.append(time) }
            }
        }
        guard reader.status == .completed else { throw reader.error ?? ImageError.unreadableFrame }
        times.sort { CMTimeCompare($0, $1) < 0 }
        var uniqueTimes: [CMTime] = []
        for time in times where uniqueTimes.last.map({ CMTimeCompare($0, time) != 0 }) ?? true {
            uniqueTimes.append(time)
        }
        guard !uniqueTimes.isEmpty else { throw ImageError.unreadableFrame }
        return VideoFrameIndex(times: uniqueTimes)
    }
    
    /// Find the frame visible at this playback time.
    func frame(at time: CMTime) -> Int {
        var lowerBound = 0
        var upperBound = times.count
        while lowerBound < upperBound {
            let middle = lowerBound + (upperBound - lowerBound) / 2
            if CMTimeCompare(times[middle], time) <= 0 {
                lowerBound = middle + 1
            } else {
                upperBound = middle
            }
        }
        return max(0, lowerBound - 1)
    }
}

/// Read the selected frame at full resolution with its original colors and HDR.
enum VideoFrameExporter {
    static func image(from url: URL, at time: CMTime) async throws -> ImageSource {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        /// Keep the displayed proportions, including videos with non-square pixels.
        generator.apertureMode = .cleanAperture
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.dynamicRangePolicy = .matchSource
        let result = try await withTaskCancellationHandler {
            try await generator.image(at: time)
        } onCancel: {
            generator.cancelAllCGImageGeneration()
        }
        try Task.checkCancellation()
        let image = result.image
        let profile = image.colorSpace.flatMap { NSColorSpace(cgColorSpace: $0)?.localizedName }
        return ImageSource(image: image, type: .png, bytes: 0, colorProfileName: profile)
    }
}

/// Track playback position and whether the video is playing.
/// Remove playback observers when the video is closed or replaced.
@MainActor @Observable
final class PlaybackState {
    private(set) var position = 0.0
    private(set) var selectedFrame = 0 {
        didSet { if selectedFrame != oldValue { playheadMoved() } }
    }
    /// Stored: updates only at the ends
    private(set) var isAtStart = true
    private(set) var isAtEnd = true
    private(set) var isPlaying = false
    private(set) var isMuted = false
    /// Remembered between launches
    var loops = UserDefaults.standard.bool(forKey: "PlaybackLoops") {
        didSet { UserDefaults.standard.set(loops, forKey: "PlaybackLoops") }
    }
    /// Remembered between launches
    var followsMovedKeyframe = UserDefaults.standard.object(forKey: "FollowsMovedKeyframe") as? Bool ?? true {
        didSet { UserDefaults.standard.set(followsMovedKeyframe, forKey: "FollowsMovedKeyframe") }
    }
    private(set) var duration = 0.0
    private(set) var frames = VideoFrameIndex(times: [])
    /// Read when needed, not tracked
    @ObservationIgnored private weak var history: EditHistory?
    private var speeds: [SpeedChange] { history?.speeds ?? [] }
    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var rateObserver: NSKeyValueObservation?
    @ObservationIgnored private var muteObserver: NSKeyValueObservation?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var statusObserver: NSKeyValueObservation?
    @ObservationIgnored private var seekTarget: Int?
    @ObservationIgnored private var seekInProgress = false
    @ObservationIgnored private var playbackRateAfterSeek: Float = 0
    @ObservationIgnored private var holdTask: Task<Void, Never>?
    @ObservationIgnored private var reverseTimer: Timer?
    @ObservationIgnored private var heldDirection: Int?
    private var scrubbing = false
    private var resumeAfterScrubbing = false
    private var reachedEnd = false
    private var operation = UUID()
    
    var frameCount: Int { frames.times.count }
    var framePosition: Double {
        get { Double(selectedFrame) }
        set {
            let requested = min(max(0, Int(newValue.rounded())), max(0, frameCount - 1))
            if requested != selectedFrame { seek(to: requested) }
        }
    }
    
    func connect(to player: AVPlayer, frames: VideoFrameIndex, duration: Double, history: EditHistory) {
        disconnect()
        self.player = player
        self.history = history
        self.frames = frames
        self.duration = duration
        playheadMoved()
        updatePosition(player.currentTime())
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, !self.scrubbing, self.reverseTimer == nil, self.seekTarget == nil else { return }
                self.updatePosition(time)
                self.followSpeed()
            }
        }
        rateObserver = player.observe(\.rate, options: [.initial, .new]) { [weak self] observed, _ in
            Task { @MainActor in
                guard let self, self.player === observed else { return }
                self.isPlaying = observed.rate != 0 || self.playbackRateAfterSeek != 0 || self.reverseTimer != nil
            }
        }
        statusObserver = player.currentItem?.observe(\.status, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in self?.performPendingSeek() }
        }
        isMuted = player.isMuted
        muteObserver = player.observe(\.isMuted, options: [.new]) { [weak self] observed, _ in
            Task { @MainActor in
                guard let self, self.player === observed else { return }
                self.isMuted = observed.isMuted
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.heldDirection == -1 {
                    self.pause()
                    self.position = 0
                    self.selectedFrame = 0
                } else {
                    self.playFromStartOrStop()
                }
            }
        }
    }
    
    private func playheadMoved() {
        isAtStart = selectedFrame == 0
        isAtEnd = selectedFrame >= frameCount - 1
        history?.playheadMoved(to: selectedFrame)
    }
    
    private func followSpeed() {
        guard let player, player.rate > 0 else { return }
        switch speeds.pace(at: selectedFrame) {
        case .speed(let speed):
            if player.rate != Float(speed) { player.rate = Float(speed) }
        case .skip:
            if let next = speeds.playedFrame(from: selectedFrame) {
                seek(to: next, rate: 1)
            } else {
                playFromStartOrStop()
            }
        }
    }
    
    private func playFromStartOrStop() {
        if loops, let first = speeds.playedFrame(from: 0) {
            seek(to: first, rate: 1)
            return
        }
        pause()
        reachedEnd = true
        position = duration
        selectedFrame = max(0, frameCount - 1)
    }
    
    /// Silence the canvas video while checking the crop.
    func toggleMute() {
        guard let player else { return }
        player.isMuted.toggle()
        isMuted = player.isMuted
    }
    
    func pause() {
        clearFrameHold()
        playbackRateAfterSeek = 0
        player?.pause()
        isPlaying = false
        resumeAfterScrubbing = false
    }
    
    /// Freeze the selected frame when Export is clicked.
    func pauseForExport() -> CMTime? {
        let wasSeeking = seekTarget != nil
        pause()
        if !wasSeeking, let player { updatePosition(player.currentTime()) }
        guard frames.times.indices.contains(selectedFrame) else { return nil }
        return frames.times[selectedFrame]
    }
    
    func togglePlayback() {
        guard player != nil else { return }
        if isPlaying {
            pause()
        } else {
            /// Start on a played frame, so a skipped section never shows.
            if let frame = speeds.playedFrame(from: reachedEnd ? 0 : selectedFrame) {
                seek(to: frame, rate: 1)
            } else {
                playFromStartOrStop()
            }
        }
    }
    
    /// Step one frame and leave playback paused.
    func step(by amount: Int) {
        if seekTarget == nil, let player { updatePosition(player.currentTime()) }
        pause()
        seek(to: selectedFrame + amount)
    }
    
    /// A tap steps once. Holding the key starts normal-speed playback.
    func beginFrameHold(direction: Int) {
        guard player != nil, frameCount > 0 else { return }
        step(by: direction)
        heldDirection = direction
        holdTask = Task { @MainActor [weak self] in
            /// Distinguish a quick frame tap from a held key.
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            self?.startHeldPlayback()
        }
    }
    
    /// Stop on an exact frame when the key is released or the window loses focus.
    func endFrameHold() {
        guard heldDirection != nil else { return }
        pause()
        if seekTarget == nil, let player { updatePosition(player.currentTime()) }
        seek(to: selectedFrame)
    }
    
    private func clearFrameHold() {
        holdTask?.cancel()
        holdTask = nil
        reverseTimer?.invalidate()
        reverseTimer = nil
        heldDirection = nil
    }
    
    private func startHeldPlayback() {
        guard player != nil, let heldDirection else { return }
        if heldDirection > 0 {
            seek(to: selectedFrame, rate: 1)
        } else {
            /// Scrub backward at normal speed using the same seeks as the timeline.
            let startTime = position
            let startUptime = ProcessInfo.processInfo.systemUptime
            let interval = min(1.0 / 60, duration / Double(frameCount))
            let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let seconds = max(0, startTime - (ProcessInfo.processInfo.systemUptime - startUptime))
                    let frame = self.frames.frame(at: CMTime(seconds: seconds, preferredTimescale: 60000))
                    if frame != self.selectedFrame { self.seek(to: frame) }
                    if seconds == 0 { self.endFrameHold() }
                }
            }
            reverseTimer = timer
            RunLoop.main.add(timer, forMode: .common)
            isPlaying = true
        }
    }
    
    /// Pause while dragging the timeline. Resume afterward if the video was playing.
    func setScrubbing(_ editing: Bool) {
        scrubbing = editing
        if editing {
            let wasPlaying = isPlaying
            pause()
            resumeAfterScrubbing = wasPlaying
        } else {
            let resume = resumeAfterScrubbing
            resumeAfterScrubbing = false
            seek(to: selectedFrame, rate: resume ? 1 : 0)
        }
    }
    
    /// Keep the latest requested frame while the player finishes its current seek.
    private func seek(to requested: Int, rate: Float = 0) {
        guard player != nil, frameCount > 0 else { return }
        selectedFrame = min(max(0, requested), frameCount - 1)
        position = frames.times[selectedFrame].seconds
        reachedEnd = false
        playbackRateAfterSeek = rate
        isPlaying = rate != 0 || reverseTimer != nil
        seekTarget = selectedFrame
        performPendingSeek()
    }
    
    /// Finish one seek before starting the next, as recommended in Apple's QA1820.
    private func performPendingSeek() {
        guard !seekInProgress, let target = seekTarget, let player,
              player.currentItem?.status == .readyToPlay else { return }
        seekInProgress = true
        let connection = operation
        player.seek(to: frames.times[target], toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak player] finished in
            Task { @MainActor in
                guard let self, self.operation == connection, self.player === player else { return }
                self.seekInProgress = false
                if self.seekTarget != target {
                    self.performPendingSeek()
                } else {
                    self.seekTarget = nil
                    let rate = self.playbackRateAfterSeek
                    self.playbackRateAfterSeek = 0
                    if finished { player?.rate = rate }
                    self.isPlaying = finished && (rate != 0 || self.reverseTimer != nil)
                }
            }
        }
    }
    
    private func updatePosition(_ time: CMTime) {
        guard time.isNumeric else { return }
        position = min(max(0, time.seconds), duration)
        selectedFrame = frames.frame(at: time)
    }
    
    func disconnect() {
        operation = UUID()
        clearFrameHold()
        seekTarget = nil
        seekInProgress = false
        playbackRateAfterSeek = 0
        player?.pause()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        rateObserver?.invalidate()
        rateObserver = nil
        statusObserver?.invalidate()
        statusObserver = nil
        muteObserver?.invalidate()
        muteObserver = nil
        isMuted = false
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        player = nil
        frames = VideoFrameIndex(times: [])
        selectedFrame = 0
        position = 0
        duration = 0
        scrubbing = false
        resumeAfterScrubbing = false
        reachedEnd = false
        isPlaying = false
    }
    
    deinit {
        holdTask?.cancel()
        reverseTimer?.invalidate()
        statusObserver?.invalidate()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        rateObserver?.invalidate()
        muteObserver?.invalidate()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }
}

/// The only part that reads the playhead every frame
struct PlaybackReadout: View {
    let playback: PlaybackState
    
    var body: some View {
        let total = playback.frameCount
        /// The widest text holds the space, so the timeline never resizes.
        Text(verbatim: "\(total)/\(total)")
            .hidden()
            .overlay(alignment: .trailing) {
                Text(verbatim: "\(playback.selectedFrame + 1)/\(total)")
            }
            .font(.caption)
            .monospacedDigit()
            .fixedSize()
            .accessibilityLabel("Frame \(playback.selectedFrame + 1) of \(total)")
            .help("\(playback.position.formatted(CropFormatting.seconds)) / \(playback.duration.formatted(CropFormatting.seconds)) s")
    }
}

/// Playback, frame scrubbing, frame stepping, time, and mute.
struct PlaybackControls: View {
    @Bindable var playback: PlaybackState
    let history: EditHistory
    
    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                FramePlaybackButton(playback: playback, direction: -1)
                    .disabled(playback.isAtStart)
                    .help("Previous frame ([)")
                Button(action: playback.togglePlayback) {
                    Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 18, height: 18)
                }
                .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")
                .help(playback.isPlaying ? "Pause (Space)" : "Play (Space)")
                FramePlaybackButton(playback: playback, direction: 1)
                    .disabled(playback.isAtEnd)
                    .help("Next frame (])")
            }
            PlaybackTimeline(playback: playback, history: history)
                .alignmentGuide(VerticalAlignment.center) { $0.height - FrameTimelineSlider.handleReach }
                .disabled(playback.frameCount < 2)
            PlaybackReadout(playback: playback)
            /// Both speaker icons use the same space so muting cannot resize the timeline.
            Button(action: playback.toggleMute) {
                Image(systemName: playback.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .frame(width: 18, height: 18)
            }
            .accessibilityLabel(playback.isMuted ? "Unmute" : "Mute")
            .help(playback.isMuted ? "Unmute" : "Mute")
        }
        .disabled(playback.frameCount == 0)
    }
}

/// Native frame buttons share the keyboard's tap and hold behavior.
struct FramePlaybackButton: NSViewRepresentable {
    let playback: PlaybackState
    let direction: Int
    @Environment(\.isEnabled) private var isEnabled
    
    func makeNSView(context: Context) -> FrameHoldButton {
        let button = FrameHoldButton()
        button.bezelStyle = .push
        button.setButtonType(.momentaryPushIn)
        button.imagePosition = .imageOnly
        button.image = NSImage(systemSymbolName: direction < 0 ? "backward.frame.fill" : "forward.frame.fill", accessibilityDescription: nil)
        button.image?.size = NSSize(width: 18, height: 18)
        button.setAccessibilityLabel(direction < 0 ? "Previous Frame" : "Next Frame")
        return button
    }
    
    func updateNSView(_ button: FrameHoldButton, context: Context) {
        button.playback = playback
        button.direction = direction
        if button.isEnabled != isEnabled {
            button.isEnabled = isEnabled
            if !isEnabled { button.endMouseHold() }
        }
    }
    
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FrameHoldButton, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }
    
    static func dismantleNSView(_ button: FrameHoldButton, coordinator: ()) {
        button.endMouseHold()
    }
}

/// Release stops playback. Keyboard and accessibility clicks still step one frame.
final class FrameHoldButton: NSButton {
    weak var playback: PlaybackState?
    var direction = 1
    private var trackingMouse = false
    private var pointerInside = false
    
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        target = self
        action = #selector(stepOnce(_:))
    }
    
    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }
    
    @objc private func stepOnce(_ sender: Any?) {
        playback?.step(by: direction)
    }
    
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        trackingMouse = true
        pointerInside = true
        highlight(true)
        playback?.beginFrameHold(direction: direction)
    }
    
    /// Leaving the button stops the hold. Dragging back onto it starts it again.
    override func mouseDragged(with event: NSEvent) {
        guard trackingMouse else { return }
        let inside = isEnabled && bounds.contains(convert(event.locationInWindow, from: nil))
        guard inside != pointerInside else { return }
        pointerInside = inside
        highlight(inside)
        if inside { playback?.beginFrameHold(direction: direction) } else { playback?.endFrameHold() }
    }
    
    override func mouseUp(with event: NSEvent) {
        endMouseHold()
    }
    
    func endMouseHold() {
        guard trackingMouse else { return }
        trackingMouse = false
        pointerInside = false
        highlight(false)
        playback?.endFrameHold()
    }
}
