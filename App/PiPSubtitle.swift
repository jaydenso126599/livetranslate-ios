import AVKit
import AVFoundation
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
    private var lastZh = ""
    private var lastJa = ""

    var isPossible: Bool { AVPictureInPictureController.isPictureInPictureSupported() }
    var isActive: Bool { pipController?.isPictureInPictureActive ?? false }

    func attach(to view: UIView) {
        guard hostView == nil else { return }
        hostView = view
        displayLayer.videoGravity = .resizeAspect
        displayLayer.frame = view.bounds
        view.layer.addSublayer(displayLayer)
        // Without a running timebase the layer never presents frames
        // (PiP stays black) even though buffers are enqueued.
        var timebase: CMTimebase?
        CMTimebaseCreateWithSourceClock(
            allocator: kCFAllocatorDefault,
            sourceClock: CMClockGetHostTimeClock(),
            timebaseOut: &timebase)
        if let timebase {
            CMTimebaseSetTime(timebase, time: CMClockGetTime(CMClockGetHostTimeClock()))
            CMTimebaseSetRate(timebase, rate: 1.0)
            displayLayer.controlTimebase = timebase
        }
        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayLayer, playbackDelegate: self)
        pipController = AVPictureInPictureController(contentSource: source)
        pipController?.canStartPictureInPictureAutomaticallyFromInline = false
        render(zh: "字幕會顯示喺呢度", ja: "")
    }

    func layout() {
        hostView?.layer.sublayers?.first { $0 === displayLayer }?.frame = hostView?.bounds ?? .zero
    }

    private var silentPlayer: AVAudioPlayer?

    private var refreshTimer: Timer?

    func start() {
        render(zh: lastZh.isEmpty ? "等緊字幕…" : lastZh, ja: lastJa)
        startSilentKeepAlive()
        pipController?.startPictureInPicture()
        // Re-enqueue the current frame periodically so PiP always has a
        // fresh buffer to present.
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.render(zh: self.lastZh.isEmpty ? "等緊字幕…" : self.lastZh, ja: self.lastJa)
        }
    }

    func stop() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        silentPlayer?.stop()
        silentPlayer = nil
        pipController?.stopPictureInPicture()
    }

    /// Silent looping audio (mixed with YouTube) keeps the app and its
    /// localhost audio server alive while PiP floats over YouTube.
    private func startSilentKeepAlive() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, options: [.mixWithOthers])
            try session.setActive(true)
            // 1 second of silence, 16kHz mono 16-bit WAV.
            var wav = Data()
            let sampleRate: UInt32 = 16000
            let dataSize: UInt32 = sampleRate * 2
            func appendLE<T: FixedWidthInteger>(_ v: T) {
                var x = v.littleEndian
                withUnsafeBytes(of: &x) { wav.append(contentsOf: $0) }
            }
            wav.append(Data("RIFF".utf8)); appendLE(UInt32(36) + dataSize)
            wav.append(Data("WAVEfmt ".utf8)); appendLE(UInt32(16))
            appendLE(UInt16(1)); appendLE(UInt16(1)); appendLE(sampleRate)
            appendLE(sampleRate * 2); appendLE(UInt16(2)); appendLE(UInt16(16))
            wav.append(Data("data".utf8)); appendLE(dataSize)
            wav.append(Data(count: Int(dataSize)))
            silentPlayer = try AVAudioPlayer(data: wav)
            silentPlayer?.numberOfLoops = -1
            silentPlayer?.volume = 0
            silentPlayer?.play()
        } catch {
            // PiP alone may still keep us alive; audio keep-alive is a bonus.
        }
    }

    func update(zh: String, ja: String) {
        lastZh = zh
        lastJa = ja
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
        // Duration must cover the gap until the next frame: with 1/30s
        // the layer showed each subtitle for 33ms then went black.
        var timing = CMSampleTimingInfo(
            duration: CMTime(seconds: 10, preferredTimescale: 600),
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
