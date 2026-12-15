import CoreGraphics
import Foundation
import ImageIO
import os.log
import FoundationToolbox
import Vision

/// Recognizes the lines of text on a screenshot. Sessions take one so tests can replace Vision.
package protocol TextRecognizing: Sendable {
    /// The lines of text on `screenshot`, top to bottom and left to right, with frames in its pixels.
    func recognizeText(in screenshot: Screenshot, languages: [Locale.Language]) async throws -> [RecognizedText]
}

/// Recognizes text with Vision's `RecognizeTextRequest` at the accurate level.
///
/// Screenshots whose short side is under ``upscalingThreshold`` pixels (the @2x iPhones, such as the 828 × 1792
/// iPhone 11) are read at twice their size: on such a screenshot Vision misreads some short Chinese labels
/// and is less sure of others, and doubling the size fixes both. Frames are always in the original
/// screenshot's pixels.
@Loggable(subsystem: loggingSubsystem)
package struct VisionTextRecognizer: TextRecognizing {
    /// Screenshots with a shorter side than this many pixels are upscaled before recognition.
    package static let upscalingThreshold = 1000
    /// How much a small screenshot is upscaled.
    package static let upscalingFactor = 2

    package init() {}

    package func recognizeText(in screenshot: Screenshot, languages: [Locale.Language]) async throws -> [RecognizedText] {
        let image = try Self.imageForRecognition(from: screenshot)
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        let start = ContinuousClock.now
        let observations: [RecognizedTextObservation]
        do {
            observations = try await request.perform(on: image)
        } catch {
            throw DeviceUseError(.textRecognitionFailed, "Vision could not recognize text on the screenshot: \(error)")
        }
        let elapsed = ContinuousClock.now - start
        // Vision's boxes are fractions of the image, so measuring them against the original size undoes the
        // upscaling.
        let originalSize = CGSize(width: screenshot.pixelWidth, height: screenshot.pixelHeight)
        let lines = observations.compactMap { observation -> RecognizedText? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return RecognizedText(
                string: candidate.string,
                confidence: Double(candidate.confidence),
                frame: observation.boundingBox.toImageCoordinates(originalSize, origin: .upperLeft))
        }
        #log(.info, "Recognized \(lines.count) lines on a \(screenshot.pixelWidth) × \(screenshot.pixelHeight) screenshot in \(elapsed.description, privacy: .public)")
        return lines.sortedInReadingOrder()
    }

    /// The image Vision reads for `screenshot`: the screenshot itself, or twice its size when its short side
    /// is under ``upscalingThreshold`` pixels.
    package static func imageForRecognition(from screenshot: Screenshot) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(screenshot.pngRepresentation as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            throw DeviceUseError(.textRecognitionFailed, "The screenshot is not an image that can be read.")
        }
        guard min(image.width, image.height) < upscalingThreshold else { return image }
        let width = image.width * upscalingFactor
        let height = image.height * upscalingFactor
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else {
            throw DeviceUseError(.textRecognitionFailed, "Could not make a \(width) × \(height) image to upscale the screenshot into.")
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let upscaledImage = context.makeImage() else {
            throw DeviceUseError(.textRecognitionFailed, "Could not upscale the screenshot.")
        }
        return upscaledImage
    }
}

extension Array<RecognizedText> {
    /// The lines top to bottom, and left to right within a row.
    ///
    /// Lines whose middles are less than half a line apart vertically count as one row, so labels on one row
    /// of icons whose boxes differ by a few pixels still come left to right.
    package func sortedInReadingOrder() -> [RecognizedText] {
        let topToBottom = sorted { $0.frame.midY < $1.frame.midY }
        var rows: [[RecognizedText]] = []
        for line in topToBottom {
            if let firstOfRow = rows.last?.first,
               line.frame.midY - firstOfRow.frame.midY < Swift.min(line.frame.height, firstOfRow.frame.height) / 2 {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
        return rows.flatMap { row in row.sorted { $0.frame.minX < $1.frame.minX } }
    }
}
