/**
 
 # Crop Geometry
 
 Written by GPT 6.1 Sol, GPT 6 Astra, and Opus 5.5.
 
 Achraf Kassioui
 Created 20 Oct 2026
 Updated 11 Dec 2026
 
 */
import Foundation

/// Crop inside the original, or add space around it.
struct CropMargins: Equatable, Codable {
    /// Limit export dimensions before allocating image or video buffers.
    static let maximumDimension = 16_384
    /// Positive field values add space. Crop calculations use inward margins.
    static func inset(for adjustment: Int) -> Int {
        -min(max(adjustment, -maximumDimension), maximumDimension)
    }
    var addsPadding: Bool { [left, top, right, bottom].contains { $0 < 0 } }
    
    enum Edge: CaseIterable { case left, top, right, bottom }
    var left = 0
    var top = 0
    var right = 0
    var bottom = 0
    
    subscript(edge: Edge) -> Int {
        get {
            switch edge {
            case .left: left
            case .top: top
            case .right: right
            case .bottom: bottom
            }
        }
        set {
            switch edge {
            case .left: left = newValue
            case .top: top = newValue
            case .right: right = newValue
            case .bottom: bottom = newValue
            }
        }
    }
    
    /// Start with the full image. Video dimensions must be multiples of two.
    static func fullImage(_ size: CGSize, multiple: Int = 2) -> CropMargins {
        CropMargins(right: Int(size.width) % multiple, bottom: Int(size.height) % multiple)
    }
    
    func rectangle(in size: CGSize) -> CGRect {
        CGRect(x: left, y: top, width: max(0, Int(size.width) - left - right), height: max(0, Int(size.height) - top - bottom))
    }
    
    /// Negative margins add space. Keep the output within the supported pixel dimensions.
    mutating func set(_ edge: Edge, to requested: Int, in size: CGSize, multiple: Int = 2) {
        let horizontal = edge == .left || edge == .right
        let opposite: Edge =
        switch edge {
        case .left: .right
        case .right: .left
        case .top: .bottom
        case .bottom: .top
        }
        let extent = Int(horizontal ? size.width : size.height)
        let maximum = extent - self[opposite] - multiple
        let minimum = extent - self[opposite] - Self.maximumDimension
        var margin = min(maximum, max(minimum, requested))
        if (extent - self[opposite] - margin) % multiple != 0 {
            margin = margin < maximum ? margin + 1 : margin - 1
        }
        self[edge] = margin
    }
    
    /// Resize around the crop center, including space outside the original image or video.
    func resized(width: Int, height: Int, in size: CGSize, multiple: Int = 2, center: CGPoint? = nil) -> CropMargins {
        let maximumWidth = Self.maximumDimension / multiple * multiple
        let maximumHeight = Self.maximumDimension / multiple * multiple
        let retainedWidth = min(maximumWidth, max(multiple, width / multiple * multiple))
        let retainedHeight = min(maximumHeight, max(multiple, height / multiple * multiple))
        let current = rectangle(in: size)
        let center = center ?? CGPoint(x: current.midX, y: current.midY)
        let left = Int((center.x - Double(retainedWidth) / 2).rounded())
        let top = Int((center.y - Double(retainedHeight) / 2).rounded())
        return CropMargins(
            left: left, top: top, right: Int(size.width) - left - retainedWidth,
            bottom: Int(size.height) - top - retainedHeight)
    }
    
    /// Keep the starting crop ratio while dragging a corner. The opposite corner stays in place.
    func resizedKeepingRatio(horizontal: CGFloat, vertical: CGFloat, edges: [Edge], in size: CGSize, multiple: Int) -> CropMargins {
        let rectangle = rectangle(in: size)
        guard rectangle.width > 0, rectangle.height > 0 else { return self }
        let movesLeft = edges.contains(.left)
        let movesTop = edges.contains(.top)
        let anchorX = movesLeft ? rectangle.maxX : rectangle.minX
        let anchorY = movesTop ? rectangle.maxY : rectangle.minY
        let availableWidth = CGFloat(Self.maximumDimension)
        let availableHeight = CGFloat(Self.maximumDimension)
        let requestedWidth = rectangle.width + (movesLeft ? -horizontal : horizontal)
        let requestedHeight = rectangle.height + (movesTop ? -vertical : vertical)
        let requestedScale = (requestedWidth * rectangle.width + requestedHeight * rectangle.height)
        / (rectangle.width * rectangle.width + rectangle.height * rectangle.height)
        let pixelStep = CGFloat(multiple)
        let minimumScale = max(pixelStep / rectangle.width, pixelStep / rectangle.height)
        let maximumScale = min(availableWidth / rectangle.width, availableHeight / rectangle.height)
        guard maximumScale >= minimumScale else { return self }
        let scale = min(maximumScale, max(minimumScale, requestedScale))
        
        /// Round to whole pixels for images and even pixels for videos.
        let width = min(Int(availableWidth) / multiple * multiple, max(multiple, Int((rectangle.width * scale / pixelStep).rounded()) * multiple))
        let height = min(Int(availableHeight) / multiple * multiple, max(multiple, Int((rectangle.height * scale / pixelStep).rounded()) * multiple))
        let left = Int(anchorX) - (movesLeft ? width : 0)
        let top = Int(anchorY) - (movesTop ? height : 0)
        return CropMargins(left: left, top: top, right: Int(size.width) - left - width, bottom: Int(size.height) - top - height)
    }
    
    /// Move the framing rectangle without changing its size.
    func translated(horizontal: Int, vertical: Int) -> CropMargins {
        return CropMargins(left: left + horizontal, top: top + vertical, right: right - horizontal, bottom: bottom - vertical)
    }
}
