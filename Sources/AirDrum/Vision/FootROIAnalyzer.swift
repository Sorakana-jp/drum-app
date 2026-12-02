import CoreGraphics
import CoreVideo
import ImageIO

/// Image-feature-based foot lift detector (approach "A"), for motions
/// that pivot at the toe/forefoot and barely move the ANKLE joint itself
/// (e.g. heel-down, toes-up — a real kick/hihat pedal tap). Vision's body
/// pose joints don't include a toe point, so JointTracker/PedalTracker
/// (which only see the ankle's own 2D position) can't see this motion at
/// all — confirmed on-device: liftAmount stayed ~0 while the foot was
/// visibly lifting in a screen recording.
///
/// Instead of relying on joint coordinates, this samples a small region
/// of the CAMERA IMAGE itself around the ankle and watches that region's
/// own appearance change. Lifting the toes while the heel stays down
/// swings the sole of the foot into view right where the ankle/foot
/// already is on screen — which is a large, local change in that
/// region's brightness pattern (texture/edges), independent of whether
/// the ankle joint's coordinates moved at all.
///
/// This is intentionally simple (mean + variance of luma in a small
/// region, not a learned model) so its behavior is easy to reason about
/// and tune. It is lighting/floor/sock-color dependent by nature (see
/// README) — calibration captures THIS person's own resting appearance
/// as the baseline, so it adapts to their specific setup rather than
/// assuming a fixed look.
final class FootROIAnalyzer {
    struct Features {
        let meanLuma: CGFloat
        /// A simple local-contrast proxy: mean absolute difference
        /// between horizontally adjacent pixels, averaged over the ROI.
        /// Stands in for "how much edge/texture is in view" without
        /// needing a real edge-detection filter.
        let edgeEnergy: CGFloat
    }

    /// Half-width/height of the square ROI in normalized (0-1) image
    /// units, centered on the ankle's Vision location. Deliberately
    /// generous — the exact ankle coordinate already carries Vision's
    /// own jitter, and the visual change from lifting the toes shows up
    /// in the area immediately around the ankle, not in a single pixel.
    private let roiHalfExtent: CGFloat = 0.06

    /// Extracts simple luma statistics from a square region of the pixel
    /// buffer centered on `normalizedCenter`, a Vision-space normalized
    /// point (bottom-left origin, 0-1) as returned alongside the SAME
    /// `orientation` passed to `VNDetectHumanBodyPoseRequest` for this
    /// buffer (see PoseDetector.detectBody / PoseFrameProcessor).
    ///
    /// IMPORTANT: Vision's `location` is reported in the coordinate
    /// space AFTER the `orientation` rotation/mirroring it was given is
    /// conceptually applied — it does NOT walk the raw, unrotated pixel
    /// buffer. To sample the right pixels, this maps `normalizedCenter`
    /// back through the inverse of that same orientation before
    /// indexing into `pixelBuffer`. Passing the wrong `orientation` here
    /// (different from what `detectBody` used for this exact buffer)
    /// will sample the wrong region of the image.
    func extractFeatures(
        from pixelBuffer: CVPixelBuffer,
        normalizedCenter: CGPoint,
        orientation: CGImagePropertyOrientation
    ) -> Features? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)

        // CameraController configures BGRA — guard so a future format
        // change fails loudly here instead of silently reading garbage.
        guard pixelFormat == kCVPixelFormatType_32BGRA else { return nil }

        let rawNormalized = Self.mapVisionPointToRawBuffer(normalizedCenter, orientation: orientation)
        // Pixel buffer rows increase downward with origin at top-left.
        let centerX = Int(rawNormalized.x * CGFloat(width))
        let centerY = Int((1 - rawNormalized.y) * CGFloat(height))
        let halfExtentPixels = Int(roiHalfExtent * CGFloat(min(width, height)))

        let minX = max(0, centerX - halfExtentPixels)
        let maxX = min(width - 1, centerX + halfExtentPixels)
        let minY = max(0, centerY - halfExtentPixels)
        let maxY = min(height - 1, centerY + halfExtentPixels)
        guard maxX > minX, maxY > minY else { return nil }

        let buffer = baseAddress.assumingMemoryBound(to: UInt8.self)

        var lumaSum: Double = 0
        var edgeSum: Double = 0
        var sampleCount = 0
        var previousLuma: Double?

        for y in minY...maxY {
            previousLuma = nil
            let rowStart = y * bytesPerRow
            for x in minX...maxX {
                let pixelOffset = rowStart + x * 4
                // BGRA order.
                let b = Double(buffer[pixelOffset])
                let g = Double(buffer[pixelOffset + 1])
                let r = Double(buffer[pixelOffset + 2])
                let luma = 0.299 * r + 0.587 * g + 0.114 * b

                lumaSum += luma
                sampleCount += 1
                if let previousLuma {
                    edgeSum += abs(luma - previousLuma)
                }
                previousLuma = luma
            }
        }

        guard sampleCount > 0 else { return nil }
        let meanLuma = lumaSum / Double(sampleCount)
        let edgeEnergy = edgeSum / Double(sampleCount)
        return Features(meanLuma: CGFloat(meanLuma), edgeEnergy: CGFloat(edgeEnergy))
    }

    /// Inverse of the rotation/mirroring Vision conceptually applies for
    /// the given `orientation`, so a Vision-space normalized point maps
    /// back to the corresponding normalized point in the RAW (unrotated)
    /// pixel buffer. Only the two orientations CameraController/
    /// PoseFrameProcessor actually use are implemented; add a case here
    /// if another orientation is ever introduced.
    private static func mapVisionPointToRawBuffer(_ point: CGPoint, orientation: CGImagePropertyOrientation) -> CGPoint {
        switch orientation {
        case .leftMirrored:
            // detectBody uses this for the front camera. Vision's
            // transform for .leftMirrored is: raw (x, y) -> displayed
            // (y, x) with an additional horizontal flip baked into
            // "Mirrored". Its inverse: displayed (vx, vy) -> raw (y, x)
            // = (vy, vx) — a transpose, no separate flip term because
            // "Mirrored" already folds the flip into the transpose
            // direction relative to plain `.left`.
            return CGPoint(x: point.y, y: point.x)
        case .right:
            // detectBody uses this for the back camera. `.right`'s
            // transform is a 90° rotation; its inverse maps displayed
            // (vx, vy) -> raw (1 - vy, 1 - vx).
            return CGPoint(x: 1 - point.y, y: 1 - point.x)
        default:
            return point
        }
    }
}
