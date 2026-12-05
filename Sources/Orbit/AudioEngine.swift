import Foundation
import AppKit
import Accelerate
import ScreenCaptureKit
import CoreMedia
import CoreAudio
import Combine

/// Captures the Mac's system audio output (ScreenCaptureKit, macOS 13+) and turns it into
/// smoothed, log-spaced frequency bands for the visualizer. Audio is analysed in memory only;
/// nothing is recorded or sent anywhere.
final class AudioEngine: NSObject, ObservableObject, SCStreamOutput, SCStreamDelegate {
    static let shared = AudioEngine()

    enum Status: Equatable { case starting, live, needsPermission, failed(String) }
    @Published private(set) var status: Status = .starting

    static let bandCount = 64
    private let fftSize = 2048
    private let log2n: vDSP_Length = 11
    private var fftSetup: FFTSetup?
    private var window: [Float]
    private var ring: [Float]
    private var ringFilled = 0
    private var sampleRate: Double = 48000

    private let lock = NSLock()
    private var smoothed = [Float](repeating: 0, count: AudioEngine.bandCount)
    private var peakDb: Float = -30
    private var lastAudio: CFTimeInterval = 0
    private var lastBuffer: CFTimeInterval = 0
    private var sensitivity: Float = 1

    private var scStream: SCStream?
    private let audioQueue = DispatchQueue(label: "orbit.audio", qos: .userInteractive)
    private let videoQueue = DispatchQueue(label: "orbit.video", qos: .background)
    private var retryTimer: Timer?
    private var cancellables = Set<AnyCancellable>()

    // Fallback animation state (used when capture is unavailable).
    private var simValues = [Float](repeating: 0, count: AudioEngine.bandCount)

    private override init() {
        window = [Float](repeating: 0, count: 2048)
        ring = [Float](repeating: 0, count: 2048)
        super.init()
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
        Settings.shared.$sensitivity
            .sink { [weak self] v in self?.sensitivity = Float(v) }
            .store(in: &cancellables)
    }

    // MARK: - Lifecycle

    func start() {
        guard scStream == nil else { return }
        // Check silently first so we never nag with repeated system prompts.
        if !CGPreflightScreenCaptureAccess() {
            if !UserDefaults.standard.bool(forKey: "askedAudioPermission") {
                UserDefaults.standard.set(true, forKey: "askedAudioPermission")
                _ = CGRequestScreenCaptureAccess()      // shows the macOS prompt once
            }
            status = .needsPermission
            scheduleRetry()
            return
        }
        status = .starting
        Task { await self.startCapture() }
    }

    /// Explicit request from the Settings button.
    func requestPermission() {
        if !CGRequestScreenCaptureAccess() { AudioEngine.openPermissionSettings() }
        start()
    }

    private func startCapture() async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first else {
                await setStatus(.failed("No display found"))
                return
            }
            let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.capturesAudio = true
            config.excludesCurrentProcessAudio = true
            config.sampleRate = 48000
            config.channelCount = 2
            // We only want audio; keep the video side as cheap as possible.
            config.width = 2
            config.height = 2
            config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            config.showsCursor = false

            let s = SCStream(filter: filter, configuration: config, delegate: self)
            try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
            try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
            try await s.startCapture()
            scStream = s
            await setStatus(.live)
        } catch {
            scStream = nil
            await setStatus(.needsPermission)
            scheduleRetry()
        }
    }

    private func setStatus(_ s: Status) async {
        await MainActor.run { self.status = s }
    }

    private func scheduleRetry() {
        DispatchQueue.main.async {
            self.retryTimer?.invalidate()
            self.retryTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in
                self?.start()
            }
        }
    }

    func stop() {
        let s = scStream
        scStream = nil
        Task { try? await s?.stopCapture() }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        self.scStream = nil
        DispatchQueue.main.async { self.status = .failed(error.localizedDescription) }
        scheduleRetry()
    }

    static func openPermissionSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Sample handling

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, CMSampleBufferGetNumSamples(sampleBuffer) > 0 else { return }
        lastBuffer = CACurrentMediaTime()

        if let fmt = CMSampleBufferGetFormatDescription(sampleBuffer),
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fmt) {
            sampleRate = asbd.pointee.mSampleRate
        }

        var sizeNeeded = 0
        _ = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer, bufferListSizeNeededOut: &sizeNeeded, bufferListOut: nil, bufferListSize: 0,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: nil)
        guard sizeNeeded > 0 else { return }

        let raw = UnsafeMutableRawPointer.allocate(byteCount: sizeNeeded,
                                                   alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let ablPtr = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        var block: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer, bufferListSizeNeededOut: nil, bufferListOut: ablPtr, bufferListSize: sizeNeeded,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment, blockBufferOut: &block)
        guard status == noErr else { return }

        let abl = UnsafeMutableAudioBufferListPointer(ablPtr)
        guard abl.count > 0, let d0 = abl[0].mData else { return }
        // ScreenCaptureKit delivers 32-bit float, non-interleaved (one buffer per channel).
        let frames = Int(abl[0].mDataByteSize) / MemoryLayout<Float>.size
        guard frames > 0 else { return }
        let left = d0.assumingMemoryBound(to: Float.self)
        var mono = [Float](repeating: 0, count: frames)
        if abl.count > 1, let d1 = abl[1].mData {
            let right = d1.assumingMemoryBound(to: Float.self)
            for i in 0..<frames { mono[i] = (left[i] + right[i]) * 0.5 }
        } else {
            for i in 0..<frames { mono[i] = left[i] }
        }
        push(mono)
    }

    private func push(_ samples: [Float]) {
        // Slide the analysis window forward.
        let n = fftSize
        if samples.count >= n {
            ring = Array(samples.suffix(n))
        } else {
            ring.removeFirst(samples.count)
            ring.append(contentsOf: samples)
        }
        ringFilled = min(n, ringFilled + samples.count)
        if ringFilled >= n / 2 { analyse() }
    }

    private func analyse() {
        guard let setup = fftSetup else { return }
        let n = fftSize
        let half = n / 2
        var windowed = [Float](repeating: 0, count: n)
        vDSP_vmul(ring, 1, window, 1, &windowed, 1, vDSP_Length(n))

        var real = [Float](repeating: 0, count: half)
        var imag = [Float](repeating: 0, count: half)
        var mags = [Float](repeating: 0, count: half)

        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { wp in
                    wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { cp in
                        vDSP_ctoz(cp, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &mags, 1, vDSP_Length(half))
            }
        }

        // Log-spaced bands from 35 Hz to 16 kHz.
        let count = AudioEngine.bandCount
        let fMin = 35.0, fMax = 16000.0
        let binHz = sampleRate / Double(n)
        var db = [Float](repeating: -120, count: count)
        var frameMax: Float = -120
        for b in 0..<count {
            let f0 = fMin * pow(fMax / fMin, Double(b) / Double(count))
            let f1 = fMin * pow(fMax / fMin, Double(b + 1) / Double(count))
            var lo = Int(f0 / binHz), hi = Int(f1 / binHz)
            lo = max(1, min(half - 1, lo)); hi = max(lo, min(half - 1, hi))
            var peak: Float = 0
            for k in lo...hi { peak = max(peak, mags[k]) }
            // Tilt so the treble isn't dwarfed by the bass (+3 dB / octave).
            let fc = sqrt(f0 * f1)
            let tilt = Float(3.0 * log2(max(fc, 40) / 250.0))
            let v = 10 * log10(peak + 1e-12) + tilt
            db[b] = v
            frameMax = max(frameMax, v)
        }

        lock.lock()
        // Auto-gain: follow the loudest band quickly, fall back slowly.
        if frameMax > peakDb { peakDb = frameMax } else { peakDb = max(-40, peakDb - 0.12) }
        let range: Float = 42
        let floorDb = peakDb - range
        let gain = sensitivity
        for b in 0..<count {
            var v = (db[b] - floorDb) / range
            v = max(0, min(1, v))
            v = pow(v, 1.6) * gain
            v = min(1.15, v)
            let prev = smoothed[b]
            smoothed[b] = v > prev ? prev + (v - prev) * 0.65 : prev + (v - prev) * 0.18
        }
        // Treat true silence as zero.
        if frameMax < -95 { for b in 0..<count { smoothed[b] *= 0.8 } }
        else { lastAudio = CACurrentMediaTime() }
        lock.unlock()
    }

    // MARK: - Reading

    var isLive: Bool { status == .live }

    /// Band values 0…~1.1 for the current frame. Falls back to a music-like animation
    /// when audio capture isn't permitted yet so the widget still feels alive.
    func bands(time: Double, playing: Bool) -> [Float] {
        // Several views may ask during the same frame; answer them all identically.
        if abs(time - lastQueryTime) < 0.006 { return lastQueryResult }
        let out = computeBands(time: time, playing: playing)
        lastQueryTime = time
        lastQueryResult = out
        return out
    }

    private var lastQueryTime: Double = 0
    private var lastQueryResult = [Float](repeating: 0, count: AudioEngine.bandCount)

    private func computeBands(time: Double, playing: Bool) -> [Float] {
        if case .live = status {
            lock.lock()
            // macOS may stop delivering buffers when nothing is playing: let the bars fall.
            if CACurrentMediaTime() - lastBuffer > 0.25 {
                for b in 0..<smoothed.count { smoothed[b] *= 0.88 }
            }
            let out = smoothed
            lock.unlock()
            let silentFor = CACurrentMediaTime() - lastAudio
            if !(playing && silentFor > 2.5) { return out }   // Spotify playing but nothing captured → simulate
        }
        return simulated(time: time, playing: playing)
    }

    private func simulated(time t: Double, playing: Bool) -> [Float] {
        let count = AudioEngine.bandCount
        let beat = pow(max(0, sin(t * .pi * 2 * 1.02)), 8)        // ~122 bpm kick
        let snare = pow(max(0, sin(t * .pi * 2 * 1.02 + .pi)), 14)
        for b in 0..<count {
            let x = Double(b) / Double(count)
            var target: Double = 0
            if playing {
                let wobble = 0.5 + 0.5 * sin(t * (2.1 + x * 5.3) + Double(b) * 1.7) * cos(t * 0.7 + Double(b) * 0.31)
                let body = (1 - x) * 0.55 + 0.25
                target = body * (0.35 + 0.65 * wobble)
                target += beat * max(0, 1 - x * 4) * 0.7
                target += snare * (x > 0.3 && x < 0.75 ? 0.45 : 0.1)
                target *= Double(sensitivity)
            }
            let prev = Double(simValues[b])
            let v = target > prev ? prev + (target - prev) * 0.5 : prev + (target - prev) * 0.12
            simValues[b] = Float(v)
        }
        return simValues
    }

    static func bass(_ bands: [Float]) -> Float {
        guard bands.count >= 8 else { return 0 }
        return (bands[0] + bands[1] + bands[2] + bands[3] + bands[4] + bands[5]) / 6
    }
}
