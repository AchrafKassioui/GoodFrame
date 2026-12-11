/**

 # Good Frame File

 Written by Opus 5.5.

 Achraf Kassioui
 Created 11 Dec 2026
 Updated 11 Dec 2026

 */
import Foundation
import UniformTypeIdentifiers

/// A saved edit: a package with the media, untouched, and edit.json beside it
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

    /// The media inside, and the edit to apply to it
    static func read(_ url: URL) throws -> (media: URL, edit: CropEdit) {
        let data = try Data(contentsOf: url.appending(path: editName))
        let contents = try JSONDecoder().decode(Contents.self, from: data)
        let media = url.appending(path: contents.media)
        guard FileManager.default.fileExists(atPath: media.path) else { throw FileError.missingMedia(contents.media) }
        return (media, contents.edit)
    }

    /// The media is copied once, as an APFS clone when it can be. Saving again rewrites only edit.json. Returns the media inside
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
        /// Media left by an earlier save goes
        for item in try files.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) where ![name, editName].contains(item.lastPathComponent) {
            try files.removeItem(at: item)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        /// Written in place: a swapped file can leave numbered copies in iCloud Drive
        try encoder.encode(Contents(media: name, edit: edit)).write(to: url.appending(path: editName))
        return inside
    }
}

/// In edit.json, a speed is a number and a skip is "skip"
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
