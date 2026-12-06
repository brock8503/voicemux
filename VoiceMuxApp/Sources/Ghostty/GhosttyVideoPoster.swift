import AVFoundation
import CoreGraphics
import Foundation

/// What a video attachment's chip shows: a still from near its start and how long it runs. Made once, when the video
/// is prepared, and kept with the attachment, so the chip never extracts a frame as it lays out.
struct GhosttyVideoPoster: Equatable, Sendable {
    /// A JPEG, decoded for the chip as a photo's preview is.
    let imageData: Data
    /// In seconds; nil when the video doesn't say.
    let duration: TimeInterval?

    /// "0:13", "12:04", "1:02:09".
    var durationText: String? {
        duration.flatMap(Self.durationText)
    }

    static func durationText(_ seconds: TimeInterval) -> String? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        let total = Int(seconds.rounded())
        let hours = total / 3_600
        let minutes = total % 3_600 / 60
        let remainder = total % 60
        guard hours > 0 else { return String(format: "%d:%02d", minutes, remainder) }
        return String(format: "%d:%02d:%02d", hours, minutes, remainder)
    }
}

enum GhosttyVideoPosterGenerator {
    /// The still's long side at most, in pixels: enough to fill the 58 pt chip at 3x with a wide or tall frame.
    static let maxPixelDimension = 360
    /// How far in the still is taken, at most: past a first frame that is often black, near enough to the start.
    static let frameTime: TimeInterval = 0.5

    enum Failure: Error, Equatable {
        case noVideoTrack
        case noFrame
        case encoding

        var reason: String {
            switch self {
            case .noVideoTrack: "noVideoTrack"
            case .noFrame: "noFrame"
            case .encoding: "encoding"
            }
        }
    }

    /// The poster for the video at `url`, or nil when none can be made, which is logged with its reason alone: the
    /// chip then shows the video's file tile.
    static func posterIfPossible(for url: URL) async -> GhosttyVideoPoster? {
        do {
            return try await poster(for: url)
        } catch let failure as Failure {
            VoiceMuxLog.error(.ui, "attachment.videoPosterFailed", ["reason": failure.reason])
        } catch {
            let nsError = error as NSError
            VoiceMuxLog.error(
                .ui,
                "attachment.videoPosterFailed",
                ["reason": "unreadable", "domain": nsError.domain, "code": nsError.code]
            )
        }
        return nil
    }

    static func poster(for url: URL) async throws -> GhosttyVideoPoster {
        let asset = AVURLAsset(url: url)
        guard try await !asset.loadTracks(withMediaType: .video).isEmpty else { throw Failure.noVideoTrack }

        let duration = try await asset.load(.duration)
        let seconds = duration.isNumeric ? CMTimeGetSeconds(duration) : nil
        let time = CMTime(seconds: min(frameTime, (seconds ?? 0) / 2), preferredTimescale: 600)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelDimension, height: maxPixelDimension)
        let image: CGImage
        do {
            image = try await generator.image(at: time).image
        } catch {
            throw Failure.noFrame
        }
        guard let imageData = GhosttyAttachmentImagePreviewData.previewData(for: image) else {
            throw Failure.encoding
        }
        return GhosttyVideoPoster(imageData: imageData, duration: seconds)
    }
}
