import AVFoundation
import Accelerate
import MediaPlayer
import MediaToolbox
import Foundation
import os

#if os(iOS)
import UIKit
typealias PlatformImage = UIImage
#elseif os(macOS)
import AppKit
typealias PlatformImage = NSImage
#endif

enum ListeningMode: String, Codable, CaseIterable {
    case music
    case audiobook

    var label: String {
        switch self {
        case .music: return "Music"
        case .audiobook: return "Audiobook"
        }
    }
}

enum EQPreset: String, Codable, CaseIterable, Identifiable {
    case off
    case bassBoost
    case trebleBoost
    case spokenWord
    case custom

    var id: String { rawValue }

    /// Built-in presets, shown before Custom.
    static var presets: [EQPreset] { [.off, .bassBoost, .trebleBoost, .spokenWord] }

    var title: String {
        switch self {
        case .off: return "Default"
        case .bassBoost: return "Bass Boost"
        case .trebleBoost: return "Treble Boost"
        case .spokenWord: return "Spoken Word"
        case .custom: return "Custom"
        }
    }

    /// Gains in dB for each of `Equalizer.frequencies`. Custom uses the saved bands instead.
    var bandGains: [Float] {
        switch self {
        case .off, .custom: return Array(repeating: 0, count: Equalizer.frequencies.count)
        case .bassBoost: return [6, 5, 4, 2, 0.5, 0, 0, 0, 0, 0]
        case .trebleBoost: return [0, 0, 0, 0, 0, 0.5, 1.5, 3, 5, 6]
        case .spokenWord: return [-4, -3, -1.5, 0, 1.5, 3, 4, 3, 1, 0]
        }
    }
}

/// A 10-band graphic equalizer applied to every song through an audio processing tap.
/// Gains are set from the main thread and read on the audio thread under a lock.
enum Equalizer {
    static let frequencies: [Float] = [32, 64, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]
    static let range: ClosedRange<Float> = -12...12

    struct State {
        var gains: [Float] = Array(repeating: 0, count: Equalizer.frequencies.count)
        var enabled = false
        var version = 0
    }

    static let state = OSAllocatedUnfairLock(initialState: State())

    static func set(gains: [Float], enabled: Bool) {
        state.withLock {
            $0.gains = gains
            $0.enabled = enabled
            $0.version += 1
        }
    }

    /// An audio mix that runs the equalizer on the asset's first audio track.
    static func audioMix(for asset: AVAsset) async -> AVAudioMix? {
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first else { return nil }
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: nil,
            init: tapInit,
            finalize: tapFinalize,
            prepare: tapPrepare,
            unprepare: nil,
            process: tapProcess
        )
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        guard status == noErr, let tap else { return nil }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return mix
    }

    /// Per-tap filter state, owned by the tap and used only on the audio thread.
    final class TapContext {
        var sampleRate: Double = 44_100
        var supported = false
        var version = -1
        var enabled = false
        var preGain: Float = 1
        var setup: vDSP_biquad_Setup?
        var delays: [[Float]] = []
        var scratch: [Float] = []

        deinit {
            if let setup { vDSP_biquad_DestroySetup(setup) }
        }

        func refresh(channels: Int) {
            let current = Equalizer.state.withLock { $0 }
            guard current.version != version || delays.count != channels else { return }
            version = current.version
            enabled = current.enabled && current.gains.contains { $0 != 0 }
            if let setup { vDSP_biquad_DestroySetup(setup) }
            setup = nil
            guard enabled else { return }
            var coefficients: [Double] = []
            for (frequency, gain) in zip(Equalizer.frequencies, current.gains) {
                coefficients += Equalizer.peaking(frequency: Double(frequency), gain: Double(gain), sampleRate: sampleRate)
            }
            setup = vDSP_biquad_CreateSetup(coefficients, vDSP_Length(Equalizer.frequencies.count))
            let sections = Equalizer.frequencies.count
            if delays.count != channels {
                delays = Array(repeating: Array(repeating: 0, count: 2 * sections + 2), count: channels)
            }
            // Leave headroom for boosts so loud songs don't clip.
            let maxBoost = current.gains.max() ?? 0
            preGain = maxBoost > 0 ? powf(10, -maxBoost * 0.6 / 20) : 1
        }
    }

    /// RBJ peaking filter, one octave wide, as vDSP biquad coefficients (b0, b1, b2, a1, a2).
    static func peaking(frequency: Double, gain: Double, sampleRate: Double) -> [Double] {
        guard gain != 0, frequency < sampleRate * 0.45 else { return [1, 0, 0, 0, 0] }
        let a = pow(10, gain / 40)
        let w0 = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w0) / (2 * 1.41)
        let cosW0 = cos(w0)
        let a0 = 1 + alpha / a
        return [
            (1 + alpha * a) / a0,
            (-2 * cosW0) / a0,
            (1 - alpha * a) / a0,
            (-2 * cosW0) / a0,
            (1 - alpha / a) / a0
        ]
    }
}

private func tapInit(_ tap: MTAudioProcessingTap, _ clientInfo: UnsafeMutableRawPointer?, _ storageOut: UnsafeMutablePointer<UnsafeMutableRawPointer?>) {
    storageOut.pointee = Unmanaged.passRetained(Equalizer.TapContext()).toOpaque()
}

private func tapFinalize(_ tap: MTAudioProcessingTap) {
    Unmanaged<Equalizer.TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
}

private func tapPrepare(_ tap: MTAudioProcessingTap, _ maxFrames: CMItemCount, _ format: UnsafePointer<AudioStreamBasicDescription>) {
    let context = Unmanaged<Equalizer.TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    let asbd = format.pointee
    context.sampleRate = asbd.mSampleRate
    context.supported = asbd.mFormatID == kAudioFormatLinearPCM
        && asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        && asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        && asbd.mBitsPerChannel == 32
    context.scratch = Array(repeating: 0, count: Int(maxFrames))
    context.version = -1
    context.delays = []
}

private func tapProcess(
    _ tap: MTAudioProcessingTap,
    _ frameCount: CMItemCount,
    _ flags: MTAudioProcessingTapFlags,
    _ bufferList: UnsafeMutablePointer<AudioBufferList>,
    _ framesOut: UnsafeMutablePointer<CMItemCount>,
    _ flagsOut: UnsafeMutablePointer<MTAudioProcessingTapFlags>
) {
    guard MTAudioProcessingTapGetSourceAudio(tap, frameCount, bufferList, flagsOut, nil, framesOut) == noErr else { return }
    let context = Unmanaged<Equalizer.TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    guard context.supported else { return }
    let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
    context.refresh(channels: buffers.count)
    guard context.enabled, let setup = context.setup else { return }
    var preGain = context.preGain
    for (channel, buffer) in buffers.enumerated() where channel < context.delays.count {
        guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
        let frames = min(Int(buffer.mDataByteSize) / MemoryLayout<Float>.size, context.scratch.count)
        guard frames > 0 else { continue }
        context.scratch.withUnsafeMutableBufferPointer { scratch in
            vDSP_vsmul(data, 1, &preGain, scratch.baseAddress!, 1, vDSP_Length(frames))
            context.delays[channel].withUnsafeMutableBufferPointer { delay in
                vDSP_biquad(setup, delay.baseAddress!, scratch.baseAddress!, 1, data, 1, vDSP_Length(frames))
            }
        }
    }
}

enum SleepTimerOption: Equatable {
    case minutes(Int)
    case endOfTrack
}

@MainActor
final class PlayerController: ObservableObject {
    @Published private(set) var queue: [Track] = []
    @Published private(set) var currentIndex: Int?
    @Published private(set) var isPlaying = false
    @Published var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published var shuffle = false
    @Published var repeatMode: RepeatMode = .off
    @Published var isScrubbing = false
    /// Music or Audiobook for every song. New installs start in Audiobook; the user's choice
    /// is saved and stays until they change it.
    @Published var listeningMode: ListeningMode = ListeningMode(
        rawValue: UserDefaults.standard.string(forKey: PlayerController.listeningModeKey) ?? ""
    ) ?? .audiobook {
        didSet { UserDefaults.standard.set(listeningMode.rawValue, forKey: Self.listeningModeKey) }
    }
    static let listeningModeKey = "MusicPlayer.ListeningMode"
    @Published var playbackRate: Float = 1.0
    @Published var eqPreset: EQPreset = .off {
        didSet {
            UserDefaults.standard.set(eqPreset.rawValue, forKey: Self.eqKey)
            applyEqualizer()
        }
    }
    /// The bands used by the Custom preset, in dB.
    @Published var customEQGains: [Float] = Array(repeating: 0, count: Equalizer.frequencies.count) {
        didSet {
            UserDefaults.standard.set(customEQGains, forKey: Self.customEQKey)
            if eqPreset == .custom { applyEqualizer() }
        }
    }

    /// The gains the equalizer is using now.
    var activeEQGains: [Float] {
        eqPreset == .custom ? customEQGains : eqPreset.bandGains
    }

    private func applyEqualizer() {
        Equalizer.set(gains: activeEQGains, enabled: eqPreset != .off)
    }
    @Published var gaplessEnabled = true {
        didSet { UserDefaults.standard.set(gaplessEnabled, forKey: Self.gaplessKey) }
    }
    @Published private(set) var sleepEndsAt: Date?
    @Published private(set) var sleepRemaining: TimeInterval?

    private let library: LibraryStore
    private let mediaLibrary: MediaLibraryStore
    private let bookProgress: BookProgressStore
    private let player = AVPlayer()
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObserver: NSKeyValueObservation?
    #if os(iOS)
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    #endif
    /// Whether the user wants audio playing. Unlike `isPlaying`, an interruption
    /// (call, Siri, alarm) or a stall doesn't change it; only play and pause do.
    private var wantsPlayback = false
    /// Set when an interruption begins while the user wants playback, so it can resume when it ends.
    private var resumeAfterInterruption = false
    private var didRestore = false
    private var sleepTask: Task<Void, Never>?
    private var fadeTask: Task<Void, Never>?
    private let skipBackwardSeconds: TimeInterval = 15
    private let skipForwardSeconds: TimeInterval = 30

    init(library: LibraryStore, mediaLibrary: MediaLibraryStore, bookProgress: BookProgressStore) {
        self.library = library
        self.mediaLibrary = mediaLibrary
        self.bookProgress = bookProgress
        if let gains = UserDefaults.standard.array(forKey: Self.customEQKey) as? [Float],
           gains.count == Equalizer.frequencies.count {
            customEQGains = gains
        }
        // An unknown value (such as the removed "flat") falls back to Default.
        if let raw = UserDefaults.standard.string(forKey: Self.eqKey), let preset = EQPreset(rawValue: raw) {
            eqPreset = preset
        }
        applyEqualizer()
        if UserDefaults.standard.object(forKey: Self.gaplessKey) != nil {
            gaplessEnabled = UserDefaults.standard.bool(forKey: Self.gaplessKey)
        }
        configureSession()
        #if os(iOS)
        configureRemoteCommands()
        #else
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        #endif
        observePlayback()
        #if os(iOS)
        observeAudioSession()
        #endif
    }

    var currentTrack: Track? {
        guard let currentIndex, queue.indices.contains(currentIndex) else { return nil }
        return queue[currentIndex]
    }

    var sleepTimerActive: Bool { sleepEndsAt != nil }

    func restore() {
        guard !didRestore else { return }
        didRestore = true
        guard let data = UserDefaults.standard.data(forKey: Self.resumeKey),
              let resume = try? JSONDecoder().decode(ResumeState.self, from: data) else {
            return
        }
        let catalog = library.tracks + mediaLibrary.tracks
        let restored: [Track]
        if !resume.queueKeys.isEmpty {
            let byKey = Dictionary(uniqueKeysWithValues: catalog.map { ($0.stableKey, $0) })
            restored = resume.queueKeys.compactMap { byKey[$0] }
        } else {
            restored = resume.queueIDs.compactMap { id in catalog.first { $0.id == id } }
        }
        guard !restored.isEmpty else { return }
        queue = restored
        shuffle = resume.shuffle
        repeatMode = resume.repeatMode
        // Earlier versions saved the mode only with the resume state; carry it over once.
        if UserDefaults.standard.string(forKey: Self.listeningModeKey) == nil, let saved = resume.listeningMode {
            listeningMode = saved
        }
        playbackRate = listeningMode == .audiobook ? (resume.playbackRate ?? 1) : 1
        let index = restored.indices.contains(resume.index) ? resume.index : 0
        #if os(macOS)
        load(index: index, autoplay: true, time: resume.time)
        #else
        load(index: index, autoplay: false, time: resume.time)
        #endif
    }

    func play(tracks: [Track], startingAt track: Track) {
        guard !tracks.isEmpty else { return }
        var ordered = tracks
        if listeningMode == .music, shuffle {
            ordered.shuffle()
            if let index = ordered.firstIndex(where: { $0.id == track.id }), index != 0 {
                ordered.swapAt(0, index)
            }
        }
        queue = ordered
        guard let index = ordered.firstIndex(where: { $0.id == track.id }) else { return }
        var startTime: TimeInterval = 0
        if listeningMode == .audiobook, let saved = bookProgress.progress(for: track) {
            startTime = saved.position
            playbackRate = saved.rate
        }
        load(index: index, autoplay: true, time: startTime)
    }

    func playQueued(at index: Int) {
        load(index: index, autoplay: true, time: 0)
    }

    func toggle() {
        if isPlaying { pause() } else { play() }
    }

    func play() {
        guard currentTrack != nil else { return }
        wantsPlayback = true
        configureSession()
        player.rate = effectiveRate
        updateNowPlaying(rate: Double(effectiveRate))
        persist()
        publishWidgetSnapshot()
    }

    func pause() {
        wantsPlayback = false
        resumeAfterInterruption = false
        player.pause()
        updateNowPlaying(rate: 0)
        persistBookProgress()
        persist()
        publishWidgetSnapshot()
    }

    func clear() {
        cancelSleepTimer()
        wantsPlayback = false
        resumeAfterInterruption = false
        player.pause()
        player.replaceCurrentItem(with: nil)
        queue = []
        currentIndex = nil
        currentTime = 0
        duration = 0
        isScrubbing = false
        isPlaying = false
        playbackRate = 1.0
        updateNowPlaying(rate: 0)
        UserDefaults.standard.removeObject(forKey: Self.resumeKey)
        publishWidgetSnapshot()
    }

    /// Next song (next chapter in audiobook mode). Skipping 30 s has its own button.
    func next() {
        guard !queue.isEmpty, let index = currentIndex else { return }
        // The last song wraps round to the first.
        load(index: (index + 1) % queue.count, autoplay: true, time: 0)
    }

    /// Restarts the song after 3 s, otherwise goes to the previous one (chapter in audiobook
    /// mode). Skipping back 15 s has its own button.
    func previous() {
        if currentTime > 3 {
            seek(to: 0)
            return
        }
        guard let index = currentIndex, !queue.isEmpty else { return }
        // The first song wraps round to the last.
        load(index: (index - 1 + queue.count) % queue.count, autoplay: true, time: 0)
    }

    func skipForward() {
        seek(to: currentTime + skipForwardSeconds)
    }

    func skipBackward() {
        seek(to: currentTime - skipBackwardSeconds)
    }

    func seek(to time: TimeInterval) {
        let upper = duration > 0 ? duration : time
        let clamped = min(max(0, time), upper)
        currentTime = clamped
        isScrubbing = true
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.currentTime = clamped
                self.isScrubbing = false
                self.updateNowPlaying(rate: self.isPlaying ? Double(self.effectiveRate) : 0)
                self.persist()
                self.persistBookProgress()
            }
        }
    }

    func toggleShuffle() {
        guard listeningMode == .music else { return }
        shuffle.toggle()
        guard let track = currentTrack else {
            persist()
            return
        }
        if shuffle {
            var upcoming = queue
            upcoming.removeAll { $0.id == track.id }
            upcoming.shuffle()
            queue = [track] + upcoming
            currentIndex = 0
        }
        persist()
    }

    func cycleRepeat() {
        guard listeningMode == .music else { return }
        repeatMode = repeatMode.next
        persist()
        updateNowPlaying(rate: isPlaying ? Double(effectiveRate) : 0)
    }

    func setListeningMode(_ mode: ListeningMode) {
        listeningMode = mode
        if mode == .audiobook {
            shuffle = false
            repeatMode = .off
            if eqPreset == .off {
                eqPreset = .spokenWord
            }
            if playbackRate == 1.0 {
                playbackRate = 1.0
            }
        } else {
            playbackRate = 1.0
            player.rate = isPlaying ? 1.0 : 0
            if eqPreset == .spokenWord {
                eqPreset = .off
            }
        }
        refreshRemoteCommands()
        if isPlaying {
            player.rate = effectiveRate
        }
        persist()
        updateNowPlaying(rate: isPlaying ? Double(effectiveRate) : 0)
    }

    func setPlaybackRate(_ rate: Float) {
        playbackRate = min(max(rate, 0.5), 2.5)
        if isPlaying {
            player.rate = effectiveRate
        }
        persistBookProgress()
        persist()
        updateNowPlaying(rate: isPlaying ? Double(effectiveRate) : 0)
    }

    func startSleepTimer(_ option: SleepTimerOption) {
        cancelSleepTimer(resetVolume: false)
        switch option {
        case .minutes(let minutes):
            let ends = Date().addingTimeInterval(TimeInterval(minutes * 60))
            sleepEndsAt = ends
            sleepRemaining = ends.timeIntervalSinceNow
            sleepTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    await MainActor.run {
                        guard let self, let ends = self.sleepEndsAt else { return }
                        let left = ends.timeIntervalSinceNow
                        self.sleepRemaining = max(0, left)
                        if left <= 15, left > 0 {
                            self.beginFadeIfNeeded(over: left)
                        }
                        if left <= 0 {
                            self.fireSleepTimer()
                        }
                    }
                }
            }
        case .endOfTrack:
            sleepEndsAt = Date.distantFuture
            sleepRemaining = nil
            // Handled in handleEnded / periodic observer via flag.
            AppGroup.defaults.set(true, forKey: "Sleep.endOfTrack")
        }
    }

    func cancelSleepTimer(resetVolume: Bool = true) {
        sleepTask?.cancel()
        sleepTask = nil
        fadeTask?.cancel()
        fadeTask = nil
        sleepEndsAt = nil
        sleepRemaining = nil
        AppGroup.defaults.set(false, forKey: "Sleep.endOfTrack")
        if resetVolume {
            player.volume = 1
        }
    }

    func artworkImage(for track: Track) -> PlatformImage? {
        #if os(iOS)
        if track.isMediaLibraryItem, let image = mediaLibrary.artworkImage(for: track) {
            return image
        }
        #endif
        guard let url = library.artworkURL(for: track),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return PlatformImage(data: data)
    }

    private var effectiveRate: Float {
        listeningMode == .audiobook ? playbackRate : 1.0
    }

    private var endOfTrackSleepArmed: Bool {
        AppGroup.defaults.bool(forKey: "Sleep.endOfTrack")
    }

    private func fireSleepTimer() {
        fadeTask?.cancel()
        sleepTask?.cancel()
        sleepEndsAt = nil
        sleepRemaining = nil
        AppGroup.defaults.set(false, forKey: "Sleep.endOfTrack")
        pause()
        player.volume = 1
    }

    private func beginFadeIfNeeded(over seconds: TimeInterval) {
        guard fadeTask == nil else { return }
        let steps = max(Int(seconds / 0.25), 1)
        fadeTask = Task { [weak self] in
            for step in 0..<steps {
                if Task.isCancelled { return }
                let volume = max(0, 1 - Float(step + 1) / Float(steps))
                await MainActor.run { self?.player.volume = volume }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }

    private func load(index: Int, autoplay: Bool, time: TimeInterval) {
        guard queue.indices.contains(index) else { return }
        let track = queue[index]
        guard let url = resolveURL(for: track) else {
            queue.remove(at: index)
            if queue.isEmpty {
                currentIndex = nil
                wantsPlayback = false
                player.replaceCurrentItem(with: nil)
                publishWidgetSnapshot()
                return
            }
            load(index: min(index, queue.count - 1), autoplay: autoplay, time: 0)
            return
        }
        currentIndex = index
        duration = track.duration
        currentTime = time
        player.volume = 1
        let item = AVPlayerItem(url: url)
        // Best-effort gapless: prefer precise timing when enabled.
        if gaplessEnabled {
            item.audioTimePitchAlgorithm = .spectral
        }
        player.replaceCurrentItem(with: item)
        Task { [weak item] in
            guard let item, let mix = await Equalizer.audioMix(for: item.asset) else { return }
            item.audioMix = mix
        }
        if time > 0 {
            player.seek(to: CMTime(seconds: time, preferredTimescale: 600))
        }
        wantsPlayback = autoplay
        if autoplay {
            configureSession()
            player.rate = effectiveRate
        } else {
            resumeAfterInterruption = false
            player.pause()
        }
        updateNowPlaying(rate: autoplay ? Double(effectiveRate) : 0)
        persist()
        publishWidgetSnapshot()
        #if os(iOS)
        prefetchNextItem()
        #endif
    }

    private func resolveURL(for track: Track) -> URL? {
        #if os(iOS)
        if track.isMediaLibraryItem {
            return mediaLibrary.assetURL(for: track)
        }
        #endif
        return library.url(for: track)
    }

    #if os(iOS)
    private func prefetchNextItem() {
        guard gaplessEnabled, listeningMode == .music else { return }
        guard let index = currentIndex, index + 1 < queue.count else { return }
        // Warm the asset so the next replace is faster (AVPlayer gapless is best-effort).
        if let url = resolveURL(for: queue[index + 1]) {
            let asset = AVURLAsset(url: url)
            Task.detached {
                _ = try? await asset.load(.duration)
            }
        }
    }
    #endif

    private func observePlayback() {
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self, !self.isScrubbing else { return }
            let seconds = time.seconds
            if seconds.isFinite {
                self.currentTime = seconds
            }
            if let itemDuration = self.player.currentItem?.duration.seconds, itemDuration.isFinite, itemDuration > 0 {
                self.duration = itemDuration
            }
            if self.listeningMode == .audiobook {
                self.persistBookProgress()
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            guard let item = notification.object as? AVPlayerItem, item == self.player.currentItem else { return }
            self.handleEnded()
        }
        statusObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            Task { @MainActor in
                self?.isPlaying = player.timeControlStatus == .playing
                self?.publishWidgetSnapshot()
            }
        }
    }

    private func handleEnded() {
        if endOfTrackSleepArmed {
            fireSleepTimer()
            return
        }
        persistBookProgress(final: true)
        switch listeningMode {
        case .audiobook:
            guard let index = currentIndex, index + 1 < queue.count else {
                pause()
                return
            }
            load(index: index + 1, autoplay: true, time: 0)
        case .music:
            switch repeatMode {
            case .one:
                seek(to: 0)
                play()
            case .all:
                nextMusicTrack()
            case .off:
                guard let index = currentIndex, !queue.isEmpty else { return }
                if index + 1 < queue.count {
                    load(index: index + 1, autoplay: true, time: 0)
                } else {
                    load(index: 0, autoplay: true, time: 0)
                }
            }
        }
    }

    private func nextMusicTrack() {
        guard !queue.isEmpty, let index = currentIndex else { return }
        load(index: (index + 1) % queue.count, autoplay: true, time: 0)
    }

    private func configureSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        let mode: AVAudioSession.Mode = listeningMode == .audiobook ? .spokenAudio : .default
        try? session.setCategory(.playback, mode: mode)
        try? session.setActive(true)
        #endif
    }

    #if os(iOS)
    /// iOS pauses the player for calls, Siri, alarms and other apps' audio, but
    /// never resumes it: the app has to (#29). Also pauses when headphones or a
    /// Bluetooth device disconnect, so music doesn't move to the speaker.
    private func observeAudioSession() {
        let session = AVAudioSession.sharedInstance()
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: .main
        ) { [weak self] notification in
            let info = notification.userInfo ?? [:]
            guard let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
            let rawReason = info[AVAudioSessionInterruptionReasonKey] as? UInt
            let rawOptions = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            self?.handleInterruption(
                type,
                reason: rawReason.flatMap(AVAudioSession.InterruptionReason.init(rawValue:)),
                options: AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            )
        }
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: .main
        ) { [weak self] notification in
            guard let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: rawReason) == .oldDeviceUnavailable else { return }
            self?.handleOutputDeviceLost()
        }
    }

    private func handleInterruption(
        _ type: AVAudioSession.InterruptionType,
        reason: AVAudioSession.InterruptionReason?,
        options: AVAudioSession.InterruptionOptions
    ) {
        switch type {
        case .began:
            // A "began" for an app that was suspended is stale: nothing was interrupted while it played.
            if reason == .appWasSuspended { return }
            resumeAfterInterruption = wantsPlayback
            guard wantsPlayback else { return }
            updateNowPlaying(rate: 0)
            persistBookProgress()
            persist()
            publishWidgetSnapshot()
        case .ended:
            // Resume only if it was playing when the interruption began, the user
            // hasn't paused since, and iOS says to. iOS leaves out .shouldResume when
            // another app took over the audio (a video, a VoIP app), and then the
            // music stays paused, as Apple's guidelines ask.
            let resume = resumeAfterInterruption && wantsPlayback && options.contains(.shouldResume)
            resumeAfterInterruption = false
            if resume {
                play()
            } else if wantsPlayback, player.timeControlStatus == .paused {
                // Staying paused: make the app, lock screen and widget agree.
                pause()
            }
        @unknown default:
            break
        }
    }

    private func handleOutputDeviceLost() {
        // AVPlayer pauses by itself here; record it as a pause so the controls
        // show it, and a later interruption ending doesn't restart the music.
        guard wantsPlayback else { return }
        pause()
    }

    private func configureRemoteCommands() {
        refreshRemoteCommands()
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            self?.performOnMain { $0.play() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            self?.performOnMain { $0.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.performOnMain { $0.toggle() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            self?.performOnMain { $0.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            self?.performOnMain { $0.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.performOnMain { $0.seek(to: event.positionTime) }
            return .success
        }
        center.skipForwardCommand.addTarget { [weak self] _ in
            self?.performOnMain { $0.skipForward() }
            return .success
        }
        center.skipBackwardCommand.addTarget { [weak self] _ in
            self?.performOnMain { $0.skipBackward() }
            return .success
        }
        center.changePlaybackRateCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackRateCommandEvent else { return .commandFailed }
            self?.performOnMain { $0.setPlaybackRate(event.playbackRate) }
            return .success
        }
    }

    private func refreshRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true
        let audiobook = listeningMode == .audiobook
        center.nextTrackCommand.isEnabled = !audiobook
        center.previousTrackCommand.isEnabled = !audiobook
        center.skipForwardCommand.isEnabled = audiobook
        center.skipBackwardCommand.isEnabled = audiobook
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: skipForwardSeconds)]
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: skipBackwardSeconds)]
        center.changePlaybackRateCommand.isEnabled = audiobook
        center.changePlaybackRateCommand.supportedPlaybackRates = [0.8, 1, 1.25, 1.5, 1.75, 2].map(NSNumber.init(value:))
    }

    private func performOnMain(_ action: @escaping (PlayerController) -> Void) {
        Task { @MainActor in
            action(self)
        }
    }
    #else
    private func refreshRemoteCommands() {}
    #endif

    private func updateNowPlaying(rate: Double) {
        #if os(macOS)
        return
        #else
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: duration > 0 ? duration : track.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: rate,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(effectiveRate)
        ]
        if let image = artworkImage(for: track) {
            let size = image.size
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: size) { _ in image }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        #endif
    }

    private func persistBookProgress(final: Bool = false) {
        guard listeningMode == .audiobook, let track = currentTrack else { return }
        let position = final ? 0 : currentTime
        bookProgress.save(track: track, position: position, rate: playbackRate)
    }

    private func persist() {
        let resume = ResumeState(
            trackID: currentTrack?.id,
            time: currentTime,
            queueIDs: queue.map(\.id),
            queueKeys: queue.map(\.stableKey),
            index: currentIndex ?? 0,
            shuffle: shuffle,
            repeatMode: repeatMode,
            listeningMode: listeningMode,
            playbackRate: playbackRate
        )
        if let data = try? JSONEncoder().encode(resume) {
            UserDefaults.standard.set(data, forKey: Self.resumeKey)
        }
    }

    private func publishWidgetSnapshot() {
        let defaults = AppGroup.defaults
        guard let track = currentTrack else {
            defaults.removeObject(forKey: "Widget.title")
            defaults.removeObject(forKey: "Widget.artist")
            defaults.set(false, forKey: "Widget.isPlaying")
            return
        }
        defaults.set(track.title, forKey: "Widget.title")
        defaults.set(track.artist, forKey: "Widget.artist")
        defaults.set(track.album, forKey: "Widget.album")
        defaults.set(isPlaying, forKey: "Widget.isPlaying")
        defaults.set(track.stableKey, forKey: "Widget.stableKey")
        defaults.set(Date().timeIntervalSince1970, forKey: "Widget.updatedAt")
    }

    private static let resumeKey = "MusicPlayer.Resume"
    private static let eqKey = "MusicPlayer.EQPreset"
    private static let customEQKey = "MusicPlayer.CustomEQGains"
    private static let gaplessKey = "MusicPlayer.Gapless"
}

private struct ResumeState: Codable {
    var trackID: UUID?
    var time: TimeInterval
    var queueIDs: [UUID]
    var queueKeys: [String] = []
    var index: Int
    var shuffle: Bool
    var repeatMode: RepeatMode
    var listeningMode: ListeningMode? = nil
    var playbackRate: Float? = nil
}
