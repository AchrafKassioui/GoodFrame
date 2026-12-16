/**

 # Good Frame File

 Written by Opus 5.5.

 Achraf Kassioui
 Created 11 Dec 2026
 Updated 11 Dec 2026

 */
import Foundation
import UniformTypeIdentifiers

/// A .goodframe package keeps the original media and its edits in separate files.
enum GoodFrameFile {
    static let type = UTType(exportedAs: "com.achrafkassioui.goodframe.file")
    static let fileExtension = "goodframe"
    private static let editName = "edit.json"

    private struct Contents: Codable {
        var version = 1
        var media: String
        var edit: CropEdit
    }

    enum FileError: LocalizedError {
        case missingMedia(String)

        var errorDescription: String? {
            switch self {
            case .missingMedia(let name): String(localized: "The file \(name) is missing from the Good Frame file.")
            }
        }
    }

    static func isGoodFrameFile(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == fileExtension
    }

    static func read(_ url: URL) throws -> (media: URL, edit: CropEdit) {
        let data = try Data(contentsOf: url.appending(path: editName))
        let contents = try JSONDecoder().decode(Contents.self, from: data)
        let media = url.appending(path: contents.media)
        guard FileManager.default.fileExists(atPath: media.path) else { throw FileError.missingMedia(contents.media) }
        return (media, contents.edit)
    }

    /// Once the editor uses the packaged media, only edit.json needs updating.
    @discardableResult
    static func write(_ edit: CropEdit, media: URL, to url: URL) throws -> URL {
        let files = FileManager.default
        try files.createDirectory(at: url, withIntermediateDirectories: true)
        let name = media.lastPathComponent
        let inside = url.appending(path: name)
        if media.standardizedFileURL.resolvingSymlinksInPath() != inside.standardizedFileURL.resolvingSymlinksInPath() {
            if files.fileExists(atPath: inside.path) { try files.removeItem(at: inside) }
            try files.copyItem(at: media, to: inside)
        }
        /// Keep just the current media file and its edit.
        for item in try files.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) where ![name, editName].contains(item.lastPathComponent) {
            try files.removeItem(at: item)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        /// Write in place to avoid numbered copies in iCloud Drive.
        try encoder.encode(Contents(media: name, edit: edit)).write(to: url.appending(path: editName))
        return inside
    }
}

/// Store playback rates as numbers and skipped sections as "skip".
extension SpeedChange.Pace: Codable {
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let speed = try? value.decode(Double.self) {
            self = .speed(speed)
            return
        }
        guard try value.decode(String.self) == "skip" else {
            throw DecodingError.dataCorruptedError(in: value, debugDescription: "A pace is a number or \"skip\".")
        }
        self = .skip
    }
    
    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .speed(let speed): try value.encode(speed)
        case .skip: try value.encode("skip")
        }
    }
}
