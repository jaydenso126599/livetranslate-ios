import AVKit
import UIKit

/// Picture-in-Picture subtitle window using AVSampleBufferDisplayLayer.
/// The app renders the current subtitle text into a pixel buffer and
/// enqueues it, so the PiP window floats over YouTube while the broadcast
/// extension captures audio in the background.
final class PiPSubtitleManager: NSObject, AVPictureInPictureSampleBufferPlaybackDelegate {
    private let displayLayer = AVSampleBufferDisplayLayer()
    private var pipController: AVPictureInPictureController?
    private var hostView: UIView?
    private var lastRendered = ""

    var isPossible: Bool { AVPictureInPictureController.isPictureInPictureSupported() }
    var isActive: Bool { pipController?.isPictureInPictureActive ?? false }

    func attach(to view: UIView) {
        guard hostView == nil else { return }
        hostView = view
        displayLayer.videoGravity = .resizeAspect
        displayLayer.frame = view.bounds
        view.layer.addSublayer(displayLayer)
        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayLayer, playbackDelegate: self)
        pipController = AVPictureInPictureController(contentSource: source)
        pipController?.canStartPictureInPictureAutomaticallyFromInline = false
        render(zh: "字幕會顯示喺呢度", ja: "")
    }

    func layout() {
        hostView?.layer.sublayers?.first { $0 === displayLayer }?.frame = hostView?.bounds ?? .zero
    }

    func start() {
        render(zh: SharedStore.subtitleZh.isEmpty ? "等緊字幕…" : SharedStore.subtitleZh,
               ja: SharedStore.subtitleJa)
        pipController?.startPictureInPicture()
    }

    func stop() { pipController?.stopPictureInPicture() }

    func update(zh: String, ja: String) {
        let key = zh + "|" + ja
        guard key != lastRendered else { return }
        lastRendered = key
        render(zh: zh.isEmpty ? "等緊字幕…" : zh, ja: ja)
    }

    private func render(zh: String, ja: String) {
        let size = CGSize(width: 1280, height: 360)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            UIColor.black.withAlphaComponent(0.85).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let zhStyle = NSMutableParagraphStyle()
            zhStyle.alignment = .center
            let zhAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 64),
                .foregroundColor: UIColor.white,
                .paragraphStyle: zhStyle,
            ]
            (zh as NSString).draw(
                in: CGRect(x: 40, y: 60, width: size.width - 80, height: 170),
                withAttributes: zhAttrs)
            if !ja.isEmpty {
                let jaAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 36),
                    .foregroundColor: UIColor.lightGray,
                    .paragraphStyle: zhStyle,
                ]
                (ja as NSString).draw(
                    in: CGRect(x: 40, y: 250, width: size.width - 80, height: 90),
                    withAttributes: jaAttrs)
            }
        }
        guard let buffer = makeSampleBuffer(from: image, size: size) else { return }
        if displayLayer.status == .failed { displayLayer.flush() }
        displayLayer.enqueue(buffer)
    }

    private func makeSampleBuffer(from image: UIImage, size: CGSize) -> CMSampleBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        guard CVPixelBufferCreate(kCFAllocatorDefault, Int(size.width), Int(size.height),
                                  kCVPixelFormatType_32ARGB, attrs as CFDictionary,
                                  &pixelBuffer) == kCVReturnSuccess,
              let pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(pixelBuffer),
            width: Int(size.width), height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue),
              let cgImage = image.cgImage else { return nil }
        context.draw(cgImage, in: CGRect(origin: .zero, size: size))

        var formatDescription: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDescription) == noErr,
              let formatDescription else { return nil }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
            formatDescription: formatDescription, sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer) == noErr else { return nil }
        if let sampleBuffer,
           let attachments = CMSampleBufferGetSampleAttachmentsArray(
               sampleBuffer, createIfNecessary: true) as? [NSMutableDictionary],
           let first = attachments.first {
            first[kCMSampleAttachmentKey_DisplayImmediately as String] = true
        }
        return sampleBuffer
    }

    // MARK: - AVPictureInPictureSampleBufferPlaybackDelegate

    func pictureInPictureControllerTimeRangeForPlayback(
        _ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(
        _ controller: AVPictureInPictureController) -> Bool { false }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        setPlaying playing: Bool) {}

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime) async {}
}
