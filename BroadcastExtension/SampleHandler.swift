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
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let format = AVAudioFormat(cmAudioFormatDescription: formatDesc)
        else { lastNote = "noFormat"; return nil }
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frames > 0 else { lastNote = "noFrames"; return nil }
        lastNote = "rate=\(Int(format.sampleRate)) ch=\(format.channelCount) fmt=\(format.commonFormat.rawValue) inter=\(format.isInterleaved)"

        guard let pcmBuffer = AVAudioPCMBuffer(
            pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))
        else { lastNote = "noPCMBuffer"; return nil }
        pcmBuffer.frameLength = AVAudioFrameCount(frames)
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer, at: 0, frameCount: Int32(frames),
            into: pcmBuffer.mutableAudioBufferList)
        guard status == noErr else { lastNote = "copyStatus=\(status)"; return nil }

        // Downmix to mono Float samples in [-1, 1].
        let channels = Int(format.channelCount)
        var mono = [Float](repeating: 0, count: frames)
        if let floatData = pcmBuffer.floatChannelData {
            for frame in 0..<frames {
                var sum: Float = 0
                for ch in 0..<channels { sum += floatData[ch][frame] }
                mono[frame] = sum / Float(channels)
            }
        } else if let int16Data = pcmBuffer.int16ChannelData {
            for frame in 0..<frames {
                var sum: Float = 0
                for ch in 0..<channels {
                    sum += Float(int16Data[ch][frame]) / 32768.0
                }
                mono[frame] = sum / Float(channels)
            }
        } else if let int32Data = pcmBuffer.int32ChannelData {
            for frame in 0..<frames {
                var sum: Float = 0
                for ch in 0..<channels {
                    sum += Float(int32Data[ch][frame]) / 2147483648.0
                }
                mono[frame] = sum / Float(channels)
            }
        } else {
            lastNote = "noChannelData fmt=\(format.commonFormat.rawValue)"
            return nil
        }

        // Linear resample to 16kHz and quantize to Int16.
        let sourceRate = format.sampleRate
        let targetRate = 16000.0
        let outFrames = Int(Double(frames) * targetRate / sourceRate)
        guard outFrames > 0 else { return nil }
        var out = Data(capacity: outFrames * 2)
        let ratio = sourceRate / targetRate
        for i in 0..<outFrames {
            let pos = Double(i) * ratio
            let idx = Int(pos)
            let frac = Float(pos - Double(idx))
            let a = mono[min(idx, frames - 1)]
            let b = mono[min(idx + 1, frames - 1)]
            let v = a + (b - a) * frac
            let clamped = max(-1.0, min(1.0, v))
            var int16 = Int16(clamped * 32767.0).littleEndian
            withUnsafeBytes(of: &int16) { out.append(contentsOf: $0) }
        }
        return out
    }
}
