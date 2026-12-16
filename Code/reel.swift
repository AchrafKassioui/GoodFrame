/**
 
 # Reel
 
 The reel joins the edited sections so playback can cross cuts and loops without seeking.
 
 Written by Opus 5.5.
 
 Achraf Kassioui
 Created 15 Dec 2026
 Updated 15 Dec 2026
 
 */
@preconcurrency import AVFoundation

struct PlaybackReel {
    struct Tracks {
        /// Keep the asset alive for as long as we use its tracks.
        private let asset: AVAsset
        let video: AVAssetTrack
        let transform: CGAffineTransform
        let end: CMTime
        let audio: [(track: AVAssetTrack, range: CMTimeRange)]
        /// Export includes disabled tracks even though playback ignores them.
        let hasAudio: Bool
        
        init(asset: AVAsset, video: AVAssetTrack) async throws {
            self.asset = asset
            self.video = video
            transform = try await video.load(.preferredTransform)
            end = try await video.load(.timeRange).end
            var audio: [(track: AVAssetTrack, range: CMTimeRange)] = []
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            for track in audioTracks where try await track.load(.isEnabled) {
                audio.append((track, try await track.load(.timeRange)))
            }
            self.audio = audio
            hasAudio = !audioTracks.isEmpty
        }
    }
    
    /// Each piece maps source frames to their time range in one pass.
    private struct Piece {
        let source: CMTimeRange
        let output: CMTimeRange
        let frames: ClosedRange<Int>
    }
    
    let asset: AVAsset
    /// Duration of one pass, excluding repeats.
    let length: CMTime
    let passes: Int
    private let pieces: [Piece]
    private let times: VideoFrameIndex
    
    /// There is no reel when every section is skipped.
    init?(tracks: Tracks, frames: VideoFrameIndex, speeds: [SpeedChange], removesAudio: Bool) throws {
        guard let first = frames.times.first else { return nil }
        var pieces: [Piece] = []
        var length = CMTime.zero
        for section in speeds.sections(times: frames.times, duration: tracks.end) {
            guard case .speed(let speed) = section.pace else { continue }
            let range = CMTimeRange(start: CMTimeMaximum(section.range.start, first), end: section.range.end)
            guard range.duration > .zero else { continue }
            let next = frames.times.firstIndex { CMTimeCompare($0, range.end) >= 0 } ?? frames.times.count
            let start = frames.frame(at: range.start)
            let output = speed == 1 ? range.duration : CMTimeMultiplyByFloat64(range.duration, multiplier: 1 / speed)
            pieces.append(Piece(source: range, output: CMTimeRange(start: length, duration: output), frames: start...max(start, next - 1)))
            length = CMTimeAdd(length, output)
        }
        guard !pieces.isEmpty, length > .zero else { return nil }
        
        let pass = AVMutableComposition()
        try Self.add(tracks.video, range: CMTimeRange(start: .zero, end: tracks.end), pieces: pieces, to: pass)
        if !removesAudio {
            for audio in tracks.audio { try Self.add(audio.track, range: audio.range, pieces: pieces, to: pass) }
        }
        
        /// Queue repeated passes so looping rarely needs a seek.
        let passes = min(1000, max(1, Int((1800 / length.seconds).rounded(.up))))
        let whole = AVMutableComposition()
        for track in pass.tracks {
            guard let added = whole.addMutableTrack(withMediaType: track.mediaType, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            if track.mediaType == .video { added.preferredTransform = tracks.transform }
            let range = CMTimeRange(start: .zero, duration: CMTimeMinimum(length, track.timeRange.end))
            guard range.duration > .zero else { continue }
            for index in 0..<passes { try added.insertTimeRange(range, of: track, at: CMTimeMultiply(length, multiplier: Int32(index))) }
        }
        asset = whole
        times = frames
        self.pieces = pieces
        self.length = length
        self.passes = passes
    }
    
    /// Use only the audio that overlaps this piece. It can end before the picture.
    private static func add(_ track: AVAssetTrack, range: CMTimeRange, pieces: [Piece], to pass: AVMutableComposition) throws {
        guard let added = pass.addMutableTrack(withMediaType: track.mediaType, preferredTrackID: kCMPersistentTrackID_Invalid) else { return }
        for piece in pieces {
            let available = CMTimeRangeGetIntersection(piece.source, otherRange: range)
            guard available.duration > .zero else { continue }
            let ratio = piece.output.duration.seconds / piece.source.duration.seconds
            let lead = CMTimeSubtract(available.start, piece.source.start)
            let start = CMTimeAdd(piece.output.start, ratio == 1 ? lead : CMTimeMultiplyByFloat64(lead, multiplier: ratio))
            try added.insertTimeRange(available, of: track, at: start)
            guard ratio != 1 else { continue }
            let full = available == piece.source
            added.scaleTimeRange(CMTimeRange(start: start, duration: available.duration), toDuration: full ? piece.output.duration : CMTimeMultiplyByFloat64(available.duration, multiplier: ratio))
        }
    }
    
    /// Map a source frame to its start time in the first pass.
    func time(ofFrame frame: Int) -> CMTime? {
        guard let piece = pieces.first(where: { $0.frames.contains(frame) }) else { return nil }
        let offset = CMTimeMaximum(.zero, CMTimeSubtract(times.times[frame], piece.source.start))
        return CMTimeAdd(piece.output.start, CMTimeMultiplyByFloat64(offset, multiplier: piece.output.duration.seconds / piece.source.duration.seconds))
    }
    
    /// Map playback time back to a source frame, accounting for skips and repeats.
    func frame(at time: CMTime) -> Int {
        let inPass = CMTimeSubtract(time, CMTimeMultiply(length, multiplier: Int32(pass(at: time))))
        let piece = pieces.last { CMTimeCompare($0.output.start, CMTimeAdd(inPass, Self.tolerance)) <= 0 } ?? pieces[0]
        let offset = CMTimeMultiplyByFloat64(CMTimeSubtract(inPass, piece.output.start), multiplier: piece.source.duration.seconds / piece.output.duration.seconds)
        return min(max(times.frame(at: CMTimeAdd(piece.source.start, offset)), piece.frames.lowerBound), piece.frames.upperBound)
    }
    
    func pass(at time: CMTime) -> Int {
        min(max(0, Int((CMTimeAdd(time, Self.tolerance).seconds / length.seconds).rounded(.down))), passes - 1)
    }
    
    func end(ofPass pass: Int) -> CMTime { CMTimeMultiply(length, multiplier: Int32(pass + 1)) }
    
    /// Allow for rounding at frame and loop boundaries.
    static let tolerance = CMTime(value: 1, timescale: 1_000_000)
}
