/**
 
 # Playback
 
 Written by GPT 6.1 Sol, GPT 6 Astra, and Opus 5.5.
 
 Achraf Kassioui
 Created 20 Oct 2026
 Updated 15 Dec 2026
 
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
        /// The player rounds times down, which can land just before a frame's start.
        let time = CMTimeAdd(time, PlaybackReel.tolerance)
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

/// Two players. One shows the still frame and follows every seek. The other plays the reel on top, and only shows while moving.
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
    private(set) var hasAudio = false
    /// No sound in the video, or removed from the export
    var isSilent: Bool { !hasAudio || history?.removesAudio == true }
    /// Remembered between launches
    var loops = UserDefaults.standard.bool(forKey: "PlaybackLoops") {
        didSet {
            UserDefaults.standard.set(loops, forKey: "PlaybackLoops")
            updateReelEnd()
        }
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
    @ObservationIgnored private var statusObserver: NSKeyValueObservation?
    @ObservationIgnored private var seekTarget: Int?
    @ObservationIgnored private var seekInProgress = false
    @ObservationIgnored private let reelPlayer = AVPlayer()
    @ObservationIgnored private var reel: PlaybackReel?
    @ObservationIgnored private var tracks: PlaybackReel.Tracks?
    @ObservationIgnored private var reelStart: CMTime?
    @ObservationIgnored private var reelEnd = CMTime.zero
    @ObservationIgnored private var reelVisible = false
    @ObservationIgnored private var reelOutdated = false
    @ObservationIgnored private var resumeAfterEdit = false
    @ObservationIgnored private weak var stillLayer: AVPlayerLayer?
    @ObservationIgnored private weak var reelLayer: AVPlayerLayer?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var rateObserver: NSKeyValueObservation?
    @ObservationIgnored private var muteObserver: NSKeyValueObservation?
    @ObservationIgnored private var reelStatusObserver: NSKeyValueObservation?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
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
    
    /// The canvas layers for the still frame and the reel
    func attach(still: AVPlayerLayer, reel: AVPlayerLayer) {
        guard stillLayer !== still || reelLayer !== reel else { return }
        stillLayer = still
        reelLayer = reel
        reel.player = reelPlayer
        showReel(reelVisible)
    }
    
    private func showReel(_ visible: Bool) {
        reelVisible = visible
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        reelLayer?.opacity = visible ? 1 : 0
        stillLayer?.opacity = visible ? 0 : 1
        CATransaction.commit()
    }
    
    func connect(to player: AVPlayer, tracks: PlaybackReel.Tracks, frames: VideoFrameIndex, duration: Double, history: EditHistory) {
        disconnect()
        player.isMuted = true
        self.player = player
        self.tracks = tracks
        hasAudio = tracks.hasAudio
        self.history = history
        self.frames = frames
        self.duration = duration
        playheadMoved()
        statusObserver = player.currentItem?.observe(\.status, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in self?.performPendingSeek() }
        }
        reelPlayer.actionAtItemEnd = .pause
        timeObserver = reelPlayer.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.reelMoved(to: time) }
        }
        /// Something else stopped the sound, such as unplugged headphones
        rateObserver = reelPlayer.observe(\.rate, options: [.new]) { [weak self] observed, _ in
            Task { @MainActor in
                guard let self, self.isPlaying, self.reverseTimer == nil, self.reelStart == nil, observed.rate == 0,
                      let item = observed.currentItem, item.currentTime().seconds < self.reelEnd.seconds - 0.1 else { return }
                self.pause()
            }
        }
        isMuted = reelPlayer.isMuted
        muteObserver = reelPlayer.observe(\.isMuted, options: [.new]) { [weak self] observed, _ in
            Task { @MainActor in self?.isMuted = observed.isMuted }
        }
        history.playbackChanged = { [weak self] in self?.playbackEdited() }
        makeReel()
    }
    
    /// An edit while playing first shows the still frame, then continues from it.
    private func playbackEdited() {
        if isPlaying, reverseTimer == nil {
            pause()
            resumeAfterEdit = true
        }
        if reelVisible, seekTarget != nil { reelOutdated = true } else { makeReel() }
    }
    
    /// Join the played sections
    private func makeReel() {
        guard player != nil, let tracks else { return }
        let resume = resumeAfterEdit || (isPlaying && reverseTimer == nil)
        if resume { pause() }
        resumeAfterEdit = false
        reelOutdated = false
        reelStart = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        do {
            reel = try PlaybackReel(tracks: tracks, frames: frames, speeds: speeds, removesAudio: history?.removesAudio == true)
        } catch {
            reel = nil
            NSLog("Good Frame could not prepare playback: %@", String(describing: error))
        }
        guard let reel else {
            reelStatusObserver = nil
            reelPlayer.replaceCurrentItem(with: nil)
            return
        }
        let item = AVPlayerItem(asset: reel.asset)
        /// The export uses the same pitch correction
        item.audioTimePitchAlgorithm = .spectral
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reelEnded() }
        }
        reelStatusObserver = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            Task { @MainActor in
                if observed.status == .failed { self?.pause() } else { self?.startReel() }
            }
        }
        reelPlayer.replaceCurrentItem(with: item)
        updateReelEnd()
        if resume { play() }
    }
    
    /// Without Loop, playback ends with the current pass.
    private func updateReelEnd() {
        guard let reel else { return }
        reelEnd = reel.end(ofPass: loops ? reel.passes - 1 : reel.pass(at: reelStart ?? reelPlayer.currentTime()))
        reelPlayer.currentItem?.forwardPlaybackEndTime = reelEnd
    }
    
    /// The end of a pass still shows its last frame.
    private func shownFrame(of reel: PlaybackReel, at time: CMTime) -> Int {
        reel.frame(at: CMTimeMinimum(time, CMTimeSubtract(reelEnd, CMTime(value: 1, timescale: 10_000))))
    }
    
    private func reelMoved(to time: CMTime) {
        guard let reel, isPlaying, reelStart == nil, reelPlayer.rate > 0 else { return }
        selectedFrame = shownFrame(of: reel, at: time)
        position = frames.times[selectedFrame].seconds
        if !reelVisible { showReel(true) }
    }
    
    private func reelEnded() {
        guard isPlaying, reelStart == nil else { return }
        if loops, let first = speeds.playedFrame(from: 0) {
            play(from: first)
        } else {
            pause()
            reachedEnd = true
        }
    }
    
    private func playheadMoved() {
        isAtStart = selectedFrame == 0
        isAtEnd = selectedFrame >= frameCount - 1
        history?.playheadMoved(to: selectedFrame)
    }
    
    /// Silence the canvas video while checking the crop.
    func toggleMute() {
        reelPlayer.isMuted.toggle()
        isMuted = reelPlayer.isMuted
    }
    
    /// Stop on the frame being shown. The reel stays up until the still frame is ready under it.
    func pause() {
        let reversing = reverseTimer != nil
        clearFrameHold()
        resumeAfterScrubbing = false
        resumeAfterEdit = false
        guard isPlaying else { return }
        isPlaying = false
        /// Backward holds only move the still frame
        if reversing { return }
        let started = reelStart == nil
        reelPlayer.pause()
        reelStart = nil
        if started, let reel { seek(to: shownFrame(of: reel, at: reelPlayer.currentTime())) }
    }
    
    /// Freeze the selected frame when Export is clicked.
    func pauseForExport() -> CMTime? {
        pause()
        guard frames.times.indices.contains(selectedFrame) else { return nil }
        return frames.times[selectedFrame]
    }
    
    func togglePlayback() {
        guard player != nil else { return }
        if isPlaying {
            pause()
        } else {
            play()
        }
    }
    
    /// Start on a played frame. With none left ahead, start over.
    private func play() {
        let next = reachedEnd || isAtEnd ? nil : speeds.playedFrame(from: selectedFrame)
        if let frame = next ?? speeds.playedFrame(from: 0) { play(from: frame) }
    }
    
    /// The still frame moves there at once. The reel takes over when it starts moving.
    private func play(from frame: Int) {
        guard let reel, let start = reel.time(ofFrame: frame) else { return }
        seek(to: frame)
        isPlaying = true
        reelStart = start
        startReel()
    }
    
    private func startReel() {
        guard let start = reelStart, let item = reelPlayer.currentItem, item.status == .readyToPlay else { return }
        updateReelEnd()
        reelPlayer.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                guard let self, finished, self.reelStart == start, self.reelPlayer.currentItem === item else { return }
                self.reelStart = nil
                self.reelPlayer.rate = 1
            }
        }
    }
    
    /// Step one frame and leave playback paused.
    func step(by amount: Int) {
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
            play()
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
            if resume { play() } else { seek(to: selectedFrame) }
        }
    }
    
    /// Keep the latest requested frame while the player finishes its current seek.
    private func seek(to requested: Int) {
        guard player != nil, frameCount > 0 else { return }
        selectedFrame = min(max(0, requested), frameCount - 1)
        position = frames.times[selectedFrame].seconds
        reachedEnd = false
        seekTarget = selectedFrame
        performPendingSeek()
    }
    
    /// Finish one seek before starting the next, as recommended in Apple's QA1820.
    private func performPendingSeek() {
        guard !seekInProgress, let target = seekTarget, let player,
              player.currentItem?.status == .readyToPlay else { return }
        seekInProgress = true
        let connection = operation
        player.seek(to: frames.times[target], toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak player] _ in
            Task { @MainActor in
                guard let self, self.operation == connection, self.player === player else { return }
                self.seekInProgress = false
                if !self.isPlaying || self.reverseTimer != nil || self.reelStart != nil { self.showReel(false) }
                if self.seekTarget != target {
                    self.performPendingSeek()
                } else {
                    self.seekTarget = nil
                    if self.reelOutdated { self.makeReel() }
                }
            }
        }
    }
    
    func disconnect() {
        operation = UUID()
        clearFrameHold()
        seekTarget = nil
        seekInProgress = false
        isPlaying = false
        resumeAfterEdit = false
        reelOutdated = false
        reelStart = nil
        reel = nil
        tracks = nil
        hasAudio = false
        history?.playbackChanged = nil
        reelPlayer.pause()
        reelPlayer.replaceCurrentItem(with: nil)
        reelPlayer.isMuted = false
        showReel(false)
        if let timeObserver { reelPlayer.removeTimeObserver(timeObserver) }
        timeObserver = nil
        rateObserver = nil
        statusObserver = nil
        reelStatusObserver = nil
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
    }
    
    deinit {
        holdTask?.cancel()
        reverseTimer?.invalidate()
        if let timeObserver { reelPlayer.removeTimeObserver(timeObserver) }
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
                Image(systemName: playback.isMuted || playback.isSilent ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .frame(width: 18, height: 18)
            }
            .disabled(playback.isSilent)
            .accessibilityLabel(playback.isMuted ? "Unmute" : "Mute")
            .help(playback.isSilent ? "No audio" : (playback.isMuted ? "Unmute" : "Mute"))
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
