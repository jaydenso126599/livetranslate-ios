import ReplayKit
import CoreMedia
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

    /// Convert an app-audio CMSampleBuffer (typically 44.1/48kHz stereo
    /// Float32 or Int16) to 16kHz mono PCM16 with linear resampling.
    private func convertToPCM16kMono(_ sampleBuffer: CMSampleBuffer) -> Data? {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc)
        else { lastNote = "noFormat"; return nil }
        let asbd = asbdPtr.pointee
        lastNote = "rate=\(Int(asbd.mSampleRate)) ch=\(asbd.mChannelsPerFrame) bits=\(asbd.mBitsPerChannel) flags=\(asbd.mFormatFlags)"
        let sourceRate = asbd.mSampleRate
        let channels = max(1, Int(asbd.mChannelsPerFrame))
        let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let isNonInterleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let bytesPerSample = max(1, Int(asbd.mBitsPerChannel) / 8)

        var blockBuffer: CMBlockBuffer?
        // Non-interleaved audio needs one AudioBuffer per channel; a
        // single-buffer list makes the call fail with ArrayTooSmall.
        let bufferListSize = MemoryLayout<AudioBufferList>.offset(
            of: \.mBuffers)! + channels * MemoryLayout<AudioBuffer>.size
        let rawList = UnsafeMutableRawPointer.allocate(
            byteCount: bufferListSize,
            alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawList.deallocate() }
        let ablPtr = rawList.bindMemory(to: AudioBufferList.self, capacity: 1)
        ablPtr.pointee.mNumberBuffers = UInt32(channels)
        let bufferListPtr = UnsafeMutableAudioBufferListPointer(ablPtr)
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer, bufferListSizeNeededOut: nil,
            bufferListOut: ablPtr,
            bufferListSize: bufferListSize,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: 0, blockBufferOut: &blockBuffer)
        guard status == noErr else { lastNote = "ablStatus=\(status)"; return nil }

        let buffers = bufferListPtr
        guard let first = buffers.first, let firstData = first.mData else { lastNote = "noData nbuf=\(buffers.count)"; return nil }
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
