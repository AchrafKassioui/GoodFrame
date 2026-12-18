/**

 # Quick Look Preview

 Shows the original media of a .goodframe file when pressing Space in Finder.

 Written by Opus 5.5.

 Achraf Kassioui
 Created 18 Dec 2026
 Updated 18 Dec 2026

 */
import QuickLookUI

class PreviewProvider: QLPreviewProvider, QLPreviewingController {

    private struct Contents: Decodable {
        var media: String
    }

    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let data = try Data(contentsOf: request.fileURL.appending(path: "edit.json"))
        let media = try JSONDecoder().decode(Contents.self, from: data).media
        return QLPreviewReply(fileURL: request.fileURL.appending(path: media))
    }

}
