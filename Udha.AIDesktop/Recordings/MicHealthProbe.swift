import Foundation
import CoreMedia
import AudioToolbox

/// Measures the mic samples a capture source is handed, before the writer
/// sees them — the measurement that separates "the mic is delivering rubbish"
/// from "we wrote it down wrong", which are indistinguishable in the finished
/// file.
///
/// Two readings per take:
/// - the format and the level over the first second, always logged. A dead
///   take shows rms 0 here.
/// - after that, half-second windows watched for the static signature: a
///   level around 0.3 with lag-1 autocorrelation near 0.4, where speech and
///   room tone sit above 0.8. The 2026-10-26 take was clean for its first two
///   seconds and then turned to exactly that, so the first second alone can't
///   see it. Logged once, as an error.
///
/// Reads the first channel only, from 16-, 24- or 32-bit int or Float32,
/// interleaved or not — AVCaptureSession is pinned to 16-bit interleaved, and
/// ScreenCaptureKit hands over whatever the device speaks: the Shure MV6
/// arrives as packed 24-bit int, which this used to skip, so on screen takes
/// the probe logged nothing at all and the 2026-10-29 static take went
/// unnoticed for thirteen minutes.
///
/// The static reading also posts `.udhaRecordingMicStatic` (main queue), so
/// the recording UI can stop you mid-take rather than after the render.
///
/// A class with its own lock so a source can hold one per take and swap it on
/// restart; sample callbacks arrive on the source's queue.
final class MicHealthProbe: @unchecked Sendable {
    private let source: String
    private let lock = NSLock()
    private var firstSecondSamples = 0
    private var firstSecondSumSquares = 0.0
    private var loggedFirstSecond = false
    private var warnedNoise = false
    private var window = Window()

    init(source: String) {
        self.source = source
    }

    func observe(_ sample: CMSampleBuffer) {
        guard !lock.withLock({ warnedNoise }),
              let format = CMSampleBufferGetFormatDescription(sample),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              let values = Self.firstChannel(of: sample, asbd: asbd), !values.isEmpty else { return }

        var firstSecondLine: String?
        var noiseLine: String?
        lock.withLock {
            if !loggedFirstSecond {
                for v in values { firstSecondSumSquares += v * v }
                firstSecondSamples += values.count
                if firstSecondSamples >= Int(asbd.mSampleRate) {
                    loggedFirstSecond = true
                    let rms = (firstSecondSumSquares / Double(firstSecondSamples)).squareRoot()
                    firstSecondLine = "\(source): mic format \(Self.describe(asbd)) — first second rms=\(String(format: "%.4f", rms))"
                }
                return
            }
            guard let reading = window.add(values, sampleRate: asbd.mSampleRate) else { return }
            if reading.rms > 0.15 && reading.lag1 < 0.6 {
                warnedNoise = true
                noiseLine = "\(source): mic samples look like static from \(String(format: "%.0f", reading.endSeconds))s — rms=\(String(format: "%.3f", reading.rms)) lag1=\(String(format: "%.2f", reading.lag1)) (noise arriving from capture, not the encoder)"
            }
        }
        if let firstSecondLine { Log.recording.info("\(firstSecondLine)") }
        if let noiseLine {
            Log.recording.error("\(noiseLine)")
            let source = self.source
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .udhaRecordingMicStatic, object: nil,
                                                userInfo: ["source": source])
            }
        }
    }

    private static func describe(_ asbd: AudioStreamBasicDescription) -> String {
        let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let interleaving = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0 ? "non-interleaved" : "interleaved"
        return "\(Int(asbd.mSampleRate))Hz \(asbd.mChannelsPerFrame)ch \(asbd.mBitsPerChannel)bit \(isFloat ? "float" : "int") \(interleaving)"
    }

    /// The first channel as doubles in -1…1, or nil for a layout this doesn't
    /// read (anything but 16/24/32-bit int or 32-bit float, little-endian).
    private static func firstChannel(of sample: CMSampleBuffer, asbd: AudioStreamBasicDescription) -> [Double]? {
        let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        guard asbd.mFormatFlags & kAudioFormatFlagIsBigEndian == 0 else { return nil }
        let nonInterleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let channels = max(1, Int(asbd.mChannelsPerFrame))
        // Bytes per sample from the frame size, not the bit depth: 24-bit
        // audio can be packed in 3 bytes or carried high-aligned in 4.
        let frameBytes = Int(asbd.mBytesPerFrame)
        let bytes = nonInterleaved ? frameBytes : frameBytes / channels
        guard (isFloat && bytes == 4) || (!isFloat && (2...4).contains(bytes)) else { return nil }
        let stride = nonInterleaved ? 1 : channels
        let bits = Int(asbd.mBitsPerChannel)
        let highAligned = asbd.mFormatFlags & kAudioFormatFlagIsAlignedHigh != 0

        var blockBuffer: CMBlockBuffer?
        var sizeNeeded = 0
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sample, bufferListSizeNeededOut: &sizeNeeded, bufferListOut: nil, bufferListSize: 0,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: nil
        ) == noErr else { return nil }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: sizeNeeded, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let list = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sample, bufferListSizeNeededOut: nil, bufferListOut: list, bufferListSize: sizeNeeded,
            blockBufferAllocator: kCFAllocatorDefault, blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment, blockBufferOut: &blockBuffer
        ) == noErr else { return nil }

        let buffers = UnsafeMutableAudioBufferListPointer(list)
        guard let first = buffers.first, let data = first.mData else { return nil }
        let frames = Int(first.mDataByteSize) / (bytes * stride)
        var out = [Double]()
        out.reserveCapacity(frames)
        if isFloat {
            let p = data.bindMemory(to: Float.self, capacity: frames * stride)
            for i in 0..<frames { out.append(Double(p[i * stride])) }
        } else if bytes == 2 {
            let p = data.bindMemory(to: Int16.self, capacity: frames * stride)
            for i in 0..<frames { out.append(Double(p[i * stride]) / 32768.0) }
        } else if bytes == 3 {
            let p = data.bindMemory(to: UInt8.self, capacity: frames * stride * 3)
            for i in 0..<frames {
                let o = i * stride * 3
                // Little-endian 24-bit, sign-extended through the top byte.
                let v = Int32(bitPattern: UInt32(p[o]) << 8 | UInt32(p[o + 1]) << 16 | UInt32(p[o + 2]) << 24) >> 8
                out.append(Double(v) / 8_388_608.0)
            }
        } else {
            // A 4-byte container: full 32-bit, or fewer bits low-aligned
            // unless the high-aligned flag says otherwise.
            let p = data.bindMemory(to: Int32.self, capacity: frames * stride)
            let scale = (bits >= 32 || highAligned) ? 2_147_483_648.0 : Double(1 << (bits - 1))
            for i in 0..<frames { out.append(Double(p[i * stride]) / scale) }
        }
        return out
    }

    /// Half-second windows reduced to level and lag-1 autocorrelation.
    private struct Window {
        struct Reading {
            var rms: Double
            var lag1: Double
            var endSeconds: Double
        }

        private var count = 0
        private var total = 0
        private var sum = 0.0
        private var sumSquares = 0.0
        private var sumProducts = 0.0
        private var previous: Double?

        mutating func add(_ values: [Double], sampleRate: Double) -> Reading? {
            let length = max(1, Int(sampleRate / 2))
            var reading: Reading?
            for v in values {
                if let previous { sumProducts += previous * v }
                previous = v
                sum += v
                sumSquares += v * v
                count += 1
                total += 1
                if count == length {
                    let n = Double(count)
                    let mean = sum / n
                    let variance = sumSquares / n - mean * mean
                    let lag1 = variance > 0 ? (sumProducts / n - mean * mean) / variance : 1
                    reading = Reading(rms: (sumSquares / n).squareRoot(), lag1: lag1,
                                      endSeconds: 1 + Double(total) / sampleRate)
                    count = 0; sum = 0; sumSquares = 0; sumProducts = 0
                }
            }
            return reading
        }
    }
}

extension Notification.Name {
    /// A capture source's mic samples turned to static mid-take. Posted once
    /// per take, on the main queue; `userInfo["source"]` names the source.
    static let udhaRecordingMicStatic = Notification.Name("udhaRecordingMicStatic")
}
