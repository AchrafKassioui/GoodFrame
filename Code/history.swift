/**
 
 # Undo and Numeric Fields
 
 Written by GPT 6.1 Sol, GPT 6 Astra, and Opus 5.5.
 
 Achraf Kassioui
 Created 20 Oct 2026
 Updated 16 Dec 2026
 
 */
import AppKit
import Observation
import SwiftUI

/// Video formats export the whole clip. Image formats export the selected frame.
enum ExportFormat: String, CaseIterable, Identifiable {
    case h264 = "H.264"
    case hevc = "HEVC"
    case png = "PNG"
    case jpeg = "JPEG"
    
    var id: String { rawValue }
    var isImage: Bool { self == .png || self == .jpeg }
}

/// The crop and encoding settings saved for each undo step.
struct CropEdit: Equatable, Codable {
    var crop = CropMargins()
    var encoding = EncodingSettings()
    var imageEncoding = ImageEncodingSettings()
    var exportsFrame = false
    var speeds: [SpeedChange] = []
    /// Nil: the crop's own size
    var outputWidth: Int? = nil
    /// Edited fields only. Empty text removes the field. Nil when nothing is edited
    var metadata: [MetadataField: String]? = nil
    /// Nil keeps the sound, and reads files saved before this setting
    var removesAudio: Bool? = nil
}

extension CGSize {
    /// Videos use steps of 2
    func scaled(toWidth outputWidth: Int?, step: Int) -> CGSize {
        guard let outputWidth, width > 0, height > 0 else { return self }
        let scaledWidth = max(step, outputWidth / step * step)
        let scaledHeight = max(step, Int((Double(scaledWidth) * height / width / Double(step)).rounded()) * step)
        return CGSize(width: scaledWidth, height: scaledHeight)
    }
}

/// Stores crop and encoding changes so they can be undone.
@MainActor @Observable
final class EditHistory {
    
    private var currentCrop = CropMargins()
    /// Remember the crop center while width and height change, including one-pixel steps.
    private var resizeCenter: CGPoint?
    private var currentCodec = EncodingSettings.Codec.hevc
    private var currentBitrate = 2.5
    private var currentContainer = VideoContainer.preferred
    private var currentOutputWidth: Int?
    private var currentImageEncoding = ImageEncodingSettings()
    private var currentExportsFrame = false
    private var currentSpeeds: [SpeedChange] = []
    private var currentMetadata: [MetadataField: String] = [:]
    private var currentRemovesAudio = false
    /// Videos use even dimensions. Images can be cropped one pixel at a time.
    var pixelStep = 2
    var value: CropEdit {
        CropEdit(
            crop: currentCrop,
            encoding: encoding,
            imageEncoding: currentImageEncoding, exportsFrame: currentExportsFrame, speeds: currentSpeeds, outputWidth: currentOutputWidth,
            metadata: currentMetadata.isEmpty ? nil : currentMetadata, removesAudio: currentRemovesAudio ? true : nil)
    }
    /// Reads only width and step, not the whole edit
    func outputSize(for crop: CGSize) -> CGSize { crop.scaled(toWidth: currentOutputWidth, step: pixelStep) }
    var exportsFrame: Bool { currentExportsFrame }
    var exportFormat: ExportFormat {
        get {
            if exportsFrame { return imageEncoding.format == .png ? .png : .jpeg }
            return codec == .h264 ? .h264 : .hevc
        }
        set {
            var edit = value
            edit.exportsFrame = newValue.isImage
            switch newValue {
            case .h264: edit.encoding.codec = .h264
            case .hevc: edit.encoding.codec = .hevc
            case .png: edit.imageEncoding.format = .png
            case .jpeg: edit.imageEncoding.format = .jpeg
            }
            set(edit)
        }
    }
    var imageEncoding: ImageEncodingSettings {
        get { currentImageEncoding }
        set {
            var edit = value
            edit.imageEncoding = newValue
            set(edit)
        }
    }
    private var transaction: CropEdit?
    @ObservationIgnored let manager = UndoManager()
    /// Speeds or audio changed, so playback joins the played sections again
    @ObservationIgnored var playbackChanged: (() -> Void)?
    
    init() {
        manager.groupsByEvent = false
    }
    
    /// Stored: views update only when it flips
    private(set) var canUndo = false
    private(set) var canRedo = false
    private func refreshUndoState() {
        canUndo = manager.canUndo || (transaction != nil && transaction != value)
        canRedo = manager.canRedo
    }
    /// Views read this, so they don't track crop or speeds
    var encoding: EncodingSettings {
        EncodingSettings(codec: currentCodec, megabitsPerSecond: currentBitrate, container: currentContainer)
    }
    var crop: CropMargins {
        get { currentCrop }
        set {
            var edit = value
            edit.crop = newValue
            set(edit)
        }
    }
    var codec: EncodingSettings.Codec {
        get { currentCodec }
        set {
            var edit = value
            edit.encoding.codec = newValue
            set(edit)
        }
    }
    var bitrate: Double {
        get { currentBitrate }
        set {
            var edit = value
            edit.encoding.megabitsPerSecond = newValue
            set(edit)
        }
    }
    /// The chosen container is also remembered for the next video.
    var container: VideoContainer {
        get { currentContainer }
        set {
            var edit = value
            edit.encoding.container = newValue
            set(edit)
            VideoContainer.preferred = newValue
        }
    }
    var outputWidth: Int? {
        get { currentOutputWidth }
        set {
            var edit = value
            edit.outputWidth = newValue
            set(edit)
        }
    }
    var removesAudio: Bool {
        get { currentRemovesAudio }
        set {
            var edit = value
            edit.removesAudio = newValue ? true : nil
            set(edit)
        }
    }
    /// The edited fields, applied over the original on export
    var metadataEdits: [MetadataField: String] { currentMetadata }
    func metadataText(for field: MetadataField, original: MediaMetadata) -> String { currentMetadata[field] ?? original[field] }
    /// Nil goes back to the original value.
    func setMetadata(_ field: MetadataField, to text: String?) {
        var edit = value
        var metadata = currentMetadata
        metadata[field] = text
        edit.metadata = metadata.isEmpty ? nil : metadata
        set(edit)
    }
    var speeds: [SpeedChange] {
        get { currentSpeeds }
        set {
            var edit = value
            edit.speeds = newValue
            set(edit)
        }
    }
    /// Not part of undo
    var selectedSpeedChange: Int? {
        didSet { refreshSpeedTarget() }
    }
    /// The selection, if it still names a keyframe after an undo.
    var selectedSpeedIndex: Int? { selectedSpeedChange.flatMap { currentSpeeds.indices.contains($0) ? $0 : nil } }
    /// Adds a keyframe and selects it.
    func splitSpeed(at frame: Int) {
        speeds = speeds.splitting(at: frame)
        selectedSpeedChange = speeds.firstIndex { $0.frame == frame }
    }
    
    struct SpeedTarget: Equatable {
        /// Nil: runs to the end
        var first = 0
        var next: Int?
        var pace = SpeedChange.Pace.speed(1)
        var canSplit = false
    }
    /// Stored: updates when the playhead crosses a keyframe, not every frame
    private(set) var speedTarget = SpeedTarget()
    @ObservationIgnored private var playhead = 0
    /// Playback reports each playhead move here.
    func playheadMoved(to frame: Int) {
        playhead = frame
        refreshSpeedTarget()
    }
    private func refreshSpeedTarget() {
        let anchor = selectedSpeedIndex.map { currentSpeeds[$0].frame } ?? playhead
        speedTarget = SpeedTarget(
            first: currentSpeeds.last { $0.frame <= anchor }?.frame ?? 0,
            next: currentSpeeds.first { $0.frame > anchor }?.frame,
            pace: currentSpeeds.pace(at: anchor),
            canSplit: playhead > 0 && !currentSpeeds.contains { $0.frame == playhead })
    }
    /// The target section's pace, for pickers.
    var targetPace: SpeedChange.Pace {
        get { speedTarget.pace }
        set { speeds = speeds.settingPace(newValue, forSectionAt: speedTarget.first) }
    }
    /// Resize around the same center until the crop is moved or its margins are edited.
    func resizeCrop(width: Int, height: Int, in size: CGSize) {
        let rectangle = crop.rectangle(in: size)
        let center = resizeCenter ?? CGPoint(x: rectangle.midX, y: rectangle.midY)
        var edit = value
        edit.crop = crop.resized(width: width, height: height, in: size, multiple: pixelStep, center: center)
        set(edit)
        resizeCenter = center
    }
    
    func reset(_ edit: CropEdit) {
        transaction = nil
        manager.removeAllActions()
        apply(edit)
        refreshUndoState()
    }
    /// Treat a whole drag or field edit as one undo step.
    func begin() { if transaction == nil { transaction = value } }
    func end() {
        if let transaction, transaction != value { register(transaction) }
        transaction = nil
        refreshUndoState()
    }
    func set(_ edit: CropEdit) {
        guard edit != value else { return }
        if transaction == nil { register(value) }
        apply(edit)
        refreshUndoState()
    }
    /// Restore the crop and export settings for this undo step.
    private func apply(_ edit: CropEdit) {
        if currentCrop != edit.crop { resizeCenter = nil }
        currentCrop = edit.crop
        currentCodec = edit.encoding.codec
        currentBitrate = edit.encoding.megabitsPerSecond
        currentContainer = edit.encoding.container
        currentOutputWidth = edit.outputWidth
        currentImageEncoding = edit.imageEncoding
        currentExportsFrame = edit.exportsFrame
        let removesAudio = edit.removesAudio ?? false
        let newPlayback = currentSpeeds != edit.speeds || currentRemovesAudio != removesAudio
        currentSpeeds = edit.speeds
        currentRemovesAudio = removesAudio
        currentMetadata = edit.metadata ?? [:]
        refreshSpeedTarget()
        if newPlayback { playbackChanged?() }
    }
    private func register(_ previous: CropEdit) {
        let grouping = !manager.isUndoing && !manager.isRedoing
        if grouping { manager.beginUndoGrouping() }
        manager.registerUndo(withTarget: self) { target in
            target.register(target.value)
            target.apply(previous)
            target.refreshUndoState()
        }
        manager.setActionName(String(localized: "Edit"))
        if grouping { manager.endUndoGrouping() }
        refreshUndoState()
    }
    func undo() {
        end()
        if manager.canUndo { manager.undo() }
        refreshUndoState()
    }
    func redo() {
        end()
        if manager.canRedo { manager.redo() }
        refreshUndoState()
    }
    
}

/// Undo typing while a text field is being edited. Otherwise, undo crop or encoding changes.
@MainActor
enum CropUndoRouting {
    static func perform(_ history: EditHistory, redo: Bool) {
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView,
           redo ? editor.undoManager?.canRedo == true : editor.undoManager?.canUndo == true
        {
            NSApp.sendAction(NSSelectorFromString(redo ? "redo:" : "undo:"), to: nil, from: nil)
        } else {
            NSApp.keyWindow?.makeFirstResponder(nil)
            if redo { history.redo() } else { history.undo() }
        }
    }
}

/// Undo and Redo in the Edit menu.
struct CropHistoryCommands: Commands {
    @FocusedValue(\.cropHistory) private var history
    @FocusedValue(\.cropWindowActions) private var actions
    
    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { if let history { CropUndoRouting.perform(history, redo: false) } }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(actions?.canEdit != true || (!(NSApp.keyWindow?.firstResponder is NSTextView) && history?.canUndo != true))
            Button("Redo") { if let history { CropUndoRouting.perform(history, redo: true) } }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(actions?.canEdit != true || (!(NSApp.keyWindow?.firstResponder is NSTextView) && history?.canRedo != true))
        }
    }
}

/// Check crop dimensions and adjust them to valid even pixel counts.
enum CropDimensionValidation {
    static func resolve(_ text: String, current: Int, maximum: Int, multiple: Int = 2) -> (value: Int, rejected: Bool) {
        let maximum = max(multiple, maximum / multiple * multiple)
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let requested = Int(text) else {
            let overflowing = !text.isEmpty && text.allSatisfy(\.isNumber)
            return (overflowing ? maximum : current, true)
        }
        let bounded = min(maximum, max(multiple, requested))
        return (bounded / multiple * multiple, requested < multiple || requested > maximum)
    }
}

/// A width or height field. Apply the number on Return or when leaving the field.
struct CropDimensionField: NSViewRepresentable {
    @Binding var value: Int
    let maximum: Int
    let label: String
    let history: EditHistory
    var showsPlaceholder = false
    
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    
    func makeNSView(context: Context) -> CropDimensionTextField {
        let field = CropDimensionTextField()
        field.delegate = context.coordinator
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        field.wantsLayer = true
        field.layer?.borderWidth = 1.5
        field.layer?.cornerRadius = 5
        field.layer?.borderColor = NSColor.clear.cgColor
        field.setAccessibilityLabel("Crop \(label.lowercased()) in pixels")
        field.toolTip = "Pixels"
        return field
    }
    
    func updateNSView(_ field: CropDimensionTextField, context: Context) {
        context.coordinator.parent = self
        field.isEnabled = context.environment.isEnabled
        field.placeholderString = "—"
        if field.currentEditor() == nil { field.stringValue = showsPlaceholder ? "" : String(value) }
    }
    
    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        
        var parent: CropDimensionField
        
        init(_ parent: CropDimensionField) {
            self.parent = parent
        }
        
        func controlTextDidBeginEditing(_ notification: Notification) {
            parent.history.begin()
            if let field = notification.object as? NSTextField,
               let editor = field.currentEditor() as? NSTextView
            {
                editor.allowsUndo = true
            }
        }
        
        func controlTextDidEndEditing(_ notification: Notification) {
            if let field = notification.object as? CropDimensionTextField {
                commit(field)
                if let editor = field.window?.fieldEditor(false, for: field) as? NSTextView { editor.allowsUndo = true }
            }
            parent.history.end()
        }
        
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard let field = control as? CropDimensionTextField else { return false }
            switch NSStringFromSelector(selector) {
            case "insertNewline:":
                commit(field)
                parent.history.end()
                parent.history.begin()
            case "moveUp:", "moveDown:", "moveUpAndModifySelection:", "moveDownAndModifySelection:":
                commit(field)
                let command = NSStringFromSelector(selector)
                let shifted = command.contains("AndModifySelection") || NSApp.currentEvent?.modifierFlags.contains(.shift) == true
                let step = shifted ? 10 : parent.history.pixelStep
                let requested = parent.value + (command.hasPrefix("moveUp") ? step : -step)
                apply(String(requested), to: field)
            default: return false
            }
            textView.string = String(parent.value)
            textView.selectAll(nil)
            return true
        }
        
        private func commit(_ field: CropDimensionTextField) { apply(field.stringValue, to: field) }
        
        private func apply(_ text: String, to field: CropDimensionTextField) {
            let result = CropDimensionValidation.resolve(text, current: parent.value, maximum: parent.maximum, multiple: parent.history.pixelStep)
            parent.value = result.value
            field.stringValue = String(parent.value)
            if let editor = field.currentEditor() { editor.string = field.stringValue }
            if result.rejected { field.flashValidation() }
        }
        
    }
}

/// Flash the field red when the entered size is invalid.
final class CropDimensionTextField: SelectingNumberField {
    
    func flashValidation() {
        let flash = CABasicAnimation(keyPath: "borderColor")
        flash.fromValue = NSColor.systemRed.cgColor
        flash.toValue = NSColor.clear.cgColor
        flash.duration = 0.7
        layer?.add(flash, forKey: "validation")
    }
    
}

/// A crop margin field with Up and Down arrow support.
struct CropNumberField: NSViewRepresentable {
    @Binding var value: Int
    let label: String
    let history: EditHistory
    var showsPlaceholder = false
    
    /// Show the direction of each edge adjustment.
    static func displayValue(_ value: Int) -> String { value > 0 ? "+\(value)" : String(value) }
    
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    
    func makeNSView(context: Context) -> SelectingNumberField {
        let field = SelectingNumberField()
        field.delegate = context.coordinator
        field.isEditable = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        field.setAccessibilityLabel("\(label) crop margin in pixels")
        field.toolTip = "Pixels"
        return field
    }
    
    func updateNSView(_ field: SelectingNumberField, context: Context) {
        context.coordinator.parent = self
        field.isEnabled = context.environment.isEnabled
        field.placeholderString = "—"
        if field.currentEditor() == nil { field.stringValue = showsPlaceholder ? "" : Self.displayValue(value) }
    }
    
    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        
        var parent: CropNumberField
        
        init(_ parent: CropNumberField) {
            self.parent = parent
        }
        
        func controlTextDidBeginEditing(_ notification: Notification) {
            parent.history.begin()
            if let field = notification.object as? NSTextField,
               let editor = field.currentEditor() as? NSTextView
            {
                editor.allowsUndo = true
            }
        }
        
        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField, let number = Int(field.stringValue) {
                parent.value = number
            }
        }
        
        func controlTextDidEndEditing(_ notification: Notification) {
            if let field = notification.object as? NSTextField {
                if let number = Int(field.stringValue) { parent.value = number }
                field.stringValue = CropNumberField.displayValue(parent.value)
                if let editor = field.window?.fieldEditor(false, for: field) as? NSTextView { editor.allowsUndo = true }
            }
            parent.history.end()
        }
        
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            let command = NSStringFromSelector(selector)
            guard ["moveUp:", "moveDown:", "moveUpAndModifySelection:", "moveDownAndModifySelection:"].contains(command) else { return false }
            /// Recognize Shift-Up and Shift-Down as ten-pixel adjustments.
            let shifted = command.contains("AndModifySelection") || NSApp.currentEvent?.modifierFlags.contains(.shift) == true
            let step = shifted ? 10 : parent.history.pixelStep
            parent.value += command.hasPrefix("moveUp") ? step : -step
            control.stringValue = CropNumberField.displayValue(parent.value)
            textView.string = control.stringValue
            textView.selectAll(nil)
            return true
        }
        
    }
}

class SelectingNumberField: NSTextField {
    
    private var selectOnFirstClick = false
    
    /// AppKit may focus the field before passing it the click that started editing.
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        selectOnFirstClick = accepted && NSApp.currentEvent?.type == .leftMouseDown
        return accepted
    }
    
    /// The first click selects the number. Later clicks place the caret for editing.
    override func mouseDown(with event: NSEvent) {
        if isEnabled && isEditable && (selectOnFirstClick || currentEditor() == nil) {
            selectText(nil)
            selectOnFirstClick = false
        } else {
            super.mouseDown(with: event)
        }
    }
    
}
