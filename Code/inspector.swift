/**
 
 # Inspector
 
 Written by GPT 6.1 Sol, GPT 6 Astra, and Opus 5.5.
 
 Achraf Kassioui
 Created 20 Oct 2026
 Updated 11 Dec 2026
 
 */
@preconcurrency import AVFoundation
import AppKit
import Observation
import SwiftUI

/// Export progress, file size, and status message.
@MainActor @Observable
final class CropExportState {
    
    var indeterminate = false
    var progress: Double?
    var operation: UUID?
    var bytes: Int64 = 0
    var message: LocalizedStringKey?
    
}

/// The inspector with video information, crop fields, encoding options, and canvas color.
struct InspectorView: View {
    @Bindable var history: EditHistory
    let imageSource: ImageSource?
    let sourceSize: CGSize
    let sourceMbps: Double
    let sourceFPS: Double
    let sourceBytes: Int64
    let sourceIsHDR: Bool
    let duration: Double
    let videoHasTransparency: Bool
    let loaded: Bool
    let busy: Bool
    @Binding var canvasColor: Color
    let playback: PlaybackState?
    let exportState: CropExportState
    let canExport: Bool
    let export: () -> Void
    let cancel: () -> Void
    private var crop: CropMargins { history.crop }
    private var cropBinding: Binding<CropMargins> { $history.crop }
    private var outputWidth: Int { Int(sourceSize.width) - crop.left - crop.right }
    private var outputHeight: Int { Int(sourceSize.height) - crop.top - crop.bottom }
    private var originalBitrate: Double { sourceMbps.isFinite && sourceMbps > 0 ? sourceMbps : 2.5 }
    private var exportSize: CGSize { history.outputSize(for: CGSize(width: outputWidth, height: outputHeight)) }
    
    /// Arrange the inspector controls in sections.
    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let imageSource {
                        CropInspectorSection("Original") {
                            CropOriginalRow("Format", value: imageSource.formatName)
                            CropOriginalRow("Resolution", value: "\(Int(sourceSize.width)) × \(Int(sourceSize.height))")
                                .help("Pixels")
                            CropOriginalRow("Size", value: sourceBytes.formatted(.byteCount(style: .file).locale(CropFormatting.locale)))
                            if let profile = imageSource.colorProfileName {
                                CropOriginalRow("Color profile", value: profile)
                            }
                        }
                    } else {
                        CropOriginalSection(
                            size: sourceSize, bitrate: sourceMbps, frameRate: sourceFPS,
                            duration: duration, bytes: sourceBytes, loaded: loaded, isHDR: sourceIsHDR)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center) {
                            Text("Crop")
                                .font(.headline)
                            Spacer()
                            Text(!loaded ? "— × —" : "\(outputWidth) × \(outputHeight) px")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                            CropResetButton("Reset Crop") { cropBinding.wrappedValue = .fullImage(sourceSize, multiple: history.pixelStep) }
                        }
                        /// Place the margin fields around the width and height fields.
                        VStack(spacing: 8) {
                            marginField("Top", edge: .top)
                                .frame(width: 132)
                            HStack(spacing: 8) {
                                marginField("Left", edge: .left)
                                VStack(alignment: .leading, spacing: 8) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("Width")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        dimensionField("Width", horizontal: true)
                                    }
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("Height")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        dimensionField("Height", horizontal: false)
                                    }
                                }
                                .padding(8)
                                .frame(width: 132)
                                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 8)
                                        .strokeBorder(.separator, lineWidth: 1)
                                }
                                marginField("Right", edge: .right)
                            }
                            marginField("Bottom", edge: .bottom)
                                .frame(width: 132)
                        }
                    }
                    .disabled(!loaded || busy)
                    if let imageSource {
                        ImageEncodingSection(
                            history: history, hasTransparency: imageSource.hasTransparency || crop.addsPadding,
                            cropSize: CGSize(width: outputWidth, height: outputHeight), loaded: loaded)
                            .disabled(busy)
                    } else {
                        CropEncodingSection(
                            history: history, originalBitrate: originalBitrate, sourceMbps: sourceMbps,
                            loaded: loaded, busy: busy, isHDR: sourceIsHDR, hasTransparency: videoHasTransparency || crop.addsPadding,
                            cropSize: CGSize(width: outputWidth, height: outputHeight))
                        if let playback, !history.exportsFrame {
                            SpeedInspectorSection(history: history, playback: playback, duration: duration)
                                .disabled(busy)
                        }
                    }
                    CropCanvasSection(color: $canvasColor)
                }
                .controlSize(.small)
                .padding(16)
            }
            Divider()
                .opacity(0.45)
            CropExportFooter(
                state: exportState, canExport: canExport, loaded: loaded,
                outputWidth: Int(exportSize.width), outputHeight: Int(exportSize.height),
                encodingName: imageSource == nil ? history.exportFormat.rawValue : history.imageEncoding.format.rawValue,
                exportTitle: imageSource != nil ? "Export Image" : (history.exportsFrame ? "Export Current Frame" : "Export Video"),
                export: export, cancel: cancel)
        }
    }
    
    /// A crop margin field and its stepper.
    private func marginField(_ title: String, edge: CropMargins.Edge) -> some View {
        let value = Binding<Int>(
            get: { -crop[edge] },
            set: { requested in
                var updated = crop
                updated.set(edge, to: CropMargins.inset(for: requested), in: sourceSize, multiple: history.pixelStep)
                cropBinding.wrappedValue = updated
            })
        
        return VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 4) {
                CropNumberField(value: value, label: title, history: history, showsPlaceholder: !loaded)
                    .frame(height: 22)
                pixelStepper(value, title: title)
            }
        }
        .frame(maxWidth: .infinity)
    }
    
    /// A crop width or height field and its stepper.
    private func dimensionField(_ title: String, horizontal: Bool) -> some View {
        let value = Binding<Int>(
            get: { horizontal ? outputWidth : outputHeight },
            set: { requested in
                history.resizeCrop(
                    width: horizontal ? requested : outputWidth,
                    height: horizontal ? outputHeight : requested, in: sourceSize)
            })
        
        return HStack(spacing: 4) {
            CropDimensionField(
                value: value, maximum: CropMargins.maximumDimension, label: title, history: history, showsPlaceholder: !loaded
            )
            .frame(height: 22)
            pixelStepper(value, title: title)
        }
    }
    
    /// Apply any typed value before increasing or decreasing it.
    private func pixelStepper(_ value: Binding<Int>, title: String) -> some View {
        Stepper(
            title,
            onIncrement: {
                NSApp.keyWindow?.makeFirstResponder(nil)
                value.wrappedValue += history.pixelStep
            },
            onDecrement: {
                NSApp.keyWindow?.makeFirstResponder(nil)
                value.wrappedValue -= history.pixelStep
            }
        )
        .labelsHidden()
        .fixedSize()
        /// Tab moves between fields. Arrow keys adjust the focused number.
        .focusable(false)
        .help("Pixels")
    }
    
}

/// Information about the opened video.
struct CropOriginalSection: View {
    let size: CGSize
    let bitrate: Double
    let frameRate: Double
    let duration: Double
    let bytes: Int64
    let loaded: Bool
    let isHDR: Bool
    
    var body: some View {
        CropInspectorSection("Original") {
            CropOriginalRow("Dynamic range", value: loaded ? (isHDR ? "HDR" : "SDR") : "—")
            CropOriginalRow("Resolution", value: loaded ? "\(Int(size.width)) × \(Int(size.height))" : "— × —")
            CropOriginalRow("Bitrate", value: loaded ? "\(bitrate.formatted(.number.precision(.fractionLength(2)).locale(CropFormatting.locale))) Mbps" : "—")
            CropOriginalRow(
                "Frame rate", value: loaded ? "\(frameRate.formatted(.number.precision(.fractionLength(0)).locale(CropFormatting.locale))) fps" : "—")
            CropOriginalRow("Duration", value: loaded ? "\(duration.formatted(.number.precision(.fractionLength(2)).locale(CropFormatting.locale))) s" : "—")
            CropOriginalRow("Size", value: loaded ? bytes.formatted(.byteCount(style: .file).locale(CropFormatting.locale)) : "—")
        }
    }
}

/// A row with a label on the left and a value on the right.
struct CropOriginalRow: View {
    let title: LocalizedStringKey
    let value: String
    init(_ title: LocalizedStringKey, value: String) {
        self.title = title
        self.value = value
    }
    
    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}

/// A section title and its controls.
struct CropInspectorSection<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content
    
    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Choose a video export or a single-frame image export.
struct CropEncodingSection: View {
    @Bindable var history: EditHistory
    let originalBitrate: Double
    let sourceMbps: Double
    let loaded: Bool
    let busy: Bool
    let isHDR: Bool
    let hasTransparency: Bool
    let cropSize: CGSize
    
    var body: some View {
        CropInspectorSection("Encoding") {
            HStack {
                Text("Format")
                Spacer()
                CropFormatPicker(selection: $history.exportFormat, isHDR: isHDR)
                    .fixedSize()
            }
            if !history.exportsFrame {
                HStack {
                    Text("Container")
                    Spacer()
                    Picker("Container", selection: $history.container) {
                        ForEach(VideoContainer.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .help("MP4 plays everywhere on the web. MOV keeps Apple metadata such as Retina sizing.")
                }
            }
            OutputSizeRow(history: history, cropSize: cropSize, loaded: loaded)
            if history.exportsFrame {
                ImageQualityControls(history: history, hasTransparency: hasTransparency)
            } else {
                HStack {
                    Text("Bitrate")
                    Spacer()
                    Text(loaded ? "\(history.bitrate.formatted(.number.precision(.fractionLength(2)).locale(CropFormatting.locale))) Mbps" : "—")
                        .monospacedDigit()
                    CropResetButton("Match Original Bitrate") { history.bitrate = originalBitrate }
                }
                Slider(
                    value: $history.bitrate, in: EncodingSettings.bitrateRange(for: sourceMbps), step: 0.5,
                    onEditingChanged: { if $0 { history.begin() } else { history.end() } }
                )
                .accessibilityLabel("Video bitrate in Mbps")
                .help("Higher bitrate preserves more detail and produces larger files.")
                if hasTransparency { ExportFillControls(history: history) }
            }
        }
        .disabled(!loaded || busy)
    }
}

/// Output size. Keeps the crop's proportions
struct OutputSizeRow: View {
    let history: EditHistory
    let cropSize: CGSize
    let loaded: Bool
    private var outputSize: CGSize { history.outputSize(for: cropSize) }
    
    var body: some View {
        HStack(spacing: 6) {
            Text("Output Size")
            Spacer()
            CropDimensionField(value: outputSide(horizontal: true), maximum: CropMargins.maximumDimension, label: "Output width", history: history, showsPlaceholder: !loaded)
                .frame(width: 64, height: 22)
            Text("×")
                .foregroundStyle(.secondary)
            CropDimensionField(value: outputSide(horizontal: false), maximum: CropMargins.maximumDimension, label: "Output height", history: history, showsPlaceholder: !loaded)
                .frame(width: 64, height: 22)
            CropResetButton("Match Crop Size") { history.outputWidth = nil }
        }
        .help("Output size in pixels")
    }
    
    private func outputSide(horizontal: Bool) -> Binding<Int> {
        Binding(
            get: { Int(horizontal ? outputSize.width : outputSize.height) },
            set: { requested in
                guard cropSize.width > 0, cropSize.height > 0 else { return }
                let step = history.pixelStep
                let width = horizontal ? requested : Int((Double(requested) * cropSize.width / cropSize.height / Double(step)).rounded()) * step
                history.outputWidth = width == Int(cropSize.width) ? nil : max(step, width)
            })
    }
}

/// The speed of the selected keyframe's section, or of the section under the playhead. Keyframes are edited on the timeline.
struct SpeedInspectorSection: View {
    @Bindable var history: EditHistory
    let playback: PlaybackState
    let duration: Double
    
    private var target: EditHistory.SpeedTarget { history.speedTarget }
    private var speeds: [SpeedChange] { history.speeds }
    private var outputSeconds: Double {
        speeds.sections(times: playback.frames.times, duration: CMTime(seconds: duration, preferredTimescale: 600)).outputSeconds
    }
    /// Frames from 1
    private var section: (first: Int, last: Int) {
        (target.first + 1, max(target.first + 1, target.next ?? playback.frameCount))
    }
    private var summary: String {
        guard speeds.contains(where: { $0.pace != .speed(1) }) else { return "1×" }
        return "\(duration.formatted(CropFormatting.seconds)) → \(outputSeconds.formatted(CropFormatting.seconds)) s"
    }
    
    /// Keeps its height with or without changes
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                Text("Speed")
                    .font(.headline)
                Spacer()
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .help("Length before and after the speed changes")
                CropResetButton("Remove All Speed Changes") { history.speeds = [] }
                    .help("Remove all speed changes")
                    .opacity(speeds.isEmpty ? 0 : 1)
                    .disabled(speeds.isEmpty)
            }
            /// The menu changes the selected keyframe's section, or the one under the playhead. The label says which.
            HStack(spacing: 8) {
                Text("Frames \(section.first)–\(section.last)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .help(history.selectedSpeedIndex == nil ? "The section under the playhead" : "The selected keyframe's section")
                Spacer()
                Button("Split at Current Frame", systemImage: "scissors") { history.splitSpeed(at: playback.selectedFrame) }
                    .labelStyle(.iconOnly)
                    .disabled(!target.canSplit)
                    .help("Split at current frame")
                Picker("Section speed", selection: $history.targetPace) {
                    Self.paceOptions
                }
                .labelsHidden()
                .fixedSize()
                .help("Speed of this section")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    
    /// Shared by the inspector and the Speed menu
    @ViewBuilder static var paceOptions: some View {
        ForEach(SpeedChange.steps, id: \.self) { Text(label(.speed($0))).tag(SpeedChange.Pace.speed($0)) }
        Divider()
        Text(label(.skip)).tag(SpeedChange.Pace.skip)
    }
    
    static func label(_ pace: SpeedChange.Pace) -> String {
        switch pace {
        case .speed(let speed): "\(speed.formatted(.number.precision(.fractionLength(0...1)).locale(CropFormatting.locale)))×"
        case .skip: String(localized: "Skip")
        }
    }
}

/// H.264 is disabled for HDR. PNG and JPEG export the current frame.
struct CropFormatPicker: NSViewRepresentable {
    @Binding var selection: ExportFormat
    let isHDR: Bool
    
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    
    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(
            labels: ExportFormat.allCases.map(\.rawValue), trackingMode: .selectOne,
            target: context.coordinator, action: #selector(Coordinator.selectFormat(_:)))
        control.controlSize = .small
        control.setAccessibilityLabel(String(localized: "Export format"))
        return control
    }
    
    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.parent = self
        control.isEnabled = context.environment.isEnabled
        control.setEnabled(!isHDR, forSegment: 0)
        control.selectedSegment = ExportFormat.allCases.firstIndex(of: selection) ?? 1
        control.setToolTip(String(localized: "H.264 supports SDR video"), forSegment: 0)
        control.setToolTip(String(localized: "HEVC supports SDR and HDR video"), forSegment: 1)
        control.setToolTip(String(localized: "Export the current frame as PNG"), forSegment: 2)
        control.setToolTip(String(localized: "Export the current frame as JPEG"), forSegment: 3)
    }
    
    final class Coordinator: NSObject {
        var parent: CropFormatPicker
        
        init(_ parent: CropFormatPicker) { self.parent = parent }
        
        @objc func selectFormat(_ sender: NSSegmentedControl) {
            guard ExportFormat.allCases.indices.contains(sender.selectedSegment) else { return }
            let selected = ExportFormat.allCases[sender.selectedSegment]
            guard !parent.isHDR || selected != .h264 else { return }
            parent.selection = selected
        }
    }
}

/// Canvas background color.
struct CropCanvasSection: View {
    @Binding var color: Color
    
    var body: some View {
        CropInspectorSection("Canvas") {
            HStack {
                Text("Background")
                Spacer()
                ColorPicker("Background", selection: $color, supportsOpacity: false)
                    .labelsHidden()
                    .help("Canvas background")
                CropResetButton("Reset Background") { color = Color(nsColor: CropAppearance.canvas) }
            }
        }
    }
}

/// A reset icon button.
struct CropResetButton: View {
    let title: LocalizedStringKey
    let action: () -> Void
    
    init(_ title: LocalizedStringKey, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }
    
    var body: some View {
        Button(action: action) { Label(title, systemImage: "arrow.counterclockwise") }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .frame(width: 24, height: 24)
            .help("Reset")
    }
}

/// The export button, progress bar, status message, Cancel button, and help button.
struct CropExportFooter: View {
    let state: CropExportState
    let canExport: Bool
    let loaded: Bool
    let outputWidth: Int
    let outputHeight: Int
    let encodingName: String
    let exportTitle: LocalizedStringKey
    let export: () -> Void
    let cancel: () -> Void
    @State private var showHelp = false
    
    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Button(action: export) {
                    Text(exportTitle)
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .foregroundStyle(canExport ? Color.white : Color.secondary)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(canExport ? CropAppearance.exportAccent : Color(nsColor: .controlColor))
                .disabled(!canExport)
                .help("Export the crop (⇧⌘E)")
                .opacity(state.progress == nil ? 1 : 0)
                .allowsHitTesting(state.progress == nil)
                .accessibilityHidden(state.progress != nil)
                if let progress = state.progress {
                    /// Show progress and file size in the space occupied by the export button.
                    VStack(spacing: 3) {
                        HStack {
                            Text(state.indeterminate ? "Exporting…" : (progress >= 0.99 ? "Finalizing…" : "Exporting \(progress, format: .percent.precision(.fractionLength(0)).rounded(rule: .down))"))
                            Spacer(minLength: 4)
                            Text(state.bytes, format: .byteCount(style: .file).locale(CropFormatting.locale))
                        }
                        .font(.caption)
                        .monospacedDigit()
                        if state.indeterminate {
                            ProgressView()
                                .progressViewStyle(.linear)
                                .tint(CropAppearance.exportAccent)
                                .accessibilityLabel("Export progress")
                        } else {
                            ProgressView(value: min(max(progress, 0), 1), total: 1)
                                .progressViewStyle(.linear)
                                .tint(CropAppearance.exportAccent)
                                .accessibilityLabel("Export progress")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 34)
            HStack(spacing: 8) {
                if let message = state.message {
                    Text(message)
                        .lineLimit(1)
                } else if loaded {
                    Text("\(outputWidth) × \(outputHeight) px · \(encodingName)")
                        .lineLimit(1)
                } else {
                    Text("Ready")
                }
                Spacer(minLength: 0)
                if state.progress != nil {
                    Button("Cancel", action: cancel)
                        .help("Cancel export")
                }
                Button("Canvas Help", systemImage: "questionmark.circle") { showHelp.toggle() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Canvas shortcuts")
                    .popover(isPresented: $showHelp) {
                        Text(
                            """
                            Pan: hold H and drag, or use the middle or right mouse button.
                            Zoom: CMD-Scroll.
                            Fit: double-click.
                            Keep crop ratio: Shift-drag a corner.
                            """
                        )
                        .font(.callout)
                        .padding(16)
                    }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .controlSize(.small)
            .frame(height: 24)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(height: 90)
    }
}

/// Glass styling for the welcome button, floating timeline, and crop fields.
extension View {
    /// Use a glass welcome button when macOS supports it.
    @ViewBuilder
    func welcomeButtonStyle() -> some View {
        if #available(macOS 26.0, *) {
            buttonStyle(.glass)
        } else {
            buttonStyle(.bordered)
        }
    }
    
    @ViewBuilder
    func cropPanel() -> some View {
        if #available(macOS 26.0, *) {
            padding(12)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12))
        } else {
            padding(12)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}
