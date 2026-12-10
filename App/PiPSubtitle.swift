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
    private var enqueueCount = 0
    var onDebug: ((String) -> Void)?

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
        // Enqueue frames continuously (10fps) while PiP is active: the
        // display layer only presents buffers whose timestamps the
        // timebase reaches, so a steady stream keeps the window live.
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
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
        // Taller frame so the PiP window itself is bigger, with larger
        // type to match.
        let size = CGSize(width: 1280, height: 520)
        guard let buffer = makeSampleBuffer(zh: zh, ja: ja, size: size) else {
            onDebug?("pip makeBuffer failed")
            return
        }
        if displayLayer.status == .failed { displayLayer.flush() }
        displayLayer.enqueue(buffer)
        enqueueCount += 1
        if enqueueCount % 20 == 0 {
            let err = displayLayer.error?.localizedDescription ?? "none"
            onDebug?("pip enq=\(enqueueCount) status=\(displayLayer.status.rawValue) err=\(err) active=\(isActive)")
        }
    }

    /// Draw text directly into the pixel buffer (no UIImage round-trip,
    /// which produced black frames) and report a centre-pixel sample.
    private func makeSampleBuffer(zh: String, ja: String, size: CGSize) -> CMSampleBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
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
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Big.rawValue)
        else { return nil }
        // Flip to UIKit-style top-left coordinates for text drawing.
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        UIColor.black.setFill()
        UIRectFill(CGRect(origin: .zero, size: size))
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        (zh as NSString).draw(
            in: CGRect(x: 40, y: 60, width: size.width - 80, height: 280),
            withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 84),
                .foregroundColor: UIColor.white,
                .paragraphStyle: style,
            ])
        if !ja.isEmpty {
            (ja as NSString).draw(
                in: CGRect(x: 40, y: 370, width: size.width - 80, height: 120),
                withAttributes: [
                    .font: UIFont.systemFont(ofSize: 46),
                    .foregroundColor: UIColor.lightGray,
                    .paragraphStyle: style,
                ])
        }
        UIGraphicsPopContext()
        if enqueueCount % 20 == 0,
           let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
            let row = CVPixelBufferGetBytesPerRow(pixelBuffer)
            let p = base.advanced(by: row * 120 + 640 * 4)
                .assumingMemoryBound(to: UInt8.self)
            onDebug?("pip px=\(p[0]),\(p[1]),\(p[2]),\(p[3]) enq=\(enqueueCount)")
        }

        var formatDescription: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDescription) == noErr,
              let formatDescription else { return nil }
        // Timestamp slightly in the past on the layer's own timebase so
        // the frame is due immediately.
        let now: CMTime
        if let timebase = displayLayer.controlTimebase {
            now = CMTimebaseGetTime(timebase)
        } else {
            now = CMClockGetTime(CMClockGetHostTimeClock())
        }
        var timing = CMSampleTimingInfo(
            duration: CMTime(seconds: 1, preferredTimescale: 600),
            presentationTimeStamp: CMTimeSubtract(now, CMTime(seconds: 0.05, preferredTimescale: 600)),
            decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
            formatDescription: formatDescription, sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer) == noErr else { return nil }
        if let sampleBuffer,
           let attachments = CMSampleBufferGetSampleAttachmentsArray(
               sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let first = unsafeBitCast(
                CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                first,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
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
