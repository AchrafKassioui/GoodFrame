/**
 
 # Main View
 
 Written by GPT 6.1 Sol, GPT 6 Astra, and Opus 5.5.
 
 Achraf Kassioui
 Created 20 Oct 2026
 Updated 16 Dec 2026
 
 */
@preconcurrency import AVFoundation
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct EditorView: View {
    let windowIdentity: UUID
    init(windowIdentity: UUID = UUID()) { self.windowIdentity = windowIdentity }
    @State private var source: SourceFile?
    /// The .goodframe file this edit was opened from or saved to
    @State private var goodFrameFile: URL?
    @State private var savedEdit = CropEdit()
    @State private var saveError: String?
    @State private var pastedMediaFile: PastedMediaFile?
    @Environment(\.openWindow) private var openWindow
    @State private var player: AVPlayer?
    @State private var playback = PlaybackState()
    @State private var imageSource: ImageSource?
    @State private var sourceSize = CGSize.zero
    @State private var sourceMbps = 0.0
    @State private var sourceFPS = 0.0
    @State private var sourceBytes: Int64 = 0
    @State private var sourceMetadata = MediaMetadata()
    @State private var sourceIsHDR = false
    @State private var videoHasTransparency = false
    @State private var previewOnly = false
    @State private var dropTargeted = false
    @State private var showInspector = true
    @State private var playbackHeight: CGFloat = 48
    private let inspectorWidth: CGFloat = 320
    @State private var canvasColor = Color(nsColor: CropAppearance.canvas)
    @State private var history = EditHistory()
    @State private var cameraRequest = 0
    @State private var centerCameraOnRequest = true
    private var crop: CropMargins { history.crop }
    private var settings: EncodingSettings { history.encoding }
    
    private var cropBinding: Binding<CropMargins> { $history.crop }
    @State private var zoom = 1.0
    @State private var fit = true
    @State private var duration = 0.0
    @State private var busy = false
    @State private var exportState = CropExportState()
    @State private var openError: String?
    @State private var exportTask: Task<Void, Never>?
    @State private var exportError: String?
    
    private var loaded: Bool { source != nil }
    private var unsaved: Bool { loaded && history.value != savedEdit }
    /// An empty editor can receive a Finder file. Occupied editors let SwiftUI open another scene.
    private var incomingFileEvents: Set<String> { !loaded && !busy ? ["*"] : [] }
    private var isImage: Bool { imageSource != nil }
    private var outputWidth: Int { Int(sourceSize.width) - crop.left - crop.right }
    private var outputHeight: Int { Int(sourceSize.height) - crop.top - crop.bottom }
    private var validCrop: Bool {
        let minimum = history.pixelStep
        return outputWidth >= minimum && outputHeight >= minimum
        && outputWidth <= CropMargins.maximumDimension && outputHeight <= CropMargins.maximumDimension
        && (isImage || (outputWidth.isMultiple(of: 2) && outputHeight.isMultiple(of: 2)))
    }
    
    /// The image or video canvas, inspector, and video timeline.
    var body: some View {
        GeometryReader { geometry in
            let layout = CropWorkspaceLayout(size: geometry.size, playbackHeight: player == nil ? 0 : playbackHeight)
            
            ZStack(alignment: .topTrailing) {
                (loaded ? canvasColor : Color(nsColor: .windowBackgroundColor))
                CropCanvas(
                    player: player, image: imageSource?.image, sourceSize: sourceSize, crop: cropBinding, zoom: $zoom, fit: $fit,
                    previewOnly: previewOnly, cameraRequest: cameraRequest, centerCameraOnRequest: centerCameraOnRequest, framingInsets: player == nil ? NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20) : layout.framingInsets,
                    history: history, playback: !busy && !isImage ? playback : nil, windowIdentity: windowIdentity, canvasColor: loaded ? NSColor(canvasColor) : .windowBackgroundColor, exportFill: (isImage || history.exportsFrame) && history.imageEncoding.format == .png && history.imageEncoding.background.transparent ? nil : NSColor(history.imageEncoding.background.color), onFit: requestFit,
                    onExitPreview: { previewOnly = false }
                )
                .frame(width: geometry.size.width, height: geometry.size.height)
                .disabled(busy)
                if !loaded {
                    EmptyCanvasView(open: openMedia, sample: loadSample)
                        .disabled(busy)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                }
                if player != nil {
                    PlaybackControls(playback: playback, history: history)
                        .disabled(busy)
                        .cropPanel()
                        .frame(width: layout.playbackWidth)
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.height
                        } action: {
                            playbackHeight = $0
                        }
                        .position(layout.playbackCenter)
                }
            }
        }
        .inspector(isPresented: Binding(get: { loaded && showInspector }, set: { showInspector = $0 })) {
            InspectorView(
                history: history, imageSource: imageSource, sourceSize: sourceSize, sourceMbps: sourceMbps,
                sourceFPS: sourceFPS, sourceBytes: sourceBytes, sourceMetadata: sourceMetadata, sourceIsHDR: sourceIsHDR, duration: duration, videoHasTransparency: videoHasTransparency,
                loaded: loaded, busy: busy, playback: player == nil ? nil : playback,
                exportState: exportState, canExport: canExport, export: exportMedia,
                cancel: { exportTask?.cancel() }
            )
            .inspectorColumnWidth(inspectorWidth)
        }
        .overlay {
            if dropTargeted {
                DropHighlightView()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .environment(\.locale, CropFormatting.locale)
        /// Get the product name from project settings and display in title bar
        .navigationTitle(goodFrameFile?.deletingPathExtension().lastPathComponent ?? source?.url.lastPathComponent ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? ""))
        .background {
            EditorToolbar(
                zoom: $zoom, fit: $fit, canvasColor: $canvasColor, loaded: loaded, busy: busy, edited: unsaved,
                canUndo: history.canUndo, canRedo: history.canRedo, previewOnly: previewOnly,
                open: openMedia, undo: undoEdit, redo: redoEdit,
                preview: { previewOnly.toggle() }, inspector: toggleInspector,
                step: requestZoomStep, actualSize: requestActualSize, fitVideo: requestFit, resetCanvas: resetCanvasColor)
            .frame(width: 0, height: 0)
            EditorPaste(enabled: !loaded && !busy, paste: pasteMedia)
                .frame(width: 0, height: 0)
        }
        .focusedSceneValue(\.cropHistory, history)
        .focusedSceneValue(\.cropPlayback, loaded && !isImage && !busy ? playback : nil)
        .focusedSceneValue(\.cropWindowActions, windowActions)
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $dropTargeted, perform: receiveMedia)
        /// Open files sent by Finder, including drops onto the app icon.
        .onOpenURL { url in
            if url.isFileURL { loadMedia(url) }
        }
        /// SwiftUI reuses an empty editor or opens a new one according to the Mac's tab preference.
        .handlesExternalEvents(preferring: incomingFileEvents, allowing: incomingFileEvents)
        .onExitCommand { previewOnly = false }
        .onChange(of: history.exportsFrame) {
            if history.exportsFrame { playback.pause() }
        }
        .alert("Could Not Open File", isPresented: isShown($openError)) {
            Button("OK", role: .cancel) { openError = nil }
        } message: {
            Text(openError ?? "")
        }
        .alert("Could Not Save File", isPresented: isShown($saveError)) {
            Button("OK", role: .cancel) { saveError = nil }
        } message: {
            Text(saveError ?? "")
        }
        .alert("Could Not Export File", isPresented: isShown($exportError)) {
            Button("OK", role: .cancel) { exportError = nil }
        } message: {
            Text(exportError ?? "")
        }
        /// Ask before closing a window that is exporting, or has unsaved changes.
        .dismissalConfirmationDialog(closeTitle, shouldPresent: busy || unsaved) {
            closeActions
        } message: {
            Text(closeMessage)
        }
        .onAppear {
            _ = ExportTemporaryStorage.shared
            CropWindowRegistry.shared.openNewWindow = { [openWindow] in openWindow(id: "cropper", value: UUID()) }
        }
        .onChange(of: exportTask != nil) { CropWindowRegistry.shared.setExporting(exportTask != nil, window: windowIdentity) }
        .onDisappear {
            playback.pause()
            exportTask?.cancel()
            CropWindowRegistry.shared.setExporting(false, window: windowIdentity)
        }
    }
    
    /// An alert shows while its message is set
    private func isShown(_ message: Binding<String?>) -> Binding<Bool> {
        Binding(get: { message.wrappedValue != nil }, set: { if !$0 { message.wrappedValue = nil } })
    }
    
    private var closeTitle: LocalizedStringKey { busy ? "Cancel Export and Close?" : "Save Changes?" }
    private var closeMessage: LocalizedStringKey {
        busy ? "The unfinished export will be discarded." : "Saves your edits with a copy of the original."
    }
    
    @ViewBuilder private var closeActions: some View {
        if busy {
            Button("Keep Exporting", role: .cancel) { }
            Button("Cancel Export and Close", role: .destructive) {
                exportTask?.cancel()
            }
        } else {
            Button("Save") { saveEdit() }
            Button("Don't Save", role: .destructive) { }
            Button("Cancel", role: .cancel) { }
        }
    }
    
    /// Show or hide the inspector with an animation.
    private func toggleInspector() { withAnimation { showInspector.toggle() } }
    
    private func undoEdit() { CropUndoRouting.perform(history, redo: false) }
    private func redoEdit() { CropUndoRouting.perform(history, redo: true) }
    
    private var canExport: Bool {
        loaded && validCrop && !busy && (isImage || (history.exportsFrame
                                                     ? playback.frameCount > 0
                                                     : settings.isValid && (!sourceIsHDR || settings.codec == .hevc)))
    }
    private var originalBitrate: Double { sourceMbps.isFinite && sourceMbps > 0 ? sourceMbps : 2.5 }
    private func requestFit() {
        fit = true
        centerCameraOnRequest = true
        cameraRequest += 1
    }
    private func requestActualSize() {
        zoom = 1
        fit = false
        centerCameraOnRequest = true
        cameraRequest += 1
    }
    
    /// Animate one zoom step while keeping the current part of the video in view.
    private func requestZoomStep(increasing: Bool) {
        zoom = CropZoomStops.next(from: zoom, increasing: increasing)
        fit = false
        centerCameraOnRequest = false
        cameraRequest += 1
    }
    
    /// Connect menu commands to this window.
    private var windowActions: CropWindowActions {
        CropWindowActions(
            open: openMedia, close: { handleUnsavedChanges(then: closeMedia) }, save: { saveEdit() }, export: exportMedia, fit: requestFit, actualSize: requestActualSize,
            zoomIn: { requestZoomStep(increasing: true) }, zoomOut: { requestZoomStep(increasing: false) },
            preview: { previewOnly.toggle() }, inspector: toggleInspector,
            resetCrop: { cropBinding.wrappedValue = .fullImage(sourceSize, multiple: history.pixelStep) },
            resetCanvas: resetCanvasColor, canResetCanvas: loaded && !busy && canvasColor != Color(nsColor: CropAppearance.canvas),
            matchBitrate: { history.bitrate = originalBitrate },
            canOpen: !busy, canSave: loaded && !busy, savesInPlace: goodFrameFile != nil, canExport: canExport, canEdit: loaded && !busy, canMatchBitrate: loaded && !isImage && !history.exportsFrame && !busy,
            isImage: isImage, isHDR: sourceIsHDR, bitrateRange: EncodingSettings.bitrateRange(for: sourceMbps),
            previewing: previewOnly, inspecting: showInspector)
    }
    
    private func resetCanvasColor() { canvasColor = Color(nsColor: CropAppearance.canvas) }
    
    /// Open an image or video dropped onto the window.
    private func receiveMedia(_ providers: [NSItemProvider]) -> Bool {
        guard !busy, let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else { return false }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
            let url: URL?
            if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) } else { url = item as? URL }
            Task { @MainActor in
                guard !busy else { return }
                if let url, url.isFileURL { loadMedia(url) } else { openError = error?.localizedDescription ?? "Drop a local image or video file." }
            }
        }
        return true
    }
    
    /// Open clipboard media only when this editor is empty.
    private func pasteMedia() {
        guard !loaded && !busy else { return }
        do {
            guard let media = try MediaClipboard.read(.general) else { return }
            loadMedia(media.url, pastedFile: media.file)
        } catch {
            openError = error.localizedDescription
        }
    }
    
    /// Choose an image or video to crop.
    private func openMedia() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .video, GoodFrameFile.type] + ImageSource.supportedTypes
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let selectedURL = panel.url else { return }
        loadMedia(selectedURL)
    }
    
    /// Open the sample video included with the app.
    private func loadSample() {
        guard let sampleURL = Bundle.main.url(forResource: "Good Frame Sample", withExtension: "mov") else {
            openError = String(localized: "The sample video is missing.")
            return
        }
        loadMedia(sampleURL)
    }
    
    /// Close the file and return to the empty screen.
    private func closeMedia() {
        guard !busy else { return }
        NSApp.keyWindow?.makeFirstResponder(nil)
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        playback.disconnect()
        player = nil
        imageSource = nil
        source = nil
        goodFrameFile = nil
        pastedMediaFile?.remove()
        pastedMediaFile = nil
        sourceSize = .zero
        sourceMbps = 0
        sourceFPS = 0
        sourceBytes = 0
        sourceMetadata = MediaMetadata()
        sourceIsHDR = false
        videoHasTransparency = false
        duration = 0
        previewOnly = false
        zoom = 1
        fit = true
        history.reset(CropEdit())
        savedEdit = history.value
        exportState.message = nil
    }
    
    /// Unsaved changes are saved or discarded first, or the new file isn't opened
    private func loadMedia(_ selectedURL: URL, pastedFile: PastedMediaFile? = nil) {
        handleUnsavedChanges { openFile(selectedURL, pastedFile: pastedFile) }
    }
    
    /// Asks before unsaved changes are replaced or closed
    private func handleUnsavedChanges(then action: @escaping () -> Void) {
        guard unsaved else { return action() }
        let alert = NSAlert()
        alert.messageText = String(localized: "Save Changes?")
        alert.informativeText = String(localized: "Saves your edits with a copy of the original.")
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Don't Save")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: saveEdit(then: action)
        case .alertSecondButtonReturn: action()
        default: break
        }
    }
    
    /// Open the file, read its size, and show the inspector.
    private func openFile(_ selectedURL: URL, pastedFile: PastedMediaFile?) {
        exportState.progress = nil
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                /// A .goodframe file opens the media inside it, with its saved edit
                let file = GoodFrameFile.isGoodFrameFile(selectedURL) ? try GoodFrameFile.read(selectedURL) : nil
                let mediaURL = file?.media ?? selectedURL
                let contentType = try mediaURL.resourceValues(forKeys: [.contentTypeKey]).contentType
                if contentType?.conforms(to: .image) == true {
                    let source = try await Task.detached(priority: .userInitiated) { try ImageSource.load(mediaURL) }.value
                    player?.pause()
                    player?.replaceCurrentItem(with: nil)
                    playback.disconnect()
                    player = nil
                    imageSource = source
                    self.source = try SourceFile(url: mediaURL)
                    if pastedMediaFile?.url != mediaURL {
                        pastedMediaFile?.remove()
                        pastedMediaFile = pastedFile
                    }
                    showInspector = true
                    sourceSize = CGSize(width: source.image.width, height: source.image.height)
                    sourceBytes = source.bytes
                    sourceMetadata = MediaMetadata(imageProperties: source.properties)
                    sourceMbps = 0
                    sourceFPS = 0
                    sourceIsHDR = false
                    self.duration = 0
                    history.pixelStep = 1
                    history.reset(file?.edit ?? CropEdit(crop: .fullImage(sourceSize, multiple: 1), imageEncoding: ImageEncodingSettings(format: source.type == .jpeg ? .jpeg : .png)))
                    goodFrameFile = file == nil ? nil : selectedURL
                    savedEdit = history.value
                    fit = true
                    cameraRequest += 1
                    previewOnly = false
                    exportState.message = nil
                    return
                }
                let asset = AVURLAsset(url: mediaURL)
                let geometry = try await VideoExporter.geometry(for: asset)
                let duration = try await asset.load(.duration).seconds
                let frameRate = try await geometry.track.load(.nominalFrameRate)
                let dataRate = try await geometry.track.load(.estimatedDataRate)
                let fileSize = try mediaURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                let color = try await VideoExporter.colorInfo(for: geometry.track)
                let metadata = await MediaMetadata(videoItems: try await asset.load(.metadata))
                let tracks = try await PlaybackReel.Tracks(asset: asset, video: geometry.track)
                let frames = try await Task.detached(priority: .userInitiated) {
                    try VideoFrameIndex.load(asset: asset, track: geometry.track, duration: duration)
                }.value
                imageSource = nil
                history.pixelStep = 2
                sourceIsHDR = color.isHDR
                videoHasTransparency = try await geometry.track.load(.mediaCharacteristics).contains(.containsAlphaChannel)
                sourceBytes = Int64(fileSize)
                sourceMetadata = metadata
                sourceSize = geometry.bounds.size
                sourceMbps = Double(dataRate) / 1_000_000
                sourceFPS = Double(frameRate)
                source = try SourceFile(url: mediaURL)
                if pastedMediaFile?.url != mediaURL {
                    pastedMediaFile?.remove()
                    pastedMediaFile = pastedFile
                }
                showInspector = true
                player?.pause()
                let openedPlayer = AVPlayer(url: mediaURL)
                player = openedPlayer
                playback.connect(to: openedPlayer, tracks: tracks, frames: frames, duration: duration, history: history)
                let originalRate = originalBitrate
                history.reset(
                    file?.edit ?? CropEdit(
                        crop: .fullImage(sourceSize), encoding: EncodingSettings(codec: color.isHDR ? .hevc : settings.codec, megabitsPerSecond: originalRate)))
                goodFrameFile = file == nil ? nil : selectedURL
                savedEdit = history.value
                self.duration = duration
                fit = true
                previewOnly = false
                exportState.message = nil
            } catch {
                pastedFile?.remove()
                openError = error.localizedDescription
            }
        }
    }
    
    /// Saves to the .goodframe file, asking where the first time. The next action runs once saved
    private func saveEdit(then next: (() -> Void)? = nil) {
        guard loaded, !busy, let media = locateSource() else { return }
        let destination: URL
        if let goodFrameFile {
            destination = goodFrameFile
        } else {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [GoodFrameFile.type]
            if pastedMediaFile == nil { panel.directoryURL = media.deletingLastPathComponent() }
            panel.nameFieldStringValue = media.deletingPathExtension().lastPathComponent
            guard panel.runModal() == .OK, let url = panel.url else { return }
            destination = url
        }
        let edit = history.value
        Task { @MainActor in
            do {
                let inside = try await Task.detached(priority: .userInitiated) { try GoodFrameFile.write(edit, media: media, to: destination) }.value
                /// From now on the window works from the copy inside, as when the file is opened
                source = try SourceFile(url: inside)
                goodFrameFile = destination
                savedEdit = edit
                next?()
            } catch {
                saveError = error.localizedDescription
            }
        }
    }
    
    private func locateSource() -> URL? {
        do {
            return try source?.locate()
        } catch {
            exportError = error.localizedDescription
            return nil
        }
    }
    
    /// Export an opened image or the selected video frame, then open the export window.
    private func exportImage(sourceURL: URL) {
        /// Remember which window started this export.
        let exportWindow = NSApp.keyWindow
        let selectedCrop = crop.rectangle(in: sourceSize)
        let selectedSettings = history.imageEncoding
        let outputSize = history.outputSize(for: selectedCrop.size)
        let openedImage = imageSource
        /// An opened image carries its own metadata. A video frame takes the video's.
        var metadata = openedImage.map { MediaMetadata.carriedImageProperties($0.properties) } ?? [:]
        MediaMetadata.write(openedImage == nil ? sourceMetadata.applying(history.metadataEdits) : history.metadataEdits, into: &metadata)
        let frameTime = openedImage == nil ? playback.pauseForExport() : nil
        let frameNumber = openedImage == nil ? playback.selectedFrame + 1 : nil
        let title = exportTitle(sourceURL: sourceURL, frameNumber: frameNumber)
        let destination = ExportTemporaryStorage.shared.directory.appendingPathComponent("GoodFrame-\(UUID().uuidString).\(selectedSettings.format.fileExtension)")
        busy = true
        exportState.bytes = 0
        exportState.progress = 0
        exportState.indeterminate = true
        exportState.message = nil
        exportTask = Task { @MainActor in
            var handedOff = false
            defer {
                if !handedOff { try? FileManager.default.removeItem(at: destination) }
                busy = false
                exportState.progress = nil
                exportState.indeterminate = false
                exportTask = nil
            }
            let started = Date()
            let worker = Task.detached(priority: .userInitiated) {
                let image: ImageSource
                if let openedImage {
                    image = openedImage
                } else if let frameTime {
                    image = try await VideoFrameExporter.image(from: sourceURL, at: frameTime)
                } else {
                    throw ImageError.unreadableFrame
                }
                try Task.checkCancellation()
                try ImageExporter.export(source: image, destination: destination, crop: selectedCrop, outputSize: outputSize, settings: selectedSettings, metadata: metadata)
                return image.isHDR
            }
            do {
                let isHDR = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                try Task.checkCancellation()
                let bytes = try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                let summary = ExportSummary(
                    codec: selectedSettings.format.rawValue, bitrate: 0, bytes: Int64(bytes), elapsed: Date().timeIntervalSince(started),
                    isHDR: isHDR, resolution: outputSize, imageFormat: selectedSettings.format.rawValue)
                let document = try ExportDocument(
                    exportURL: destination, title: title,
                    summary: summary, contentType: selectedSettings.format.contentType, parentWindow: exportWindow)
                NSDocumentController.shared.addDocument(document)
                document.makeWindowControllers()
                document.showWindows()
                handedOff = true
            } catch {
                if Task.isCancelled {
                    exportState.message = "Export canceled"
                } else {
                    exportState.message = "Export failed"
                    exportError = error.localizedDescription
                }
            }
        }
    }
    
    /// An export takes the name of its .goodframe file. Without one, a suffix keeps it apart from the original
    private func exportTitle(sourceURL: URL, frameNumber: Int? = nil) -> String {
        let name = (goodFrameFile ?? sourceURL).deletingPathExtension().lastPathComponent
        if let frameNumber { return name + "-frame-\(frameNumber)" }
        return goodFrameFile == nil ? name + "-framed" : name
    }
    
    /// Export the crop, then open the export window.
    private func exportMedia() {
        /// Remember which window started this export.
        let exportWindow = NSApp.keyWindow
        NSApp.keyWindow?.makeFirstResponder(nil)
        guard canExport, let sourceURL = locateSource() else { return }
        if imageSource != nil || history.exportsFrame {
            exportImage(sourceURL: sourceURL)
            return
        }
        let selectedCrop = crop.rectangle(in: sourceSize)
        let selectedSettings = settings
        let selectedFill = history.imageEncoding.background
        let selectedMetadata = history.metadataEdits
        let removesAudio = history.removesAudio
        let title = exportTitle(sourceURL: sourceURL)
        let selectedSections = history.speeds.sections(
            times: playback.frames.times, duration: CMTime(seconds: duration, preferredTimescale: 600))
        let outputSize = history.outputSize(for: selectedCrop.size)
        previewOnly = false
        withAnimation { showInspector = true }
        player?.pause()
        busy = true
        let operation = UUID()
        exportState.operation = operation
        exportState.bytes = 0
        exportState.progress = 0
        exportState.message = nil
        exportTask = Task { @MainActor in
            let destinationURL = ExportTemporaryStorage.shared.directory
                .appendingPathComponent("GoodFrame-\(UUID().uuidString)").appendingPathExtension(selectedSettings.container.fileExtension)
            var handedOff = false
            defer {
                if !handedOff { try? FileManager.default.removeItem(at: destinationURL) }
                busy = false
                exportState.operation = nil
                exportState.progress = nil
                exportTask = nil
            }
            do {
                let started = Date()
                try await VideoExporter.export(
                    source: sourceURL, destination: destinationURL, crop: selectedCrop, outputSize: outputSize, settings: selectedSettings, speedSections: selectedSections, fill: selectedFill, metadata: selectedMetadata, removesAudio: removesAudio,
                    fileSize: { bytes in Task { @MainActor in if exportState.operation == operation { exportState.bytes = bytes } } },
                    progress: { value in Task { @MainActor in if exportState.operation == operation { exportState.progress = value } } })
                try Task.checkCancellation()
                let attributes = try FileManager.default.attributesOfItem(atPath: destinationURL.path)
                let bytes = (attributes[.size] as? NSNumber)?.int64Value ?? 0
                let summary = ExportSummary(
                    codec: "\(selectedSettings.codec.rawValue) \(selectedSettings.container.rawValue)", bitrate: selectedSettings.megabitsPerSecond,
                    bytes: bytes, elapsed: Date().timeIntervalSince(started), isHDR: sourceIsHDR, resolution: outputSize)
                let document = try ExportDocument(
                    exportURL: destinationURL, title: title, summary: summary,
                    contentType: selectedSettings.container.contentType, parentWindow: exportWindow)
                NSDocumentController.shared.addDocument(document)
                document.makeWindowControllers()
                document.showWindows()
                handedOff = true
                exportState.message = nil
            } catch {
                if Task.isCancelled {
                    exportState.message = "Export canceled"
                } else {
                    exportState.message = "Export failed"
                    exportError = error.localizedDescription
                }
            }
        }
    }
    
}

/// Highlight the file drop area using the window's corner shape.
struct DropHighlightView: View {
    var body: some View {
        if #available(macOS 26.0, *) {
            ConcentricRectangle()
                .stroke(Color.accentColor, lineWidth: 3)
                .padding(6)
        } else {
            ContainerRelativeShape()
                .strokeBorder(Color.accentColor, lineWidth: 3)
                .padding(6)
        }
    }
}

/// Invite the user to open or drop a file when the canvas is empty.
struct EmptyCanvasView: View {
    let open: () -> Void
    let sample: () -> Void
    
    var body: some View {
        VStack(spacing: 32) {
            /// The app's icon welcomes a new image or video.
            Image("good-frame-768-light-drop")
                .resizable()
                .scaledToFit()
                .frame(width: 256, height: 256)
                .accessibilityHidden(true)
            
            VStack(spacing: 12) {
                Button(action: open) {
                    Text("Drop or Open…")
                        .frame(minWidth: 120)
                }
                .welcomeButtonStyle()
                .controlSize(.large)
                Button(action: sample) {
                    Text("Sample Video")
                        .underline()
                }
                .buttonStyle(.link)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.primary)
    }
}

// MARK: Editor Controls

/// Read a copied image or video, preferring its original file when available.
@MainActor
enum MediaClipboard {
    private static var fileOptions: [NSPasteboard.ReadingOptionKey: Any] {
        [.urlReadingFileURLsOnly: true,
         .urlReadingContentsConformToTypes: ImageSource.supportedTypes.map(\.identifier) + [UTType.movie.identifier, UTType.video.identifier]]
    }
    
    private static func mediaType(in pasteboard: NSPasteboard) -> NSPasteboard.PasteboardType? {
        pasteboard.types?.first { item in
            guard let type = UTType(item.rawValue) else { return false }
            return type.conforms(to: .movie) || type.conforms(to: .video)
            || ImageSource.supportedTypes.contains(where: { type.conforms(to: $0) })
        }
    }
    
    static func canRead(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: fileOptions) || mediaType(in: pasteboard) != nil
    }
    
    static func read(_ pasteboard: NSPasteboard) throws -> (url: URL, file: PastedMediaFile?)? {
        if let url = (pasteboard.readObjects(forClasses: [NSURL.self], options: fileOptions) as? [URL])?.first {
            return (url, nil)
        }
        guard let itemType = mediaType(in: pasteboard), let type = UTType(itemType.rawValue),
              let data = pasteboard.data(forType: itemType) else { return nil }
        let file = try PastedMediaFile(data: data, type: type)
        return (file.url, file)
    }
}

/// The opened file, by identity: it can be renamed or trashed while open
struct SourceFile {
    private(set) var url: URL
    private let bookmark: Data
    
    init(url: URL) throws {
        self.url = url
        bookmark = try url.bookmarkData()
    }
    
    mutating func locate() throws -> URL {
        var stale = false
        guard let found = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale),
              FileManager.default.fileExists(atPath: found.path) else {
            throw NSError(domain: "GoodFrame", code: 2, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "“\(url.lastPathComponent)” was deleted. Open the file again to export it.")])
        }
        url = found
        return found
    }
}

final class PastedMediaFile {
    let url: URL
    private let directory: URL
    
    init(data: Data, type: UTType) throws {
        directory = ExportTemporaryStorage.shared.directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let name = type.conforms(to: .image) ? "Pasted Image" : "Pasted Video"
        url = directory.appendingPathComponent(name).appendingPathExtension(type.preferredFilenameExtension ?? "mov")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
    
    func remove() { try? FileManager.default.removeItem(at: directory) }
    
    deinit { try? FileManager.default.removeItem(at: directory) }
}

/// Add media Paste to the window's normal command handling.
struct EditorPaste: NSViewRepresentable {
    let enabled: Bool
    let paste: () -> Void
    
    func makeNSView(context: Context) -> EditorPasteView { EditorPasteView() }
    
    func updateNSView(_ view: EditorPasteView, context: Context) {
        view.responder.enabled = enabled
        view.responder.onPaste = paste
    }
    
    static func dismantleNSView(_ view: EditorPasteView, coordinator: ()) {
        view.responder.onPaste = nil
        view.detach()
    }
}

final class EditorPasteView: NSView {
    let responder = MediaPasteResponder()
    private weak var attachedWindow: NSWindow?
    
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        detach()
        guard let window else { return }
        responder.nextResponder = window.nextResponder
        window.nextResponder = responder
        attachedWindow = window
    }
    
    /// Remove this editor's Paste handler when its view leaves the window.
    func detach() {
        var previous: NSResponder? = attachedWindow
        while let current = previous, let next = current.nextResponder {
            if next === responder {
                current.nextResponder = responder.nextResponder
                break
            }
            previous = next
        }
        responder.nextResponder = nil
        attachedWindow = nil
    }
}

/// Text fields handle Paste first. Media Paste is available only in an empty editor.
final class MediaPasteResponder: NSResponder, NSUserInterfaceValidations {
    var enabled = false
    var onPaste: (() -> Void)?
    
    @objc func paste(_ sender: Any?) {
        guard enabled, MediaClipboard.canRead(.general) else { return }
        onPaste?()
    }
    
    func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        item.action == #selector(paste(_:)) && enabled && MediaClipboard.canRead(.general)
    }
}

/// A color circle that opens the color panel: the canvas color in the toolbar, the fill color in the inspector.
final class ColorCircleWell: NSView {
    
    var color = CropAppearance.canvas {
        didSet { if color != oldValue { needsDisplay = true } }
    }
    /// A ring when it is the chosen option
    var selected = false {
        didSet { if selected != oldValue { needsDisplay = true } }
    }
    var isEnabled = true {
        didSet { alphaValue = isEnabled ? 1 : 0.4 }
    }
    var changed: (NSColor) -> Void = { _ in }
    
    override var intrinsicContentSize: NSSize { NSSize(width: 28, height: 28) }
    
    override func draw(_ dirtyRect: NSRect) {
        let inset = (bounds.width - 18) / 2
        let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: inset, dy: inset))
        color.setFill()
        circle.fill()
        NSColor.separatorColor.setStroke()
        circle.lineWidth = 1
        circle.stroke()
        if selected {
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: inset - 3, dy: inset - 3))
            ring.lineWidth = 2
            NSColor.controlAccentColor.setStroke()
            ring.stroke()
        }
    }
    
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.color = color
        panel.setTarget(self)
        panel.setAction(#selector(colorChosen(_:)))
        panel.orderFront(nil)
    }
    
    @objc private func colorChosen(_ panel: NSColorPanel) {
        color = panel.color
        changed(panel.color)
    }
    
}

/// The zoom slider, plus and minus buttons, percentage, and Fit button.
struct ZoomControls: View {
    @Binding var zoom: Double
    @Binding var fit: Bool
    let enabled: Bool
    let step: (Bool) -> Void
    let actualSize: () -> Void
    let fitVideo: () -> Void
    
    var body: some View {
        HStack(spacing: 6) {
            /// Make the whole button clickable, including the space around the icon.
            Button("Zoom Out", systemImage: "minus") {
                step(false)
            }
            .labelStyle(.iconOnly)
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
            .buttonStyle(.plain)
            /// Repeat zoom steps while the mouse button is held.
            .buttonRepeatBehavior(.enabled)
            .disabled(zoom <= CropZoomStops.minimum)
            .help("Zoom out (⌘−)")
            
            Slider(
                value: Binding(
                    get: { zoom },
                    set: {
                        zoom = $0
                        fit = false
                    }), in: CropZoomStops.range
            )
            .frame(width: 160)
            .accessibilityLabel("Canvas zoom")
            .help("Zoom")
            
            Button("Zoom In", systemImage: "plus") {
                step(true)
            }
            .labelStyle(.iconOnly)
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
            .buttonStyle(.plain)
            .buttonRepeatBehavior(.enabled)
            .disabled(zoom >= CropZoomStops.maximum)
            .help("Zoom in (⌘+)")
            
            /// Show the zoom percentage with no digit grouping.
            Button(action: actualSize) {
                Text(verbatim: "\(Int((zoom * 100).rounded()))%")
            }
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .buttonStyle(.plain)
            .frame(minWidth: 48)
            .help("Actual size (⌘1)")
            Button("Fit", action: fitVideo)
                .buttonStyle(.plain)
                .frame(width: 40, height: 28)
                .help("Zoom to fit (⌘0)")
        }
        .padding(.horizontal, 6)
        .fixedSize()
        .disabled(!enabled)
    }
}

/// Connect the editor's actions to its native window toolbar.
struct EditorToolbar: NSViewRepresentable {
    @Binding var zoom: Double
    @Binding var fit: Bool
    @Binding var canvasColor: Color
    let loaded: Bool
    let busy: Bool
    let edited: Bool
    let canUndo: Bool
    let canRedo: Bool
    let previewOnly: Bool
    let open: () -> Void
    let undo: () -> Void
    let redo: () -> Void
    let preview: () -> Void
    let inspector: () -> Void
    let step: (Bool) -> Void
    let actualSize: () -> Void
    let fitVideo: () -> Void
    let resetCanvas: () -> Void
    
    func makeNSView(context: Context) -> EditorToolbarView {
        EditorToolbarView(actions: self)
    }
    
    func updateNSView(_ view: EditorToolbarView, context: Context) {
        view.update(self)
    }
}

/// Own the toolbar for this editor window.
final class EditorToolbarView: NSView, NSToolbarDelegate, NSMenuItemValidation {
    private var actions: EditorToolbar
    private let editorToolbar = NSToolbar(identifier: "GoodFrame.EditorToolbar")
    private var items: [NSToolbarItem.Identifier: NSToolbarItem] = [:]
    private let zoomView: NSHostingView<ZoomControls>
    private let canvasWell = ColorCircleWell()
    private let canvasReset = NSButton()
    private let zoomMenu = NSMenu(title: "Zoom")
    
    private static let openID = NSToolbarItem.Identifier("open")
    private static let undoID = NSToolbarItem.Identifier("undo")
    private static let redoID = NSToolbarItem.Identifier("redo")
    private static let previewID = NSToolbarItem.Identifier("preview")
    private static let zoomID = NSToolbarItem.Identifier("zoom")
    private static let canvasID = NSToolbarItem.Identifier("canvas")
    private static let inspectorID = NSToolbarItem.Identifier("inspector")
    
    init(actions: EditorToolbar) {
        self.actions = actions
        zoomView = NSHostingView(rootView: ZoomControls(
            zoom: actions.$zoom, fit: actions.$fit, enabled: actions.loaded && !actions.busy,
            step: actions.step, actualSize: actions.actualSize, fitVideo: actions.fitVideo))
        super.init(frame: .zero)
        editorToolbar.delegate = self
        editorToolbar.displayMode = .iconOnly
        zoomView.sizingOptions = [.intrinsicContentSize]
        
        let canvasItem = NSToolbarItem(itemIdentifier: Self.canvasID)
        canvasItem.label = "Canvas Color"
        canvasItem.paletteLabel = "Canvas Color"
        canvasItem.toolTip = "Canvas color"
        canvasItem.autovalidates = false
        canvasReset.image = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: "Reset Canvas Color")
        canvasReset.isBordered = false
        canvasReset.contentTintColor = .secondaryLabelColor
        canvasReset.toolTip = "Reset canvas color"
        canvasReset.target = self
        canvasReset.action = #selector(resetCanvas)
        let canvasControls = NSStackView(views: [canvasWell, canvasReset])
        canvasControls.spacing = 2
        canvasControls.edgeInsets = NSEdgeInsets(top: 0, left: 2, bottom: 0, right: 8)
        canvasItem.view = canvasControls
        items[Self.canvasID] = canvasItem
        
        addButton(Self.openID, title: "Open…", symbol: "folder", help: "Open (⌘O)", action: #selector(openMedia))
        addButton(Self.undoID, title: "Undo", symbol: "arrow.uturn.backward", help: "Undo (⌘Z)", action: #selector(undoEdit))
        addButton(Self.redoID, title: "Redo", symbol: "arrow.uturn.forward", help: "Redo (⇧⌘Z)", action: #selector(redoEdit))
        addButton(Self.previewID, title: "Preview", symbol: "eye", help: "Preview (⌘P)", action: #selector(togglePreview))
        addButton(Self.inspectorID, title: "Inspector", symbol: "sidebar.right", help: "Inspector (⌥⌘I)", action: #selector(toggleInspector))
        
        /// One glass background for the complete zoom control.
        let zoomItem = NSToolbarItemGroup(itemIdentifier: Self.zoomID)
        zoomItem.label = "Zoom"
        zoomItem.paletteLabel = "Zoom"
        zoomItem.autovalidates = false
        zoomItem.view = zoomView
        
        /// The overflow menu contains actions, not the slider.
        for (title, selector) in [
            ("Zoom Out", #selector(zoomOut)), ("Zoom In", #selector(zoomIn)),
            ("Actual Size", #selector(actualSize)), ("Zoom to Fit", #selector(fitVideo))
        ] {
            let menuItem = NSMenuItem(title: title, action: selector, keyEquivalent: "")
            menuItem.target = self
            zoomMenu.addItem(menuItem)
        }
        let menuItem = NSMenuItem(title: "Zoom", action: nil, keyEquivalent: "")
        menuItem.submenu = zoomMenu
        zoomItem.menuFormRepresentation = menuItem
        items[Self.zoomID] = zoomItem
        update(actions)
    }
    
    required init?(coder: NSCoder) { fatalError("Use init(actions:)") }
    
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        window.toolbar = editorToolbar
    }
    
    private func addButton(_ identifier: NSToolbarItem.Identifier, title: String, symbol: String, help: String, action: Selector) {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = title
        item.paletteLabel = title
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        item.toolTip = help
        item.target = self
        item.action = action
        item.autovalidates = false
        if #available(macOS 26.0, *) {
            item.isNavigational = [Self.openID, Self.undoID, Self.redoID].contains(identifier)
        }
        items[identifier] = item
    }
    
    func update(_ actions: EditorToolbar) {
        self.actions = actions
        let enabled = actions.loaded && !actions.busy
        /// The dot in the close button
        window?.isDocumentEdited = actions.edited
        items[Self.openID]?.isEnabled = !actions.busy
        items[Self.undoID]?.isEnabled = actions.canUndo && !actions.busy
        items[Self.redoID]?.isEnabled = actions.canRedo && !actions.busy
        items[Self.previewID]?.isEnabled = enabled
        items[Self.zoomID]?.isEnabled = enabled
        items[Self.canvasID]?.isEnabled = actions.loaded
        items[Self.inspectorID]?.isEnabled = enabled
        items[Self.previewID]?.label = actions.previewOnly ? "Exit Preview" : "Preview"
        items[Self.previewID]?.toolTip = actions.previewOnly ? "Exit preview (⌘P)" : "Preview (⌘P)"
        items[Self.previewID]?.image = NSImage(systemSymbolName: actions.previewOnly ? "eye.slash" : "eye", accessibilityDescription: nil)
        zoomView.rootView = ZoomControls(
            zoom: actions.$zoom, fit: actions.$fit, enabled: enabled,
            step: actions.step, actualSize: actions.actualSize, fitVideo: actions.fitVideo)
        canvasWell.isEnabled = actions.loaded
        canvasReset.isEnabled = actions.loaded && actions.canvasColor != Color(nsColor: CropAppearance.canvas)
        canvasWell.changed = { actions.canvasColor = Color(nsColor: $0) }
        canvasWell.color = NSColor(actions.canvasColor)
    }
    
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.openID, Self.undoID, Self.redoID, .flexibleSpace, Self.previewID, .space, Self.canvasID, .space, Self.zoomID, .space, Self.inspectorID]
    }
    
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }
    
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        items[identifier]
    }
    
    /// Keep overflow commands in sync with the zoom limits.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard actions.loaded && !actions.busy else { return false }
        if menuItem.action == #selector(zoomOut) { return actions.zoom > CropZoomStops.minimum }
        if menuItem.action == #selector(zoomIn) { return actions.zoom < CropZoomStops.maximum }
        return true
    }
    
    @objc private func openMedia() { actions.open() }
    @objc private func resetCanvas() { actions.resetCanvas() }
    @objc private func undoEdit() { actions.undo() }
    @objc private func redoEdit() { actions.redo() }
    @objc private func togglePreview() { actions.preview() }
    @objc private func toggleInspector() { actions.inspector() }
    @objc private func zoomOut() { actions.step(false) }
    @objc private func zoomIn() { actions.step(true) }
    @objc private func actualSize() { actions.actualSize() }
    @objc private func fitVideo() { actions.fitVideo() }
}
