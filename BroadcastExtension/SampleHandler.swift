import ReplayKit
import CoreMedia
import Foundation

/// Broadcast Upload Extension: receives app audio from ReplayKit, converts
/// it to 16kHz mono PCM16 and streams it to AssemblyAI. Runs in the
/// background while Jayden watches YouTube with Bluetooth earphones.
///
/// Memory: broadcast extensions get ~50MB. This handler keeps no queues
/// beyond a small pending buffer in the streamer and drops audio under
/// pressure instead of accumulating it.
final class SampleHandler: RPBroadcastSampleHandler {
    private var streamer: AssemblyAIStreamer?
    private var lastSoundAt = Date()
    private var silenceWarned = false
    private var startedAt = Date()

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        startedAt = Date()
        lastSoundAt = Date()
        silenceWarned = false
        let assembly = SharedStore.assemblyKey
        let deepl = SharedStore.deeplKey
        SharedStore.setBroadcasting(true)
        guard !assembly.isEmpty, !deepl.isEmpty else {
            SharedStore.setStatus("未有 API key：開「直播翻譯」app 登入同步或者填 key，再重新開始廣播")
            return
        }
        SharedStore.setSubtitle(zh: "", ja: "", status: "廣播開始，連接緊…")
        let streamer = AssemblyAIStreamer(assemblyKey: assembly, deeplKey: deepl)
        self.streamer = streamer
        streamer.start()
    }

    override func broadcastPaused() {
        SharedStore.setStatus("廣播暫停咗")
    }

    override func broadcastResumed() {
        SharedStore.setStatus("翻譯緊…")
        lastSoundAt = Date()
    }

    override func broadcastFinished() {
        streamer?.stop()
        streamer = nil
        SharedStore.setBroadcasting(false)
        SharedStore.setStatus("廣播已結束")
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer,
                                      with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .audioApp, let streamer else { return }
        guard let pcm = convertToPCM16kMono(sampleBuffer) else { return }
        checkSilence(pcm)
        streamer.send(pcm16: pcm)
    }

    // MARK: - Silence detection

    private func checkSilence(_ pcm: Data) {
        var sum: Double = 0
        let count = pcm.count / 2
        guard count > 0 else { return }
        pcm.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for i in 0..<count {
                let v = Double(samples[i]) / 32768.0
                sum += v * v
            }
        }
        let rms = (sum / Double(count)).squareRoot()
        if rms > 0.001 {
            lastSoundAt = Date()
            if silenceWarned {
                silenceWarned = false
                SharedStore.setStatus("翻譯緊…")
            }
        } else if !silenceWarned,
                  Date().timeIntervalSince(lastSoundAt) > 10,
                  Date().timeIntervalSince(startedAt) > 10 {
            silenceWarned = true
            SharedStore.setStatus("收唔到聲：YouTube 可能擋住廣播捉聲，試下播其他片，或者用手機版")
        }
    }

    // MARK: - Audio conversion

    /// Convert an app-audio CMSampleBuffer (typically 44.1/48kHz stereo
    /// Float32 or Int16) to 16kHz mono PCM16 with linear resampling.
    private func convertToPCM16kMono(_ sampleBuffer: CMSampleBuffer) -> Data? {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc)
        else { return nil }
        let asbd = asbdPtr.pointee
        let sourceRate = asbd.mSampleRate
        let channels = max(1, Int(asbd.mChannelsPerFrame))
        let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let isNonInterleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let bytesPerSample = max(1, Int(asbd.mBitsPerChannel) / 8)

        var blockBuffer: CMBlockBuffer?
        var bufferList = AudioBufferList()
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer, bufferListSizeNeededOut: nil,
            bufferListOut: &bufferList,
            bufferListSize: MemoryLayout<AudioBufferList>.size,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: 0, blockBufferOut: &blockBuffer)
        guard status == noErr else { return nil }

        let buffers = UnsafeMutableAudioBufferListPointer(&bufferList)
        guard let first = buffers.first, let firstData = first.mData else { return nil }
        let frames: Int
        if isNonInterleaved {
            frames = Int(first.mDataByteSize) / bytesPerSample
        } else {
            frames = Int(first.mDataByteSize) / (bytesPerSample * channels)
        }
        guard frames > 0 else { return nil }

        // Downmix to mono Float samples in [-1, 1].
        var mono = [Float](repeating: 0, count: frames)
        func sample(channel: Int, frame: Int) -> Float {
            let buffer = isNonInterleaved && channel < buffers.count
                ? buffers[channel] : first
            guard let base = buffer.mData else { return 0 }
            let index = isNonInterleaved ? frame : frame * channels + channel
            if isFloat {
                return base.assumingMemoryBound(to: Float.self)[index]
            } else if bytesPerSample == 2 {
                return Float(base.assumingMemoryBound(to: Int16.self)[index]) / 32768.0
            } else if bytesPerSample == 4 {
                return Float(base.assumingMemoryBound(to: Int32.self)[index])
                    / 2147483648.0
            }
            _ = firstData
            return 0
        }
        for frame in 0..<frames {
            var sum: Float = 0
            for ch in 0..<channels { sum += sample(channel: ch, frame: frame) }
            mono[frame] = sum / Float(channels)
        }

        // Linear resample to 16kHz and quantize to Int16.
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
