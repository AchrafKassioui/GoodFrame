/**
 
 # Video Encoding
 
 Written by GPT 6.1 Sol, GPT 6 Astra, and Opus 5.5.
 
 Achraf Kassioui
 Created 20 Oct 2026
 Updated 15 Dec 2026
 
 */
@preconcurrency import AVFoundation
import AppKit
import UniformTypeIdentifiers
import VideoToolbox

/// The codec and bitrate used for export.
struct EncodingSettings: Sendable, Equatable, Codable {
    enum Codec: String, CaseIterable, Identifiable, Sendable, Codable {
        case h264 = "H.264"
        case hevc = "HEVC"
        
        var id: String { rawValue }
        var avCodec: AVVideoCodecType { self == .h264 ? .h264 : .hevc }
    }
    
    var codec: Codec = .hevc
    var megabitsPerSecond = 2.5
    var container = VideoContainer.preferred
    
    /// The menu and slider use the same bitrate limits for the opened video.
    static func bitrateRange(for sourceMbps: Double) -> ClosedRange<Double> {
        min(0.5, max(0.01, sourceMbps))...max(40, ceil(sourceMbps))
    }
    
    var isValid: Bool { megabitsPerSecond.isFinite && (0.01...10000).contains(megabitsPerSecond) }
}

/// The exported file. MOV keeps Apple metadata such as Retina sizing. MP4 plays everywhere on the web.
enum VideoContainer: String, CaseIterable, Identifiable, Sendable, Codable {
    case mp4 = "MP4"
    case mov = "MOV"
    
    var id: String { rawValue }
    var fileType: AVFileType { self == .mp4 ? .mp4 : .mov }
    var contentType: UTType { self == .mp4 ? .mpeg4Movie : .quickTimeMovie }
    var fileExtension: String { self == .mp4 ? "mp4" : "mov" }
    
    /// The last container chosen, kept between exports.
    static var preferred: VideoContainer {
        get { UserDefaults.standard.string(forKey: "VideoContainer").flatMap(VideoContainer.init(rawValue:)) ?? .mp4 }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "VideoContainer") }
    }
}

struct SpeedChange: Equatable, Sendable, Codable {
    var frame: Int
    var pace: Pace
    
    /// A section plays at a speed, or is skipped in playback and export.
    enum Pace: Hashable, Sendable {
        case speed(Double)
        case skip
    }
    
    /// The speeds offered in the inspector.
    static let steps: [Double] = [1, 1.5, 2, 3, 4, 6, 8, 10]
    /// Every choice in the speed menus: the speeds, then Skip.
    static let paces: [Pace] = steps.map { .speed($0) } + [.skip]
}

/// A part of the source video and the pace it is exported at.
struct SpeedSection: Sendable {
    let range: CMTimeRange
    let pace: SpeedChange.Pace
}

extension Array where Element == SpeedChange {
    /// The pace in effect at a frame. The video starts at 1×.
    func pace(at frame: Int) -> SpeedChange.Pace {
        last(where: { $0.frame <= frame })?.pace ?? .speed(1)
    }
    
    /// Set the pace of the section that contains this frame.
    func settingPace(_ pace: SpeedChange.Pace, forSectionAt frame: Int) -> [SpeedChange] {
        var changes = self
        if let index = changes.lastIndex(where: { $0.frame <= frame }) {
            changes[index].pace = pace
        } else {
            changes.insert(SpeedChange(frame: 0, pace: pace), at: 0)
        }
        return changes
    }
    
    /// Nil when the rest is skipped
    func playedFrame(from frame: Int) -> Int? {
        if pace(at: frame) != .skip { return frame }
        return first(where: { $0.frame > frame && $0.pace != .skip })?.frame
    }
    
    func splitting(at frame: Int) -> [SpeedChange] {
        guard frame > 0, !contains(where: { $0.frame == frame }) else { return self }
        var changes = self
        changes.append(SpeedChange(frame: frame, pace: pace(at: frame)))
        changes.sort { $0.frame < $1.frame }
        return changes
    }
    
    /// Move a change to a frame, between its neighbors.
    func moving(_ index: Int, to frame: Int, frameCount: Int) -> [SpeedChange] {
        guard indices.contains(index) else { return self }
        let lower = index > 0 ? self[index - 1].frame + 1 : 0
        let upper = Swift.max(lower, index + 1 < count ? self[index + 1].frame - 1 : frameCount - 1)
        var changes = self
        changes[index].frame = Swift.min(Swift.max(frame, lower), upper)
        return changes
    }
    
    /// The source video cut into sections, one per pace, in time.
    func sections(times: [CMTime], duration: CMTime) -> [SpeedSection] {
        var sections: [SpeedSection] = []
        var start = CMTime.zero
        var pace = SpeedChange.Pace.speed(1)
        for change in self where times.indices.contains(change.frame) {
            let time = change.frame == 0 ? .zero : times[change.frame]
            if CMTimeCompare(time, start) > 0 {
                sections.append(SpeedSection(range: CMTimeRange(start: start, end: time), pace: pace))
                start = time
            }
            pace = change.pace
        }
        if CMTimeCompare(duration, start) > 0 {
            sections.append(SpeedSection(range: CMTimeRange(start: start, end: duration), pace: pace))
        }
        return sections
    }
}

extension Array where Element == SpeedSection {
    /// The exported length in seconds. Skipped sections add nothing.
    var outputSeconds: Double {
        reduce(0) { total, section in
            guard case .speed(let speed) = section.pace else { return total }
            return total + section.range.duration.seconds / speed
        }
    }
}

/// The video’s color information, including whether it uses HDR.
struct CropVideoColor: Sendable {
    let primaries: String?
    let transferFunction: String?
    let matrix: String?
    var isHDR: Bool {
        transferFunction == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
        || transferFunction == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
    }
}

/// Audio copied untouched unless speed or container needs re-encoding
enum VideoExporter {
    /// Read the video’s size and rotation so the crop matches what you see.
    static func geometry(for asset: AVAsset) async throws -> (track: AVAssetTrack, bounds: CGRect, transform: CGAffineTransform) {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw failure("This file has no readable video track.")
        }
        let size = try await track.load(.naturalSize)
        let preferredTransform = try await track.load(.preferredTransform)
        let bounds = CGRect(origin: .zero, size: size).applying(preferredTransform).standardized
        let normalizedTransform = preferredTransform.concatenating(CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
        return (track, CGRect(origin: .zero, size: bounds.size), normalizedTransform)
    }
    
    /// Read the video’s color information and check for HDR.
    static func colorInfo(for track: AVAssetTrack) async throws -> CropVideoColor {
        let formats = try await track.load(.formatDescriptions)
        let colors = formats.map { format in
            CropVideoColor(
                primaries: CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) as? String,
                transferFunction: CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String,
                matrix: CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_YCbCrMatrix) as? String)
        }
        return colors.first(where: \.isHDR) ?? colors.first ?? CropVideoColor(primaries: nil, transferFunction: nil, matrix: nil)
    }
    
    /// Export the selected crop with the chosen codec and bitrate.
    static func export(
        source: URL, destination: URL, crop: CGRect, outputSize: CGSize, settings: EncodingSettings, speedSections: [SpeedSection] = [], fill: ImageBackground = ImageBackground(), metadata: [MetadataField: String] = [:], fileSize: @escaping @Sendable (Int64) -> Void = { _ in },
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws {
        let asset = AVURLAsset(url: source)
        let geometry = try await geometry(for: asset)
        guard crop == crop.integral, crop.width >= 2, crop.height >= 2,
              crop.width <= CGFloat(CropMargins.maximumDimension), crop.height <= CGFloat(CropMargins.maximumDimension),
              Int(crop.width).isMultiple(of: 2), Int(crop.height).isMultiple(of: 2)
                else {
            throw failure("Choose even output dimensions between 2 and 16384 pixels.")
        }
        guard outputSize.width >= 2, outputSize.height >= 2,
              outputSize.width <= CGFloat(CropMargins.maximumDimension), outputSize.height <= CGFloat(CropMargins.maximumDimension),
              Int(outputSize.width).isMultiple(of: 2), Int(outputSize.height).isMultiple(of: 2)
        else {
            throw failure("Choose an output size between 2 and 16384 pixels.")
        }
        let color = try await colorInfo(for: geometry.track)
        guard !color.isHDR || settings.codec == .hevc else {
            throw failure("HDR video requires HEVC. Select HEVC to preserve the video's dynamic range.")
        }
        let duration = try await asset.load(.duration)
        
        /// Speed changes and skips are built in a composition. Without them, read the file directly.
        var reading: AVAsset = asset
        var videoTrack = geometry.track
        var audioTracks = try await asset.loadTracks(withMediaType: .audio)
        var outputDuration = duration
        let speeding = speedSections.contains { $0.pace != .speed(1) }
        if speeding {
            let composition = AVMutableComposition()
            guard let compositionVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw failure("Cannot prepare the speed changes.")
            }
            try compositionVideo.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: geometry.track, at: .zero)
            compositionVideo.preferredTransform = try await geometry.track.load(.preferredTransform)
            var compositionAudio: [AVAssetTrack] = []
            for track in audioTracks {
                guard let added = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                let range = try await track.load(.timeRange)
                try added.insertTimeRange(range, of: track, at: range.start)
                compositionAudio.append(added)
            }
            /// Edit from the end, so the sections before keep their times.
            for section in speedSections.reversed() {
                switch section.pace {
                case .skip:
                    composition.removeTimeRange(section.range)
                case .speed(let speed) where speed != 1:
                    composition.scaleTimeRange(section.range, toDuration: CMTimeMultiplyByFloat64(section.range.duration, multiplier: 1 / speed))
                case .speed:
                    break
                }
            }
            guard composition.duration > .zero else { throw failure("Every section is skipped.") }
            reading = composition
            videoTrack = compositionVideo
            audioTracks = compositionAudio
            outputDuration = composition.duration
        }
        
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: outputDuration)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
        /// Crop, then scale the crop to the output size.
        let cropTransform = geometry.transform
            .concatenating(CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
            .concatenating(CGAffineTransform(scaleX: outputSize.width / crop.width, y: outputSize.height / crop.height))
        layer.setTransform(cropTransform, at: .zero)
        instruction.layerInstructions = [layer]
        /// Fill the space around the video with the chosen export color.
        instruction.backgroundColor = NSColor(fill.color).cgColor
        
        let composition = try await AVMutableVideoComposition.videoComposition(withPropertiesOf: asset)
        composition.instructions = [instruction]
        composition.renderSize = outputSize
        /// Fixed frame rate: faster sections drop frames
        if speeding { composition.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid }
        if color.isHDR {
            /// Keep the video in HDR.
            composition.colorPrimaries = color.primaries ?? AVVideoColorPrimaries_ITU_R_2020
            composition.colorTransferFunction = color.transferFunction
            composition.colorYCbCrMatrix = color.matrix ?? AVVideoYCbCrMatrix_ITU_R_2020
        }
        guard settings.isValid else { throw failure("Choose a positive supported video bitrate.") }
        
        /// Store files created during this export in a temporary folder.
        let stagingDirectory = destination.deletingLastPathComponent().appendingPathComponent("GoodFrame-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingDirectory) }
        let temporaryURL = stagingDirectory.appendingPathComponent("Export").appendingPathExtension(settings.container.fileExtension)
        let reader = try AVAssetReader(asset: reading)
        let writer = try AVAssetWriter(outputURL: temporaryURL, fileType: settings.container.fileType)
        /// Measure the file size while exporting.
        let sizeMonitor = Task {
            while !Task.isCancelled {
                /// The encoder may write to another file in this folder before finishing.
                let files = (try? FileManager.default.contentsOfDirectory(at: stagingDirectory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
                let bytes = files.compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }.max() ?? 0
                fileSize(Int64(bytes))
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        defer { sizeMonitor.cancel() }
        writer.shouldOptimizeForNetworkUse = true
        /// The original file's metadata, with the edited fields replaced
        writer.metadata = MediaMetadata.videoItems(try await asset.load(.metadata), replacing: metadata)
        let videoOutput = AVAssetReaderVideoCompositionOutput(
            videoTracks: [videoTrack],
            videoSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: color.isHDR
                ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            ])
        videoOutput.videoComposition = composition
        videoOutput.alwaysCopiesSampleData = false
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: Int(settings.megabitsPerSecond * 1_000_000),
            AVVideoMaxKeyFrameIntervalDurationKey: 2.0,
            AVVideoAllowFrameReorderingKey: true,
        ]
        if color.isHDR {
            /// Use 10-bit HEVC for HDR and regenerate Dolby Vision metadata for the edited video.
            compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel
            compression[kVTCompressionPropertyKey_HDRMetadataInsertionMode as String] = kVTHDRMetadataInsertionMode_Auto
            compression[kVTCompressionPropertyKey_PreserveDynamicHDRMetadata as String] = false
        }
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: settings.codec.avCodec,
            AVVideoWidthKey: Int(outputSize.width),
            AVVideoHeightKey: Int(outputSize.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: composition.colorPrimaries ?? AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: composition.colorTransferFunction ?? AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: composition.colorYCbCrMatrix ?? AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: compression,
        ]
        guard writer.canApply(outputSettings: videoSettings, forMediaType: .video) else {
            throw failure("This codec or encoding configuration is unavailable on this Mac.")
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        /// Retina sizing is QuickTime metadata, kept in MOV only.
        if settings.container == .mov {
            videoInput.metadata = try await displayDensity(from: geometry.track, croppedSize: outputSize)
        }
        guard reader.canAdd(videoOutput), writer.canAdd(videoInput) else {
            throw failure("Cannot configure the video pipeline.")
        }
        reader.add(videoOutput)
        writer.add(videoInput)
        
        /// Copy each original audio track without decoding or recompressing it.
        var audioTransfers: [(output: AVAssetReaderOutput, input: AVAssetWriterInput)] = []
        var copies: [(output: AVAssetReaderTrackOutput, input: AVAssetWriterInput)] = []
        if !speeding {
            for track in audioTracks {
                guard let format = try await track.load(.formatDescriptions).first else {
                    throw failure("Cannot read the original audio format.")
                }
                let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                output.alwaysCopiesSampleData = false
                let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
                input.languageCode = try await track.load(.languageCode)
                input.extendedLanguageTag = try await track.load(.extendedLanguageTag)
                input.metadata = try await track.load(.metadata)
                input.marksOutputTrackAsEnabled = try await track.load(.isEnabled)
                copies.append((output: output, input: input))
            }
        }
        if !speeding, copies.allSatisfy({ reader.canAdd($0.output) && writer.canAdd($0.input) }) {
            for copy in copies {
                reader.add(copy.output)
                writer.add(copy.input)
                audioTransfers.append((output: copy.output, input: copy.input))
            }
        } else if !audioTracks.isEmpty {
            let decoded: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            ]
            let output = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: decoded)
            output.audioTimePitchAlgorithm = .spectral
            let input = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000])
            guard reader.canAdd(output), writer.canAdd(input) else {
                throw failure("Cannot prepare the audio for this export.")
            }
            reader.add(output)
            writer.add(input)
            audioTransfers.append((output: output, input: input))
        }
        guard writer.startWriting() else { throw writer.error ?? failure("Cannot start encoding.") }
        writer.startSession(atSourceTime: .zero)
        guard reader.startReading() else {
            writer.cancelWriting()
            throw reader.error ?? failure("Cannot start decoding.")
        }
        do {
            try Task.checkCancellation()
            /// Process audio and video concurrently.
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    try await transfer(videoOutput, to: videoInput, reader: reader, writer: writer, duration: outputDuration.seconds, progress: progress)
                }
                for audio in audioTransfers {
                    group.addTask { try await transfer(audio.output, to: audio.input, reader: reader, writer: writer) }
                }
                try await group.waitForAll()
            }
            try Task.checkCancellation()
            guard reader.status == .completed else {
                throw reader.error ?? failure("Decoding did not complete.")
            }
            progress(0.99)
            writer.endSession(atSourceTime: outputDuration)
            await writer.finishWriting()
            guard writer.status == .completed else {
                throw writer.error ?? failure("Encoding did not complete.")
            }
        } catch {
            reader.cancelReading()
            writer.cancelWriting()
            throw error
        }
        try Task.checkCancellation()
        /// Make the exported file visible in Finder.
        var visibility = URLResourceValues()
        visibility.isHidden = false
        var visibleTemporaryURL = temporaryURL
        try visibleTemporaryURL.setResourceValues(visibility)
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporaryURL, options: .usingNewMetadataOnly)
        } else {
            try FileManager.default.moveItem(at: temporaryURL, to: destination)
        }
        let completedAttributes = try FileManager.default.attributesOfItem(atPath: destination.path)
        fileSize((completedAttributes[.size] as? NSNumber)?.int64Value ?? 0)
        progress(1)
    }
    
    /// Keep Retina display sizing when the exported video is opened.
    private static func displayDensity(from track: AVAssetTrack, croppedSize: CGSize) async throws -> [AVMetadataItem] {
        for item in try await track.load(.metadata) where item.identifier?.rawValue == "mdta/com.apple.quicktime.pixeldensity" {
            guard let density = try await item.load(.value) as? [String: NSNumber],
                  let widthPixels = density["widthPixels"]?.doubleValue,
                  let heightPixels = density["heightPixels"]?.doubleValue,
                  let widthPoints = density["widthPoints"]?.doubleValue,
                  let heightPoints = density["heightPoints"]?.doubleValue,
                  widthPixels > 0, heightPixels > 0, widthPoints > 0, heightPoints > 0
                    else { continue }
            let updated = AVMutableMetadataItem()
            updated.identifier = item.identifier
            updated.dataType = item.dataType
            updated.value =
            [
                "widthPixels": NSNumber(value: Int(croppedSize.width)),
                "heightPixels": NSNumber(value: Int(croppedSize.height)),
                "widthPoints": NSNumber(value: max(1, Int((croppedSize.width * widthPoints / widthPixels).rounded()))),
                "heightPoints": NSNumber(value: max(1, Int((croppedSize.height * heightPoints / heightPixels).rounded()))),
            ] as NSDictionary
            return [updated]
        }
        return []
    }
    
    /// Write video frames or original audio samples to the file. Allow cancellation while waiting.
    private static func transfer(
        _ output: AVAssetReaderOutput, to input: AVAssetWriterInput, reader: AVAssetReader, writer: AVAssetWriter, duration: Double = 0,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        var reportedProgress = 0.0
        while true {
            try Task.checkCancellation()
            guard reader.status != .failed, reader.status != .cancelled else {
                throw reader.error ?? failure("Reading was interrupted.")
            }
            guard writer.status == .writing else {
                throw writer.error ?? failure("Encoding was interrupted.")
            }
            guard input.isReadyForMoreMediaData else {
                try await Task.sleep(for: .milliseconds(2))
                continue
            }
            guard let sample = output.copyNextSampleBuffer() else {
                input.markAsFinished()
                return
            }
            guard input.append(sample) else {
                throw writer.error ?? failure("Cannot append an encoded sample.")
            }
            /// Update progress in one-percent steps. Leave the last percent for finishing the file.
            if let progress, duration > 0 {
                let timestamp = sample.presentationTimeStamp.seconds
                let fraction = timestamp.isFinite ? min(0.99, max(0, timestamp / duration)) : 0
                if fraction - reportedProgress >= 0.01 {
                    reportedProgress = fraction
                    progress(fraction)
                }
            }
        }
    }
    
    private static func failure(_ message: String) -> NSError {
        NSError(domain: "GoodFrame", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
