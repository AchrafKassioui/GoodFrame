/**
 
 # Window Menus
 
 Written by GPT 6.1 Sol, GPT 6 Astra, and Opus 5.5.
 
 Achraf Kassioui
 Created 20 Oct 2026
 Updated 16 Dec 2026
 
 */
import AppKit
import Observation
import SwiftUI

/// Attach explicitly requested tabs and track the active export window.
@MainActor @Observable
final class CropWindowRegistry {
    static let shared = CropWindowRegistry()
    
    private final class WindowReference {
        weak var window: NSWindow?
        init(_ window: NSWindow? = nil) { self.window = window }
    }
    
    private var tabParents: [UUID: WindowReference] = [:]
    /// Windows with an export in progress, so Quit can ask first.
    private(set) var exportingWindows: Set<UUID> = []
    /// For the Dock menu
    @ObservationIgnored var openNewWindow: (() -> Void)?
    @ObservationIgnored private var closeObserver: NSObjectProtocol?
    @ObservationIgnored private var focusObservers: [NSObjectProtocol] = []
    /// Save applies to the export window the user is working in.
    private(set) var activeExport: ExportDocument?
    
    private init() {
        for notificationName in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification] {
            focusObservers.append(NotificationCenter.default.addObserver(forName: notificationName, object: nil, queue: .main) { [weak self] notification in
                MainActor.assumeIsolated {
                    guard let window = notification.object as? NSWindow else { return }
                    self?.activeExport = window.windowController?.document as? ExportDocument
                }
            })
        }
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self, let window = notification.object as? NSWindow else { return }
                if self.activeExport === window.windowController?.document { self.activeExport = nil }
            }
        }
    }
    
    func requestTab(_ identity: UUID, parent: NSWindow) {
        tabParents[identity] = WindowReference(parent)
    }
    
    func setExporting(_ exporting: Bool, window identity: UUID) {
        if exporting { exportingWindows.insert(identity) } else { exportingWindows.remove(identity) }
    }
    
    func attach(_ window: NSWindow, identity: UUID) {
        window.tabbingIdentifier = "GoodFrame.Editor"
        window.tabbingMode = .automatic
        if let parent = tabParents.removeValue(forKey: identity)?.window, parent !== window {
            parent.addTabbedWindow(window, ordered: .above)
        }
    }
    
    
}

/// The actions available in the current window, such as Open, Export, and Fit.
struct CropWindowActions {
    var open: () -> Void
    var close: () -> Void
    var save: () -> Void
    var export: () -> Void
    var fit: () -> Void
    var actualSize: () -> Void
    var zoomIn: () -> Void
    var zoomOut: () -> Void
    var preview: () -> Void
    var inspector: () -> Void
    var resetCrop: () -> Void
    var resetCanvas: () -> Void
    var canResetCanvas: Bool
    var matchBitrate: () -> Void
    var canOpen: Bool
    var canSave: Bool
    /// Saving again needs no panel
    var savesInPlace: Bool
    var canExport: Bool
    var canEdit: Bool
    var canMatchBitrate: Bool
    var isImage: Bool
    var isHDR: Bool
    var bitrateRange: ClosedRange<Double>
    var previewing: Bool
    var inspecting: Bool
}

extension FocusedValues {
    @Entry var cropWindowActions: CropWindowActions?
    @Entry var cropHistory: EditHistory?
    @Entry var cropPlayback: PlaybackState?
}

/// The app menus and their keyboard shortcuts.
struct CropWindowCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.cropWindowActions) private var actions
    @FocusedValue(\.cropHistory) private var history
    @FocusedValue(\.cropPlayback) private var playback
    
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Window") { openWindow(id: "cropper", value: UUID()) }
                .keyboardShortcut("n")
            Button("New Tab") {
                guard let parent = NSApp.keyWindow else { return }
                let identity = UUID()
                CropWindowRegistry.shared.requestTab(identity, parent: parent)
                openWindow(id: "cropper", value: identity)
            }
            .keyboardShortcut("t")
            .disabled(actions == nil)
            Divider()
            Button("Open…") { actions?.open() }
                .keyboardShortcut("o")
                .disabled(actions?.canOpen != true)
            Button("Close File") { actions?.close() }
                .disabled(actions?.canEdit != true)
        }
        /// Export and save the result, followed by the standard Close commands.
        CommandGroup(before: .saveItem) {
            Button(actions?.isImage == true ? "Export Image…" : (history?.exportsFrame == true ? "Export Current Frame…" : "Export Video…")) { actions?.export() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(actions?.canExport != true)
            /// The export window in front saves its export. An editor window saves its .goodframe file
            Button(CropWindowRegistry.shared.activeExport == nil && actions?.savesInPlace == true ? "Save" : "Save…") {
                if let export = CropWindowRegistry.shared.activeExport { export.save(nil) } else { actions?.save() }
            }
            .keyboardShortcut("s")
            .disabled(CropWindowRegistry.shared.activeExport == nil && actions?.canSave != true)
        }
        CommandGroup(after: .toolbar) {
            Button(actions?.previewing == true ? "Exit Preview" : "Preview") { actions?.preview() }
                .keyboardShortcut("p")
                .disabled(actions?.canEdit != true)
            
            Divider()
            
            Button("Zoom In") { actions?.zoomIn() }
                .keyboardShortcut("+")
                .disabled(actions?.canEdit != true)
            Button("Zoom Out") { actions?.zoomOut() }
                .keyboardShortcut("-")
                .disabled(actions?.canEdit != true)
            Button("Zoom to Fit") { actions?.fit() }
                .keyboardShortcut("0")
                .disabled(actions?.canEdit != true)
            Button("Actual Size") { actions?.actualSize() }
                .keyboardShortcut("1")
                .disabled(actions?.canEdit != true)
            
            Divider()
            
            Button("Reset Canvas Color") { actions?.resetCanvas() }
                .disabled(actions?.canResetCanvas != true)
            
            Divider()
            
            Button(actions?.inspecting == true ? "Hide Inspector" : "Show Inspector") { actions?.inspector() }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(actions?.canEdit != true)
        }
        CommandMenu("Playback") {
            Button(playback?.isPlaying == true ? "Pause" : "Play") { playback?.togglePlayback() }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(playback == nil)
            Toggle("Loop", isOn: Binding(get: { playback?.loops == true }, set: { playback?.loops = $0 }))
                .keyboardShortcut("l", modifiers: [.command, .option])
                .disabled(playback == nil)
            Divider()
            Button("Previous Frame") { playback?.step(by: -1) }
                .keyboardShortcut("[", modifiers: [])
                .disabled(playback == nil || playback?.selectedFrame == 0)
            Button("Next Frame") { playback?.step(by: 1) }
                .keyboardShortcut("]", modifiers: [])
                .disabled(playback == nil || (playback?.selectedFrame ?? 0) >= (playback?.frameCount ?? 0) - 1)
            Divider()
            Button(playback?.isMuted == true ? "Unmute" : "Mute") { playback?.toggleMute() }
                .disabled(playback?.isSilent != false)
        }
        CommandMenu("Crop") {
            Button("Reset Crop") { actions?.resetCrop() }
                .disabled(actions?.canEdit != true)
        }
        /// Like the inspector: split at the playhead, and set the speed of the selected keyframe's section or the one under the playhead.
        CommandMenu("Speed") {
            Group {
                Button("Split at Playhead") { history?.splitSpeed(at: playback?.selectedFrame ?? 0) }
                    .keyboardShortcut("b")
                    .disabled(history?.speedTarget.canSplit != true)
                if let history {
                    Picker("Section Speed", selection: Bindable(history).targetPace) {
                        SpeedInspectorSection.paceOptions
                    }
                }
                Divider()
                Button("Remove Selected Speed Change") {
                    guard let history, let index = history.selectedSpeedIndex else { return }
                    history.speeds.remove(at: index)
                    history.selectedSpeedChange = nil
                }
                .disabled(history?.selectedSpeedIndex == nil)
                Button("Remove All Speed Changes") { history?.speeds = [] }
                    .disabled(speeds.isEmpty)
                Divider()
                Toggle("Playhead Follows Moved Keyframe", isOn: Binding(
                    get: { playback?.followsMovedKeyframe == true },
                    set: { playback?.followsMovedKeyframe = $0 }))
            }
            .disabled(playback == nil || history?.exportsFrame == true)
        }
        CommandMenu("Encoding") {
            Group {
                if actions?.isImage == true {
                    Picker("Format", selection: Binding(
                        get: { history?.imageEncoding.format ?? .png },
                        set: { history?.imageEncoding.format = $0 })) {
                            Text("PNG")
                                .tag(ImageEncodingSettings.Format.png)
                            Text("JPEG")
                                .tag(ImageEncodingSettings.Format.jpeg)
                        }
                } else {
                    Picker("Format", selection: Binding(
                        get: { history?.exportFormat ?? .hevc },
                        set: { history?.exportFormat = $0 })) {
                            ForEach(ExportFormat.allCases) { format in
                                Text(format.rawValue)
                                    .tag(format)
                                    .disabled(actions?.isHDR == true && format == .h264)
                            }
                        }
                    if history?.exportsFrame != true {
                        Picker("Container", selection: Binding(
                            get: { history?.container ?? .preferred },
                            set: { history?.container = $0 })) {
                                ForEach(VideoContainer.allCases) { Text($0.rawValue).tag($0) }
                            }
                    }
                }
                Divider()
                if actions?.isImage == true || history?.exportsFrame == true {
                    Button("Increase Quality") { adjustQuality(by: 0.05) }
                        .disabled(history?.imageEncoding.format != .jpeg || (history?.imageEncoding.quality ?? 1) >= 1)
                    Button("Decrease Quality") { adjustQuality(by: -0.05) }
                        .disabled(history?.imageEncoding.format != .jpeg || (history?.imageEncoding.quality ?? 0) <= 0)
                    Button("Reset Quality") { history?.imageEncoding.quality = ImageEncodingSettings().quality }
                        .disabled(history?.imageEncoding.format != .jpeg)
                } else {
                    Button("Increase Bitrate") { adjustBitrate(by: 0.5) }
                        .disabled((history?.bitrate ?? 0) >= (actions?.bitrateRange.upperBound ?? 40))
                    Button("Decrease Bitrate") { adjustBitrate(by: -0.5) }
                        .disabled((history?.bitrate ?? 0) <= (actions?.bitrateRange.lowerBound ?? 0.5))
                    Button("Match Original Bitrate") { actions?.matchBitrate() }
                        .disabled(actions?.canMatchBitrate != true)
                }
            }
            .disabled(actions?.canEdit != true)
        }
    }
    
    private var speeds: [SpeedChange] { history?.speeds ?? [] }
    
    /// Give the menu the same quality range as the inspector slider.
    private func adjustQuality(by amount: Double) {
        guard let history else { return }
        history.imageEncoding.quality = min(1, max(0, history.imageEncoding.quality + amount))
    }
    
    /// Change video bitrate in half-megabit steps.
    private func adjustBitrate(by amount: Double) {
        guard let history, let actions else { return }
        history.bitrate = min(actions.bitrateRange.upperBound, max(actions.bitrateRange.lowerBound, history.bitrate + amount))
    }
}
