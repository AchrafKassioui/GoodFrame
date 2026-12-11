/**
 
 # Appearance and Settings
 
 Written by GPT 6.1 Sol, GPT 6 Astra, and Opus 5.5.
 
 Achraf Kassioui
 Created 20 Oct 2026
 Updated 11 Dec 2026
 
 */
import AppKit
import SwiftUI

/// Colors for the canvas, crop rectangle, handles, and export button.
enum CropAppearance {
    static let exportAccent = Color(red: 225.0 / 255.0, green: 0, blue: 0)
    /// Default canvas colors for light and dark appearance.
    static let canvas = NSColor(name: "CanvasBackground") { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return NSColor(white: isDark ? 0.20 : 0.78, alpha: 1)
    }
    static let cropBorder = NSColor(Color(red: 225.0 / 255.0, green: 0, blue: 0))
    static let cropHandles = NSColor.white
    static let excludedArea = NSColor.black.withAlphaComponent(0.45)
}

/// The four-arrow cursor for moving the crop rectangle.
@MainActor
enum CropCursors {
    static let moveCrop: NSCursor = {
        let image = NSImage(size: NSSize(width: 28, height: 28), flipped: false) { _ in
            let arrows = NSBezierPath()
            arrows.move(to: NSPoint(x: 14, y: 3))
            arrows.line(to: NSPoint(x: 14, y: 25))
            arrows.move(to: NSPoint(x: 3, y: 14))
            arrows.line(to: NSPoint(x: 25, y: 14))
            for endpoint in [NSPoint(x: 14, y: 3), NSPoint(x: 14, y: 25)] {
                let direction: CGFloat = endpoint.y < 14 ? 1 : -1
                arrows.move(to: NSPoint(x: 10, y: endpoint.y + direction * 4))
                arrows.line(to: endpoint)
                arrows.line(to: NSPoint(x: 18, y: endpoint.y + direction * 4))
            }
            for endpoint in [NSPoint(x: 3, y: 14), NSPoint(x: 25, y: 14)] {
                let direction: CGFloat = endpoint.x < 14 ? 1 : -1
                arrows.move(to: NSPoint(x: endpoint.x + direction * 4, y: 10))
                arrows.line(to: endpoint)
                arrows.line(to: NSPoint(x: endpoint.x + direction * 4, y: 18))
            }
            arrows.lineJoinStyle = .round
            NSColor.white.setStroke()
            arrows.lineWidth = 4
            arrows.stroke()
            NSColor.black.setStroke()
            arrows.lineWidth = 2
            arrows.stroke()
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 14, y: 14))
    }()
}

/// Positions the timeline and leaves room for it when fitting the video.
struct CropWorkspaceLayout {
    let size: CGSize
    let playbackHeight: CGFloat
    /// The timeline spans the canvas, 24 points from each side
    var playbackWidth: CGFloat { max(240, size.width - 48) }
    var playbackCenter: CGPoint { CGPoint(x: size.width / 2, y: size.height - 20 - playbackHeight / 2) }
    var framingInsets: NSEdgeInsets { NSEdgeInsets(top: 0, left: 0, bottom: playbackHeight + 40, right: 0) }
}

/// Zoom levels for the plus and minus buttons. Each step changes the size by the same proportion.
enum CropZoomStops {
    static let minimum = 0.1
    /// Maximum zoom. Set 10 for 1000%.
    static let maximum = 10.0
    static var range: ClosedRange<Double> { minimum...maximum }
    static let values: [Double] = {
        let firstExponent = Int(ceil(log2(minimum) * 4))
        let lastExponent = Int(floor(log2(maximum) * 4))
        let stops = (firstExponent...lastExponent).map { pow(2.0, Double($0) / 4) }
        return [minimum] + stops.filter { $0 > minimum && $0 < maximum } + [maximum]
    }()
    static func next(from zoom: Double, increasing: Bool) -> Double {
        increasing
        ? (values.first { $0 > zoom + 0.000001 } ?? maximum)
        : (values.last { $0 < zoom - 0.000001 } ?? minimum)
    }
}

/// Use English number formatting, such as 15.4 MB.
enum CropFormatting {
    static let locale = Locale(identifier: "en_US")
    static let seconds = FloatingPointFormatStyle<Double>.number
        .grouping(.never)
        .precision(.fractionLength(2))
        .locale(locale)
}
