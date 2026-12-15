/**

 # Metadata

 Written by Opus 5.5.

 Achraf Kassioui
 Created 15 Dec 2026
 Updated 15 Dec 2026

 */
@preconcurrency import AVFoundation
import ImageIO
import MapKit
import SwiftUI

/// The descriptive fields shown and edited in the inspector.
enum MetadataField: String, CaseIterable, Identifiable, Codable, CodingKeyRepresentable, Sendable {
    case date, location, author, copyright, title

    var id: String { rawValue }
    var label: LocalizedStringKey {
        switch self {
        case .date: "Date"
        case .location: "Location"
        case .author: "Author"
        case .copyright: "Copyright"
        case .title: "Title"
        }
    }
    var name: String {
        switch self {
        case .date: String(localized: "Date")
        case .location: String(localized: "Location")
        case .author: String(localized: "Author")
        case .copyright: String(localized: "Copyright")
        case .title: String(localized: "Title")
        }
    }
    var placeholder: String {
        switch self {
        case .date: "YYYY-MM-DD HH:MM:SS"
        case .location: String(localized: "Latitude, Longitude")
        default: String(localized: "None")
        }
    }

    /// Dates and coordinates must parse. Empty text removes the field.
    func normalized(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "" }
        switch self {
        case .date: return MetadataDate(text: text)?.text
        case .location: return MetadataLocation(text: text)?.text
        default: return text
        }
    }
}

/// The exported file type, for what its metadata can hold.
enum MetadataFormat {
    case png, jpeg, mp4, mov

    var name: String {
        switch self {
        case .png: "PNG"
        case .jpeg: "JPEG"
        case .mp4: "MP4"
        case .mov: "MOV"
        }
    }
    /// Checked with ExifTool: AVAssetWriter writes no location in MP4.
    var dropped: [MetadataField] { self == .mp4 ? [.location] : [] }
}

/// The original values of an opened image or video. Empty fields are absent.
struct MediaMetadata: Equatable, Sendable {
    var values: [MetadataField: String] = [:]
    /// Shown in Original, carried as is
    var camera: String?
    var lens: String?

    subscript(field: MetadataField) -> String { values[field] ?? "" }

    /// Edits replace originals. An empty edit removes the field.
    func applying(_ edits: [MetadataField: String]) -> [MetadataField: String] {
        values.merging(edits) { $1 }.filter { !$0.value.isEmpty }
    }
}

// MARK: Dates and coordinates

/// A local date and time, with its UTC offset when the file has one.
struct MetadataDate {
    var day: String
    var time: String
    var offset: String?

    /// Shown as 2026-10-14 18:32:00 +01:00
    var text: String { [day, time, offset].compactMap { $0 }.joined(separator: " ") }
    var exif: String { day.replacingOccurrences(of: "-", with: ":") + " " + time }
    var quickTime: String { day + "T" + time + (offset?.replacingOccurrences(of: ":", with: "") ?? "") }

    /// The date and time as a UTC instant, so pickers show the file's own clock time.
    var wallClock: Date? { Self.formatter.date(from: day + " " + time) }

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    init(wallClock: Date, offset: String?) {
        let text = Self.formatter.string(from: wallClock)
        day = String(text.prefix(10))
        time = String(text.suffix(8))
        self.offset = offset
    }

    /// This Mac's clock time and offset
    static var now: MetadataDate {
        let zone = TimeZone.current
        let seconds = zone.secondsFromGMT()
        let offset = String(format: "%@%02d:%02d", seconds < 0 ? "-" : "+", abs(seconds) / 3600, abs(seconds) % 3600 / 60)
        return MetadataDate(wallClock: Date().addingTimeInterval(TimeInterval(seconds)), offset: offset)
    }

    /// Accepts typed text, EXIF dates, and ISO 8601 dates.
    init?(text: String, offset fallbackOffset: String? = nil) {
        let pattern = /^(\d{4})[-:](\d{2})[-:](\d{2})[ T](\d{2}):(\d{2})(?::(\d{2}))?(?:\.\d+)?\s*(Z|[+-]\d{2}:?\d{2})?$/
        guard let match = text.trimmingCharacters(in: .whitespaces).wholeMatch(of: pattern),
              let month = Int(match.2), (1...12).contains(month), let date = Int(match.3), (1...31).contains(date),
              let hour = Int(match.4), hour < 24, let minute = Int(match.5), minute < 60,
              Int(match.6 ?? "0").map({ $0 < 60 }) == true else { return nil }
        day = "\(match.1)-\(match.2)-\(match.3)"
        time = "\(match.4):\(match.5):\(match.6 ?? "00")"
        let zone = match.7.map(String.init) ?? fallbackOffset
        if zone == "Z" {
            offset = "+00:00"
        } else if let zone {
            let digits = zone.replacingOccurrences(of: ":", with: "")
            offset = String(digits.prefix(3)) + ":" + String(digits.suffix(2))
        }
    }
}

/// Decimal degrees, positive north and east.
struct MetadataLocation {
    var latitude: Double
    var longitude: Double

    var text: String {
        latitude.formatted(.number.precision(.fractionLength(5)).locale(Locale(identifier: "en_US_POSIX")).grouping(.never)) + ", "
        + longitude.formatted(.number.precision(.fractionLength(5)).locale(Locale(identifier: "en_US_POSIX")).grouping(.never))
    }
    /// QuickTime location, such as +35.75950-005.83400/
    var iso6709: String { String(format: "%+09.5f%+010.5f/", latitude, longitude) }

    init?(latitude: Double, longitude: Double) {
        guard (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        self.latitude = latitude
        self.longitude = longitude
    }

    /// Two numbers separated by a comma or spaces.
    init?(text: String) {
        let numbers = text.split(whereSeparator: { $0 == "," || $0.isWhitespace }).compactMap { Double($0) }
        guard numbers.count == 2 else { return nil }
        self.init(latitude: numbers[0], longitude: numbers[1])
    }

    init?(iso6709: String) {
        guard let match = iso6709.firstMatch(of: /([+-]\d+(?:\.\d+)?)([+-]\d+(?:\.\d+)?)/),
              let latitude = Double(match.1), let longitude = Double(match.2) else { return nil }
        self.init(latitude: latitude, longitude: longitude)
    }
}

// MARK: Images

extension MediaMetadata {
    /// Image keys each field reads and writes. Dictionary and key.
    private static let imageKeys: [MetadataField: [(CFString, CFString)]] = [
        .date: [
            (kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeOriginal),
            (kCGImagePropertyExifDictionary, kCGImagePropertyExifOffsetTimeOriginal),
            (kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeDigitized),
            (kCGImagePropertyExifDictionary, kCGImagePropertyExifOffsetTimeDigitized),
            (kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCDateCreated),
            (kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCTimeCreated),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyPNGCreationTime),
        ],
        .author: [
            (kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFArtist),
            (kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCByline),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyPNGAuthor),
        ],
        .copyright: [
            (kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFCopyright),
            (kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCCopyrightNotice),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyPNGCopyright),
        ],
        .title: [
            (kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCObjectName),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyPNGTitle),
        ],
    ]

    init(imageProperties properties: [CFString: Any]) {
        func value(_ dictionary: CFString, _ key: CFString) -> String? {
            let raw = (properties[dictionary] as? [CFString: Any])?[key]
            let text = (raw as? String) ?? (raw as? [String])?.first
            return text?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        }
        let exif = kCGImagePropertyExifDictionary
        if let original = value(exif, kCGImagePropertyExifDateTimeOriginal) ?? value(exif, kCGImagePropertyExifDateTimeDigitized),
           let date = MetadataDate(text: original, offset: value(exif, kCGImagePropertyExifOffsetTimeOriginal)) {
            values[.date] = date.text
        }
        if let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any],
           let latitude = (gps[kCGImagePropertyGPSLatitude] as? NSNumber)?.doubleValue,
           let longitude = (gps[kCGImagePropertyGPSLongitude] as? NSNumber)?.doubleValue,
           let location = MetadataLocation(
            latitude: gps[kCGImagePropertyGPSLatitudeRef] as? String == "S" ? -latitude : latitude,
            longitude: gps[kCGImagePropertyGPSLongitudeRef] as? String == "W" ? -longitude : longitude) {
            values[.location] = location.text
        }
        for field in [MetadataField.author, .copyright, .title] {
            values[field] = Self.imageKeys[field]?.lazy.compactMap { value($0.0, $0.1) }.first
        }
        let tiff = kCGImagePropertyTIFFDictionary
        camera = Self.cameraName(make: value(tiff, kCGImagePropertyTIFFMake), model: value(tiff, kCGImagePropertyTIFFModel))
        lens = value(exif, kCGImagePropertyExifLensModel)
    }

    /// Apple iPhone 15 Pro, without the make twice when the model repeats it.
    static func cameraName(make: String?, model: String?) -> String? {
        guard let model else { return make }
        guard let make, !model.lowercased().hasPrefix(make.lowercased()) else { return model }
        return make + " " + model
    }

    /// The opened image's metadata to carry into the export. Size, orientation, and color are the export's own.
    static func carriedImageProperties(_ properties: [CFString: Any]) -> [CFString: Any] {
        var carried: [CFString: Any] = [:]
        let dropped: [CFString: [CFString]] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifPixelXDimension, kCGImagePropertyExifPixelYDimension, kCGImagePropertyExifColorSpace],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFOrientation],
            kCGImagePropertyGPSDictionary: [],
            kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCImageOrientation],
        ]
        for (dictionary, keys) in dropped {
            guard var values = properties[dictionary] as? [CFString: Any] else { continue }
            for key in keys { values[key] = nil }
            carried[dictionary] = values
        }
        /// PNG text only: its other keys describe the original pixels.
        if let png = properties[kCGImagePropertyPNGDictionary] as? [CFString: Any] {
            let text = png.filter { [kCGImagePropertyPNGAuthor, kCGImagePropertyPNGCopyright, kCGImagePropertyPNGTitle, kCGImagePropertyPNGDescription, kCGImagePropertyPNGCreationTime, kCGImagePropertyPNGSoftware].contains($0.key) }
            if !text.isEmpty { carried[kCGImagePropertyPNGDictionary] = text }
        }
        return carried
    }

    /// Replace each given field. Empty text removes it.
    static func write(_ fields: [MetadataField: String], into properties: inout [CFString: Any]) {
        func set(_ dictionary: CFString, _ key: CFString, _ value: Any?) {
            var values = properties[dictionary] as? [CFString: Any] ?? [:]
            values[key] = value
            properties[dictionary] = values.isEmpty ? nil : values
        }
        for (field, text) in fields {
            if field == .location {
                properties[kCGImagePropertyGPSDictionary] = nil
            } else {
                for (dictionary, key) in imageKeys[field] ?? [] { set(dictionary, key, nil) }
            }
            guard !text.isEmpty else { continue }
            switch field {
            case .date:
                guard let date = MetadataDate(text: text) else { continue }
                set(kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeOriginal, date.exif)
                set(kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeDigitized, date.exif)
                if let offset = date.offset {
                    set(kCGImagePropertyExifDictionary, kCGImagePropertyExifOffsetTimeOriginal, offset)
                    set(kCGImagePropertyExifDictionary, kCGImagePropertyExifOffsetTimeDigitized, offset)
                }
            case .location:
                guard let location = MetadataLocation(text: text) else { continue }
                properties[kCGImagePropertyGPSDictionary] = [
                    kCGImagePropertyGPSLatitude: abs(location.latitude), kCGImagePropertyGPSLatitudeRef: location.latitude < 0 ? "S" : "N",
                    kCGImagePropertyGPSLongitude: abs(location.longitude), kCGImagePropertyGPSLongitudeRef: location.longitude < 0 ? "W" : "E",
                ] as [CFString: Any]
            case .author:
                set(kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFArtist, text)
                set(kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCByline, [text])
                set(kCGImagePropertyPNGDictionary, kCGImagePropertyPNGAuthor, text)
            case .copyright:
                set(kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFCopyright, text)
                set(kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCCopyrightNotice, text)
                set(kCGImagePropertyPNGDictionary, kCGImagePropertyPNGCopyright, text)
            case .title:
                set(kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCObjectName, text)
                set(kCGImagePropertyPNGDictionary, kCGImagePropertyPNGTitle, text)
            }
        }
    }
}

// MARK: Videos

extension MediaMetadata {
    /// Video keys for each field, in reading order. The first is written.
    private static let videoKeys: [MetadataField: [AVMetadataIdentifier]] = [
        .date: [.quickTimeMetadataCreationDate, .quickTimeUserDataCreationDate, .iTunesMetadataReleaseDate],
        .location: [.quickTimeMetadataLocationISO6709, .quickTimeUserDataLocationISO6709],
        .author: [.quickTimeMetadataAuthor, .quickTimeUserDataAuthor, .iTunesMetadataAuthor, .quickTimeMetadataArtist, .quickTimeUserDataArtist],
        .copyright: [.quickTimeMetadataCopyright, .quickTimeUserDataCopyright, .iTunesMetadataCopyright],
        .title: [.quickTimeMetadataTitle, .quickTimeUserDataFullName, .iTunesMetadataSongName],
    ]

    /// Location accuracy and altitude belong to the location they came with.
    private static func belongs(_ item: AVMetadataItem, to field: MetadataField) -> Bool {
        guard let identifier = item.identifier else { return false }
        if field == .location, identifier.rawValue.hasPrefix("mdta/com.apple.quicktime.location.") { return true }
        return videoKeys[field]?.contains(identifier) == true
    }

    init(videoItems items: [AVMetadataItem]) async {
        for field in MetadataField.allCases {
            for identifier in Self.videoKeys[field] ?? [] {
                guard let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier).first,
                      let text = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
                switch field {
                case .date: values[field] = MetadataDate(text: text)?.text
                case .location: values[field] = MetadataLocation(iso6709: text)?.text
                default: values[field] = text
                }
                if values[field] != nil { break }
            }
        }
        func text(_ identifiers: [AVMetadataIdentifier]) async -> String? {
            for identifier in identifiers {
                if let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier).first,
                   let text = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { return text }
            }
            return nil
        }
        camera = Self.cameraName(
            make: await text([.quickTimeMetadataMake, .quickTimeUserDataMake]),
            model: await text([.quickTimeMetadataModel, .quickTimeUserDataModel]))
    }

    /// The original items, with each given field replaced. Empty text removes it.
    static func videoItems(_ original: [AVMetadataItem], replacing fields: [MetadataField: String]) -> [AVMetadataItem] {
        var items = original.filter { item in item.identifier != nil && !fields.keys.contains { belongs(item, to: $0) } }
        for (field, text) in fields where !text.isEmpty {
            let value: String?
            switch field {
            case .date: value = MetadataDate(text: text)?.quickTime
            case .location: value = MetadataLocation(text: text)?.iso6709
            default: value = text
            }
            guard let value, let identifier = videoKeys[field]?.first else { continue }
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as NSString
            items.append(item)
        }
        return items
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

// MARK: Inspector

/// The fields carried into the export. Edits are saved with undo. The header says what the chosen format drops.
struct MetadataSection: View {
    @Bindable var history: EditHistory
    let original: MediaMetadata
    let format: MetadataFormat

    private var dropped: [MetadataField] {
        format.dropped.filter { !history.metadataText(for: $0, original: original).isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Metadata")
                    .font(.headline)
                Spacer()
                Text(dropped.isEmpty ? "Saved in \(format.name)" : "\(format.name) drops \(dropped.map(\.name).formatted(.list(type: .and)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: 2) {
                ForEach(MetadataField.allCases) { field in
                    MetadataRow(field: field, history: history, original: original)
                        .opacity(format.dropped.contains(field) ? 0.4 : 1)
                }
            }
        }
    }
}

/// A label, a text field applied on Return or when leaving it, and a reset to the original.
struct MetadataRow: View {
    let field: MetadataField
    @Bindable var history: EditHistory
    let original: MediaMetadata
    @State private var text = ""
    @State private var invalid = false
    @State private var picking = false
    @FocusState private var focused: Bool

    private var value: String { history.metadataText(for: field, original: original) }

    var body: some View {
        HStack(spacing: 6) {
            Text(field.label)
                .frame(width: 64, alignment: .leading)
            TextField(field.label, text: $text, prompt: Text(field.placeholder))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(commit)
                .overlay {
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(Color.red, lineWidth: 1.5)
                        .opacity(invalid ? 1 : 0)
                        .allowsHitTesting(false)
                }
            pickerButton
            CropResetButton("Reset \(field.name)", applies: history.metadataEdits[field] != nil) {
                focused = false
                history.setMetadata(field, to: nil)
                text = original[field]
            }
        }
        .frame(height: 22)
        .onAppear { text = value }
        .onChange(of: value) { if !focused { text = value } }
        .onChange(of: focused) { if !focused { commit() } }
        /// One undo step for everything chosen in the popover
        .onChange(of: picking) { if picking { history.begin() } else { history.end() } }
    }

    /// A calendar or a map for fields that have one. Other rows keep the slot so fields line up.
    @ViewBuilder private var pickerButton: some View {
        if field == .date || field == .location {
            Button {
                focused = false
                picking = true
            } label: {
                Label(field == .date ? "Choose Date" : "Choose Location", systemImage: field == .date ? "calendar" : "map")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .frame(width: 24, height: 24)
            .help(field == .date ? "Choose a date" : "Choose a location on the map")
            .popover(isPresented: $picking, arrowEdge: .leading) {
                if field == .date {
                    MetadataDatePicker(date: MetadataDate(text: value), apply: apply)
                } else {
                    MetadataLocationPicker(location: MetadataLocation(text: value), apply: apply)
                }
            }
        } else {
            Color.clear
                .frame(width: 24, height: 24)
        }
    }

    /// Text that doesn't parse flashes red and goes back to the current value.
    private func commit() {
        guard let normalized = field.normalized(text) else {
            invalid = true
            withAnimation(.easeOut(duration: 0.7)) { invalid = false }
            text = value
            return
        }
        apply(normalized)
    }

    private func apply(_ normalized: String) {
        text = normalized
        history.setMetadata(field, to: normalized == original[field] ? nil : normalized)
    }
}

/// A calendar and clock. The UTC offset stays as it was.
struct MetadataDatePicker: View {
    let date: MetadataDate?
    let apply: (String) -> Void

    var body: some View {
        let shown = date ?? .now
        DatePicker(
            "Date",
            selection: Binding(
                get: { shown.wallClock ?? Date() },
                set: { apply(MetadataDate(wallClock: $0, offset: shown.offset).text) }),
            displayedComponents: [.date, .hourAndMinute])
        .datePickerStyle(.graphical)
        .labelsHidden()
        .environment(\.timeZone, .gmt)
        .padding(12)
    }
}

/// Click the map to place the location.
struct MetadataLocationPicker: View {
    let location: MetadataLocation?
    let apply: (String) -> Void
    @State private var position: MapCameraPosition

    init(location: MetadataLocation?, apply: @escaping (String) -> Void) {
        self.location = location
        self.apply = apply
        _position = State(initialValue: location.map {
            .region(MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude),
                latitudinalMeters: 3000, longitudinalMeters: 3000))
        } ?? .automatic)
    }

    var body: some View {
        MapReader { proxy in
            Map(position: $position) {
                if let location {
                    Marker("", coordinate: CLLocationCoordinate2D(latitude: location.latitude, longitude: location.longitude))
                }
            }
            .onTapGesture { point in
                guard let coordinate = proxy.convert(point, from: .local),
                      let picked = MetadataLocation(latitude: coordinate.latitude, longitude: coordinate.longitude) else { return }
                apply(picked.text)
            }
        }
        .frame(width: 360, height: 260)
    }
}
