import CoreAudio
import Darwin

/// What the sound thread and the rest of the app share about one app's sound: a few plain numbers.
///
/// The sound thread must never wait, so there are no locks and no objects here, only memory both sides read and
/// write. Each number is written whole or not at all, which is all that is needed. The memory is never given
/// back: a line is a few bytes and there is one for each app that was ever listed.
final class Line {
    struct Raw {
        /// The strength the sound should be played at.
        let gain: UnsafeMutablePointer<Float>
        /// The strength it is being played at just now, on its way to `gain`. The sound thread's own.
        let current: UnsafeMutablePointer<Float>
        /// The loudest sample taken in since somebody last looked, before the gain.
        let peak: UnsafeMutablePointer<Float>
        /// Play nothing: the sound is only being watched.
        let silent: UnsafeMutablePointer<Bool>
        /// How many frames have been handled, so a check can tell the thread is alive.
        let frames: UnsafeMutablePointer<Int>
    }

    let raw: Raw

    init() {
        func make<T>(_ value: T) -> UnsafeMutablePointer<T> {
            let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
            pointer.initialize(to: value)
            return pointer
        }
        raw = Raw(gain: make(1), current: make(1), peak: make(0), silent: make(false), frames: make(0))
    }

    var gain: Float {
        get { raw.gain.pointee }
        set { raw.gain.pointee = min(max(newValue, 0), 4) }
    }

    var silent: Bool {
        get { raw.silent.pointee }
        set { raw.silent.pointee = newValue }
    }

    var frames: Int { raw.frames.pointee }

    /// The loudest sample since the last call, from 0 to 1 and beyond.
    func takePeak() -> Float {
        let peak = raw.peak.pointee
        raw.peak.pointee = 0
        return peak
    }

    /// Starts the next stretch of sound at the wanted strength, with no glide from an old one.
    func settle() {
        raw.current.pointee = raw.gain.pointee
    }
}

/// The work done on each small piece of sound. Runs on the sound thread: no memory is asked for, nothing waits.
enum DSP {
    /// Keeps a raised sound inside what a speaker can be sent: untouched up to three quarters of full, then
    /// bent over smoothly so that nothing ever passes full.
    @inline(__always)
    static func softClip(_ x: Float) -> Float {
        let a = abs(x)
        guard a > 0.75 else { return x }
        let bent = 0.75 + 0.25 * tanhf((a - 0.75) / 0.25)
        return x < 0 ? -bent : bent
    }

    /// Copies the tapped sound in `ins` to `outs` at the line's strength, gliding to a new strength over the
    /// piece so a moved slider makes no click. The first two channels of the output get left and right; a
    /// one-channel output gets both mixed; any further channels are silent.
    static func render(ins: UnsafeMutableAudioBufferListPointer?, outs: UnsafeMutableAudioBufferListPointer, line: Line.Raw) {
        var left: UnsafePointer<Float>?
        var right: UnsafePointer<Float>?
        var leftStride = 1, rightStride = 1
        var frames = 0
        if let ins, ins.count > 0, let data = ins[0].mData {
            let channels = max(Int(ins[0].mNumberChannels), 1)
            frames = Int(ins[0].mDataByteSize) / (4 * channels)
            let first = UnsafePointer(data.assumingMemoryBound(to: Float.self))
            left = first
            leftStride = channels
            if channels >= 2 {
                right = first + 1
                rightStride = channels
            } else if ins.count > 1, let second = ins[1].mData {
                let other = max(Int(ins[1].mNumberChannels), 1)
                right = UnsafePointer(second.assumingMemoryBound(to: Float.self))
                rightStride = other
                frames = min(frames, Int(ins[1].mDataByteSize) / (4 * other))
            } else {
                right = first
                rightStride = channels
            }
        }

        if let left, let right, frames > 0 {
            var peak: Float = 0
            for i in 0..<frames {
                let l = abs(left[i * leftStride]), r = abs(right[i * rightStride])
                if l > peak { peak = l }
                if r > peak { peak = r }
            }
            if peak > line.peak.pointee { line.peak.pointee = peak }
        }

        let from = line.current.pointee
        let to = line.gain.pointee
        let quiet = line.silent.pointee || left == nil || frames == 0
        let step = frames > 0 ? (to - from) / Float(frames) : 0
        let limit = max(from, to) > 1

        var total = 0
        for out in outs { total += max(Int(out.mNumberChannels), 1) }
        var base = 0
        for out in outs {
            let channels = max(Int(out.mNumberChannels), 1)
            defer { base += channels }
            guard let data = out.mData else { continue }
            let room = Int(out.mDataByteSize) / (4 * channels)
            let target = data.assumingMemoryBound(to: Float.self)
            guard !quiet, let left, let right else {
                memset(data, 0, Int(out.mDataByteSize))
                continue
            }
            let count = min(frames, room)
            for channel in 0..<channels {
                let index = base + channel
                if total == 1 {
                    for i in 0..<count {
                        var v = (left[i * leftStride] + right[i * rightStride]) * 0.5 * (from + step * Float(i))
                        if limit { v = softClip(v) }
                        target[i * channels + channel] = v
                    }
                } else if index < 2 {
                    let source = index == 0 ? left : right
                    let stride = index == 0 ? leftStride : rightStride
                    for i in 0..<count {
                        var v = source[i * stride] * (from + step * Float(i))
                        if limit { v = softClip(v) }
                        target[i * channels + channel] = v
                    }
                } else {
                    for i in 0..<count { target[i * channels + channel] = 0 }
                }
            }
            if room > count { memset(target + count * channels, 0, (room - count) * channels * 4) }
        }
        line.current.pointee = to
        line.frames.pointee &+= frames
    }

    /// How far along a meter a peak reaches, from 0 to 1: the bottom is 48 dB under full.
    static func meter(_ peak: Float) -> Double {
        guard peak > 0 else { return 0 }
        let db = 20 * log10(Double(peak))
        return min(max((db + 48) / 48, 0), 1)
    }
}
