#if DEBUG
import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation

/// A small H.264 movie for tests: a still picture held for `duration` seconds, its top half `top` and its bottom
/// half `bottom`, so a test can tell which way up a frame came out; `transform` is how a player should turn it, as a
/// phone records one held upright. Unit tests make one to read a poster from, and
/// VOICEMUX_UI_TEST_COMPOSER_VIDEO attaches one as if picked, since UI tests can't reach the photo library.
enum GhosttyDebugTestMovie {
    enum Failure: Error {
        case writer
        case pixelBuffer
    }

    static func write(
        to url: URL,
        width: Int = 320,
        height: Int = 180,
        duration: TimeInterval = 13,
        transform: CGAffineTransform = .identity,
        top: CGColor = CGColor(red: 0.96, green: 0.55, blue: 0.20, alpha: 1),
        bottom: CGColor = CGColor(red: 0.20, green: 0.45, blue: 0.85, alpha: 1)
    ) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = false
        input.transform = transform
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        guard writer.canAdd(input) else { throw Failure.writer }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? Failure.writer }
        writer.startSession(atSourceTime: .zero)

        let frame = try pixelBuffer(width: width, height: height, top: top, bottom: bottom)
        // One frame a second, so the movie runs its whole length and any time in it has a frame.
        let seconds = max(1, Int(duration.rounded(.up)))
        for second in 0..<seconds {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            guard adaptor.append(frame, withPresentationTime: CMTime(value: CMTimeValue(second), timescale: 1)) else {
                throw writer.error ?? Failure.writer
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(seconds: duration, preferredTimescale: 600))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failure.writer }
    }

    private static func pixelBuffer(width: Int, height: Int, top: CGColor, bottom: CGColor) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
        guard let buffer else { throw Failure.pixelBuffer }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { throw Failure.pixelBuffer }
        // Core Graphics counts up from the bottom.
        context.setFillColor(bottom)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
        context.setFillColor(top)
        context.fill(CGRect(x: 0, y: height / 2, width: width, height: height - height / 2))
        return buffer
    }
}
#endif
