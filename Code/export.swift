/**
 
 # Export Windows and Storage
 
 Written by GPT 6.1 Sol, GPT 6 Astra, and Opus 5.5.
 
 Achraf Kassioui
 Created 20 Oct 2026
 Updated 11 Dec 2026
 
 */
@preconcurrency import AVFoundation
import AVKit
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// File information shown in the export window.
struct ExportSummary {
    let codec: String
    let bitrate: Double
    let bytes: Int64
    let elapsed: TimeInterval
    let isHDR: Bool
    let resolution: CGSize
    var imageFormat: String? = nil
}

/// Show image file information, or video encoding information.
struct ExportInformation: View {
    let summary: ExportSummary
    
    private var description: String {
        if let format = summary.imageFormat {
            return "\(format)\(summary.isHDR ? " · HDR" : "") · \(Int(summary.resolution.width)) × \(Int(summary.resolution.height)) px · \(summary.bytes.formatted(.byteCount(style: .file).locale(CropFormatting.locale)))"
        }
        return "\(summary.codec) · \(summary.isHDR ? "HDR" : "SDR") · \(Int(summary.resolution.width)) × \(Int(summary.resolution.height)) · \(summary.bitrate.formatted(.number.precision(.fractionLength(2)).locale(CropFormatting.locale))) Mbps · \(summary.bytes.formatted(.byteCount(style: .file).locale(CropFormatting.locale))) · exported in \(summary.elapsed.formatted(.number.precision(.fractionLength(1)).locale(CropFormatting.locale))) s"
    }
    
    var body: some View {
        Text(description)
            .font(.caption)
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
            .allowsHitTesting(false)
    }
}

/// The export window and its Save and Discard behavior.
final class ExportDocument: NSDocument {
    
    private let temporaryExportURL: URL
    private let temporaryDirectory: URL
    private weak var parentWindow: NSWindow?
    private let contentType: UTType
    private var exportPlayer: AVPlayer?
    private let summary: ExportSummary
    private var loopEnabled = false
    private var endObserver: NSObjectProtocol?
    
    init(exportURL: URL, title: String, summary: ExportSummary, contentType: UTType = .quickTimeMovie, parentWindow: NSWindow? = nil) throws {
        /// Give the dragged file the same name as the export window.
        let directory = exportURL.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
        let namedExport = directory.appendingPathComponent(title).appendingPathExtension(exportURL.pathExtension)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            try FileManager.default.moveItem(at: exportURL, to: namedExport)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        temporaryDirectory = directory
        temporaryExportURL = namedExport
        self.parentWindow = parentWindow
        self.contentType = contentType
        self.summary = summary
        super.init()
        displayName = title
        fileType = contentType.identifier
        updateChangeCount(.changeDone)
    }
    
    override class var writableTypes: [String] { [UTType.quickTimeMovie.identifier, UTType.mpeg4Movie.identifier, UTType.png.identifier, UTType.jpeg.identifier] }
    
    override class var autosavesInPlace: Bool { false }
    
    override var autosavingFileType: String? { nil }
    
    /// Images get a still preview. Videos use the standard playback controls.
    override func makeWindowControllers() {
        if contentType.conforms(to: .image), let source = try? ImageSource.load(temporaryExportURL) {
            let image = NSImage(cgImage: source.image, size: .zero)
            addExportWindow(content: NSHostingView(rootView: ExportImageView(image: image, summary: summary)))
            return
        }
        let playerView = AVPlayerView()
        let player = AVPlayer(url: temporaryExportURL)
        exportPlayer = player
        playerView.player = player
        playerView.controlsStyle = .floating
        playerView.showsFullScreenToggleButton = true
        let playbackMenu = NSMenu()
        let loopItem = NSMenuItem(title: String(localized: "Loop"), action: #selector(toggleLoop(_:)), keyEquivalent: "")
        loopItem.target = self
        playbackMenu.addItem(loopItem)
        playerView.actionPopUpButtonMenu = playbackMenu
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem, queue: .main
        ) { [weak self, weak player] _ in
            MainActor.assumeIsolated {
                guard self?.loopEnabled == true else { return }
                player?.seek(to: .zero) { [weak player] finished in if finished { player?.play() } }
            }
        }
        if let overlay = playerView.contentOverlayView {
            let information = NSHostingView(rootView: ExportInformation(summary: summary))
            information.translatesAutoresizingMaskIntoConstraints = false
            overlay.addSubview(information)
            NSLayoutConstraint.activate([
                information.leadingAnchor.constraint(equalTo: overlay.leadingAnchor, constant: 12),
                information.topAnchor.constraint(equalTo: overlay.topAnchor, constant: 12),
                information.trailingAnchor.constraint(lessThanOrEqualTo: overlay.trailingAnchor, constant: -12),
            ])
        }
        addExportWindow(content: playerView)
    }
    
    /// Images and videos use the same export window and file icon.
    private func addExportWindow(content: NSView) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.contentView = content
        let controller = ExportWindowController(window: window)
        addWindowController(controller)
        window.delegate = controller
        controller.synchronizeWindowTitleWithDocumentName()
        positionExportWindow(window)
    }
    
    /// The file represented by the title-bar icon, before or after saving.
    var exportFileURL: URL { fileURL ?? temporaryExportURL }
    
    /// Copy the full image, including its original PNG or JPEG data.
    @objc func copy(_ sender: Any?) {
        guard contentType.conforms(to: .image),
              let data = try? Data(contentsOf: temporaryExportURL) else { return }
        let item = NSPasteboardItem()
        item.setData(data, forType: NSPasteboard.PasteboardType(contentType.identifier))
        /// TIFF lets apps that do not read PNG or JPEG from the clipboard paste the image too.
        if let tiff = NSImage(data: data)?.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([item])
    }
    
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) { return contentType.conforms(to: .image) }
        return super.validateUserInterfaceItem(item)
    }
    
    /// Center the export window over the exporting window and keep it on screen.
    private func positionExportWindow(_ window: NSWindow) {
        guard let screen = parentWindow?.screen ?? NSScreen.main else { return }
        let visibleFrame = screen.visibleFrame
        let parentFrame = parentWindow?.frame ?? visibleFrame
        var exportWindowFrame = window.frame
        exportWindowFrame.size.width = min(exportWindowFrame.width, visibleFrame.width)
        exportWindowFrame.size.height = min(exportWindowFrame.height, visibleFrame.height)
        exportWindowFrame.origin.x = min(max(parentFrame.midX - exportWindowFrame.width / 2, visibleFrame.minX), visibleFrame.maxX - exportWindowFrame.width)
        exportWindowFrame.origin.y = min(max(parentFrame.midY - exportWindowFrame.height / 2, visibleFrame.minY), visibleFrame.maxY - exportWindowFrame.height)
        window.setFrame(exportWindowFrame, display: false)
    }
    
    /// Turn looping on or off in the player menu.
    @objc private func toggleLoop(_ sender: NSMenuItem) {
        loopEnabled.toggle()
        sender.state = loopEnabled ? .on : .off
    }
    
    /// Save with the extension that matches the exported format.
    override func prepareSavePanel(_ savePanel: NSSavePanel) -> Bool {
        savePanel.allowedContentTypes = [contentType]
        let fileExtension = contentType == .jpeg ? "jpg" : (contentType.preferredFilenameExtension ?? "mov")
        savePanel.nameFieldStringValue = displayName.hasSuffix("." + fileExtension) ? displayName : displayName + "." + fileExtension
        savePanel.isExtensionHidden = false
        return true
    }
    
    /// Save a copy of the export.
    override func write(to url: URL, ofType typeName: String) throws {
        try FileManager.default.copyItem(at: temporaryExportURL, to: url)
    }
    
    /// Close the export window and delete its temporary export after saving or discarding it.
    override func close() {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        exportPlayer?.pause()
        exportPlayer?.replaceCurrentItem(with: nil)
        exportPlayer = nil
        super.close()
        try? FileManager.default.removeItem(at: temporaryDirectory)
    }
    
    deinit {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        try? FileManager.default.removeItem(at: temporaryDirectory)
    }
    
}

/// Keep the export window's file icon in sync with Save and allow dragging the export.
final class ExportWindowController: NSWindowController, NSWindowDelegate, NSDraggingSource {
    override func synchronizeWindowTitleWithDocumentName() {
        super.synchronizeWindowTitleWithDocumentName()
        window?.representedURL = (document as? ExportDocument)?.exportFileURL
    }
    
    /// Drag a copy of the file while keeping the export window available.
    func window(_ window: NSWindow, shouldDragDocumentWith event: NSEvent, from dragImageLocation: NSPoint, with pasteboard: NSPasteboard) -> Bool {
        guard let url = (document as? ExportDocument)?.exportFileURL,
              let content = window.contentView else { return false }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        let frame = content.convert(NSRect(origin: dragImageLocation, size: NSSize(width: 16, height: 16)), from: nil)
        item.setDraggingFrame(frame, contents: icon)
        content.beginDraggingSession(with: [item], event: event, source: self)
        return false
    }
    
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}

/// Store temporary exports and clean up files left by a previous app crash.
final class ExportTemporaryStorage {
    
    static let shared = ExportTemporaryStorage()
    let directory: URL
    private let lockDescriptor: Int32
    private var terminationObserver: NSObjectProtocol?
    
    private init() {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("GoodFrame-Exports", isDirectory: true)
        try? manager.createDirectory(at: root, withIntermediateDirectories: true)
        let recoveryLock = open(root.appendingPathComponent("recovery.lock").path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        if recoveryLock >= 0 { flock(recoveryLock, LOCK_EX) }
        defer { if recoveryLock >= 0 { Darwin.close(recoveryLock) } }
        for candidate in (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            let descriptor = open(candidate.appendingPathComponent("session.lock").path, O_RDWR)
            guard descriptor >= 0 else { continue }
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
                try? manager.removeItem(at: candidate)
            }
            Darwin.close(descriptor)
        }
        directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
        lockDescriptor = open(directory.appendingPathComponent("session.lock").path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        if lockDescriptor >= 0 { flock(lockDescriptor, LOCK_EX | LOCK_NB) }
        let sessionDirectory = directory
        terminationObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            try? FileManager.default.removeItem(at: sessionDirectory)
        }
    }
    
    deinit {
        if let terminationObserver { NotificationCenter.default.removeObserver(terminationObserver) }
        if lockDescriptor >= 0 { Darwin.close(lockDescriptor) }
    }
    
}
