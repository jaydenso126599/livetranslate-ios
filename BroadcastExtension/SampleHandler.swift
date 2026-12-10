import ReplayKit
import CoreMedia
import AVFoundation
import Foundation

/// Broadcast Upload Extension: receives app audio from ReplayKit, converts
/// it to 16kHz mono PCM16 and forwards it to the main app over localhost.
/// The app runs ASR + translation (App Groups are unreliable under
/// SideStore free signing, so no shared container is used).
final class SampleHandler: RPBroadcastSampleHandler {
    private var client: LocalAudioClient?
    private var totalBuffers = 0
    private var audioBuffers = 0
    private var convertOK = 0
    private var lastNote = "start"
    private var converter: AVAudioConverter?
    private var converterSourceFormat: AVAudioFormat?
    private var outBuffer: AVAudioPCMBuffer?
    private var inBuffer: AVAudioPCMBuffer?
    private var inBufferFormat: AVAudioFormat?

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        let client = LocalAudioClient()
        self.client = client
        client.start()
    }

    override func broadcastPaused() {}

    override func broadcastResumed() {}

    override func broadcastFinished() {
        client?.stop()
        client = nil
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer,
                                      with sampleBufferType: RPSampleBufferType) {
        totalBuffers += 1
        if totalBuffers % 100 == 0 { sendStats() }
        guard sampleBufferType == .audioApp, let client else { return }
        audioBuffers += 1
        guard let pcm = convertToPCM16kMono(sampleBuffer) else {
            if audioBuffers % 20 == 0 { sendStats() }
            return
        }
        convertOK += 1
        client.send(pcm: pcm)
    }

    private func sendStats() {
        client?.sendStats("ext total=\(totalBuffers) audio=\(audioBuffers) ok=\(convertOK) \(lastNote)")
    }

    // MARK: - Audio conversion

    /// Convert an app-audio CMSampleBuffer to 16kHz mono PCM16.
    /// Uses CMSampleBufferCopyPCMDataIntoAudioBufferList into an
    /// AVAudioPCMBuffer (the retained-block-buffer list call returned
    /// -12737 on device).
    private func convertToPCM16kMono(_ sampleBuffer: CMSampleBuffer) -> Data? {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer)
        else { lastNote = "noFormat"; return nil }
        let format = AVAudioFormat(cmAudioFormatDescription: formatDesc)
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frames > 0 else { lastNote = "noFrames"; return nil }
        lastNote = "rate=\(Int(format.sampleRate)) ch=\(format.channelCount) fmt=\(format.commonFormat.rawValue) inter=\(format.isInterleaved)"

        // Reuse one input buffer: allocating per sample buffer churns
        // memory inside the 50MB extension limit.
        if inBuffer == nil || inBufferFormat != format
            || (inBuffer?.frameCapacity ?? 0) < AVAudioFrameCount(frames) {
            inBuffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: max(AVAudioFrameCount(frames), 4096))
            inBufferFormat = format
        }
        guard let pcmBuffer = inBuffer
        else { lastNote = "noPCMBuffer"; return nil }
        pcmBuffer.frameLength = AVAudioFrameCount(frames)
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer, at: 0, frameCount: Int32(frames),
            into: pcmBuffer.mutableAudioBufferList)
        guard status == noErr else { lastNote = "copyStatus=\(status)"; return nil }

        // Convert to 16kHz mono Float32 (non-interleaved) with a
        // persistent AVAudioConverter. Manual channel indexing broke on
        // interleaved stereo (wrong stride -> double-speed audio), and
        // creating a converter per buffer both loses resampler state
        // and churns memory in the 50MB extension limit.
        if converter == nil || converterSourceFormat != format {
            guard let targetFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: 16000,
                channels: 1, interleaved: false),
                let newConverter = AVAudioConverter(from: format, to: targetFormat)
            else { lastNote = "noConverter"; return nil }
            converter = newConverter
            converterSourceFormat = format
            outBuffer = AVAudioPCMBuffer(
                pcmFormat: targetFormat, frameCapacity: 8192)
        }
        guard let converter, let outBuffer
        else { lastNote = "noOutBuffer"; return nil }
        outBuffer.frameLength = 0
        var supplied = false
        var convError: NSError?
        let convStatus = converter.convert(to: outBuffer, error: &convError) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return pcmBuffer
        }
        guard convStatus != .error, let samples = outBuffer.floatChannelData?[0]
        else {
            lastNote = "convErr=\(convError?.localizedDescription ?? "\(convStatus.rawValue)")"
            return nil
        }
        let outFrames = Int(outBuffer.frameLength)
        guard outFrames > 0 else { lastNote = "convEmpty"; return nil }
        var int16s = [Int16](repeating: 0, count: outFrames)
        for i in 0..<outFrames {
            let clamped = max(-1.0, min(1.0, samples[i]))
            int16s[i] = Int16(clamped * 32767.0).littleEndian
        }
        return int16s.withUnsafeBytes { Data($0) }
    }
}
