import UIKit

extension UIImage {
    /// Longest side, in pixels, of a full-size image before it is uploaded (WhatsApp-like).
    static let uploadMaxDimension: CGFloat = 1600
    /// JPEG quality for uploaded photos (cost: storage and download scale with size).
    static let uploadJPEGQuality: CGFloat = 0.7
    /// Longest side, in pixels, of the low-quality preview uploaded next to it.
    static let previewMaxDimension: CGFloat = 640

    /// Returns the image scaled so its longest side is at most `maxDimension` pixels,
    /// keeping the aspect ratio and drawing it upright, or `self` when already small enough.
    func scaledForUpload(maxDimension: CGFloat = UIImage.uploadMaxDimension) -> UIImage {
        let pixelWidth = size.width * scale
        let pixelHeight = size.height * scale
        let longest = max(pixelWidth, pixelHeight)
        guard longest > maxDimension, longest > 0 else { return self }
        let ratio = maxDimension / longest
        let target = CGSize(width: (pixelWidth * ratio).rounded(), height: (pixelHeight * ratio).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1 // target is in pixels
        format.opaque = false
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
