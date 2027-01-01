import ArsoundCore
@preconcurrency import AVFoundation
import Combine
import Foundation

/// The sole owner of transport, queue position, and the app's audio session. The queue names
/// *occurrences*, not tracks: two copies of the same song remain independently selectable.
@MainActor
final class PlaybackController: ObservableObject {
    @Published private(set) var queue = PlaybackQueue()
    @Published private(set) var isWaveQueue = false
    @Published private(set) var currentTrack: Track?
    @Published private(set) var position: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var isPlaying = false
    /// Includes preparing an item; tapping Pause can cancel a pending Play before sound starts.
    @Published private(set) var wantsPlayback = false
    @Published private(set) var sleepRemaining: TimeInterval?
    @Published var error: String?

    private let store: LibraryStore
    private var player = AVPlayer()
    private var bridge: SystemMediaBridge?
    private var sessionActive = false
    private var mayResumeOccurrence: UUID?
    private var didRestore = false

    // Every item load, observer, and asynchronous seek is tied to a particular transport epoch.
    private var epoch = UUID()
    private var activeSeek: UUID?
    private var isReady = false
    private var needsSeek = false
    private var reachedEnd = false
    private var loadTask: Task<Void, Never>?
    private var subscriptions: ItemSubscriptions?
    private var persistedPosition: Double = 0
    private var listening = ListeningMeter()
    private var artworkFile: String?
    private var artworkTask: Task<Void, Never>?
    private var sleepDeadline: ContinuousClock.Instant?
    private var sleepTask: Task<Void, Never>?

    init(store: LibraryStore) {
        self.store = store
        if store.hasLoaded { restore() }
    }

    /// Called once *after* the store has loaded. Restoring never opens an audio file, activates
    /// the device's audio session, grabs Now Playing, or resumes sound on its own.
    func restore() {
        guard !didRestore, store.hasLoaded else { return }
        didRestore = true
        let snapshot = store.snapshot
        queue = snapshot.queue
        isWaveQueue = snapshot.isWaveQueue == true
        if isWaveQueue {
            queue.removeTracks(store.wave.excluded)
            queue.repeatMode = .off
            queue.setShuffle(false)
            if queue.current == nil { isWaveQueue = false }
        }
        let found = Set(snapshot.tracks.map(\.id))
        let missing = Set(queue.entries.map(\.trackID)).subtracting(found)
        if !missing.isEmpty { queue.removeTracks(missing) }
        let offset = queue.current?.id == snapshot.queue.current?.id ? snapshot.position : 0
        installSelection(autoplay: false, offset: offset)
        if snapshot.queue != queue || snapshot.position != position { persist() }
    }

    func play(trackIDs: [UUID], startingAt index: Int = 0) {
        let valid = Set(store.snapshot.tracks.map(\.id))
        let candidates = trackIDs.enumerated().filter { valid.contains($0.element) }
        guard !candidates.isEmpty else { return }
        let chosen = candidates.firstIndex { $0.offset >= max(0, index) } ?? candidates.count - 1
        finishListening(skipped: true)
        isWaveQueue = false
        queue.setTracks(candidates.map { $0.element }, startingAt: chosen)
        installSelection(autoplay: true)
        persist()
    }

    /// One finite locally ranked wave. A new wave intentionally replaces manual queue contents.
    func startWave(seed: UUID? = nil, startingTrack: UUID? = nil) {
        let wave = store.wave
        let tracks = wave.recommendations(tracks: store.tracks, seed: seed,
                                         likedReferences: wave.likedSeeds(from: store.yandexReferences))
        guard !tracks.isEmpty else { return }
        let index = startingTrack.flatMap { id in tracks.firstIndex { $0.id == id } } ?? 0
        finishListening(skipped: true)
        isWaveQueue = true
        // Explicitly reset repeat/shuffle only for this finite recommendation queue.
        queue = PlaybackQueue(entries: tracks.map { QueueEntry(trackID: $0.id) }, currentIndex: index)
        installSelection(autoplay: true)
        persist()
    }

    func markNotForMe(_ id: UUID) async {
        do { try await store.setExcluded(id, excluded: true) }
        catch { store.error = error.localizedDescription; return }
        guard isWaveQueue else { return }
        let wasCurrent = queue.current?.trackID == id
        let hasSuccessor = queue.currentIndex.map { i in
            queue.entries.dropFirst(i + 1).contains { $0.trackID != id }
        } ?? false
        let shouldContinue = wantsPlayback && hasSuccessor
        if wasCurrent { finishListening(skipped: false) }
        queue.removeTracks([id])
        if wasCurrent { installSelection(autoplay: shouldContinue) }
        if queue.current == nil { isWaveQueue = false }
        persist()
        updateNowPlaying()
    }

    func toggle() { if wantsPlayback { pause() } else { resume() } }

    func next() {
        guard queue.advance(automatic: false) != nil else { return }
        finishListening(skipped: true)
        installSelection(autoplay: wantsPlayback)
        persist()
    }

    func previous() {
        guard currentTrack != nil else { return }
        samplePosition()
        if position > 3 || queue.previous() == nil { seek(to: 0); return }
        finishListening(skipped: true)
        installSelection(autoplay: wantsPlayback)
        persist()
    }

    func seek(to seconds: Double) {
        guard currentTrack != nil, seconds.isFinite else { return }
        captureListening()
        listening.breakContinuity()
        reachedEnd = false
        position = bounded(seconds)
        if isReady { issueSeek() } else { needsSeek = true }
        persist()
        updateNowPlaying()
    }

    func playNext(trackID: UUID) {
        guard store.track(id: trackID) != nil else { return }
        isWaveQueue = false // A manual insertion turns the wave into an ordinary queue.
        let wasEmpty = queue.current == nil
        queue.insertNext(trackID: trackID)
        if wasEmpty { installSelection(autoplay: false) }
        queueChanged()
    }

    func append(trackID: UUID) {
        guard store.track(id: trackID) != nil else { return }
        isWaveQueue = false
        let wasEmpty = queue.current == nil
        queue.append(trackID: trackID)
        if wasEmpty { installSelection(autoplay: false) }
        queueChanged()
    }

    func setRepeat(_ mode: RepeatMode) { isWaveQueue = false; queue.repeatMode = mode; queueChanged() }
    func toggleShuffle() { isWaveQueue = false; queue.setShuffle(!queue.shuffleEnabled); queueChanged() }

    func remove(entryID: UUID) {
        let old = queue.current?.id
        queue.remove(entryID: entryID)
        if queue.current?.id != old { finishListening(skipped: false); installSelection(autoplay: wantsPlayback) }
        if queue.current == nil { isWaveQueue = false }
        queueChanged()
    }

    func select(entryID: UUID) {
        guard queue.select(entryID: entryID) != nil else { return }
        finishListening(skipped: true)
        installSelection(autoplay: true)
        queueChanged()
    }

    func move(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        queue.move(fromOffsets: offsets, toOffset: destination)
        queueChanged()
    }

    /// Call when the track records change. Metadata edits update Now Playing without restarting
    /// the audio; deleting a record removes all occurrences, including hidden shuffle order.
    func reconcileLibrary() {
        guard didRestore else { return }
        let old = queue.current
        let missing = Set(queue.entries.map(\.trackID)).subtracting(store.snapshot.tracks.map(\.id))
        if !missing.isEmpty { queue.removeTracks(missing) }
        let fresh = queue.current.flatMap { store.track(id: $0.trackID) }
        if queue.current?.id != old?.id || fresh?.fileName != currentTrack?.fileName {
            installSelection(autoplay: wantsPlayback)
        } else if fresh != currentTrack {
            currentTrack = fresh
            if !isReady { duration = validDuration(fresh?.duration ?? 0) }
            updateNowPlaying()
        }
        if queue.current == nil { isWaveQueue = false }
        if !missing.isEmpty { queueChanged() }
    }

    /// Snapshot the latest *actual* clock when possible, e.g. on scene backgrounding.
    func checkpoint() { captureListening(); samplePosition(); persist() }

    func setSleepTimer(minutes: Int?) {
        sleepTask?.cancel(); sleepTask = nil
        sleepDeadline = nil; sleepRemaining = nil
        guard let minutes, minutes > 0 else { return }
        let seconds = min(minutes, 24 * 60) * 60
        sleepDeadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        sleepRemaining = Double(seconds)
        // ContinuousClock counts device sleep. If the task is suspended, the next wake checks
        // the deadline rather than resuming an outdated decrementing counter.
        sleepTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                guard let self, self.sleepDeadline != nil else { return }
                self.tickSleepTimer()
            }
        }
    }

    private func tickSleepTimer() {
        guard let deadline = sleepDeadline else { return }
        let remaining = ContinuousClock.now.duration(to: deadline).components
        let seconds = Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18
        if seconds <= 0 {
            setSleepTimer(minutes: nil)
            pause()
        } else if sleepRemaining != ceil(seconds) { sleepRemaining = ceil(seconds) }
    }

    private func queueChanged() { checkpoint(); updateNowPlaying() }

    private func persist() {
        guard didRestore else { return }
        persistedPosition = position
        // The published snapshot can lag an already queued write. Persist relative to the
        // store's ordered commit chain, even if a quick Undo matches the old published value.
        store.savePlayback(queue: queue, position: position, isWaveQueue: isWaveQueue)
    }

    private func validDuration(_ value: Double) -> Double { value.isFinite && value > 0 ? value : 0 }
    private func bounded(_ value: Double) -> Double {
        let seconds = max(0, value.isFinite ? value : 0)
        return duration > 0 ? min(duration, seconds) : seconds
    }

    private func installSelection(autoplay: Bool, offset: Double = 0) {
        discardItem()
        listening = ListeningMeter()
        mayResumeOccurrence = nil
        currentTrack = queue.current.flatMap { store.track(id: $0.trackID) }
        duration = validDuration(currentTrack?.duration ?? 0)
        position = currentTrack == nil ? 0 : bounded(offset)
        needsSeek = position > 0
        wantsPlayback = false
        error = nil
        if autoplay, currentTrack != nil { resume() }
        else { releaseSession(); updateNowPlaying() }
    }

    private func resume() {
        guard let track = currentTrack else { return }
        mayResumeOccurrence = nil
        error = nil
        wantsPlayback = true
        if reachedEnd || (duration > 0 && position >= duration) {
            reachedEnd = false; position = 0; needsSeek = true
        }
        if bridge == nil {
            bridge = SystemMediaBridge { [weak self] event in
                DispatchQueue.main.async { [weak self] in self?.handle(event) }
            }
        }
        updateNowPlaying()
        if isReady {
            if needsSeek { issueSeek() } else if activeSeek == nil { startOutputIfWanted() }
            return
        }
        guard loadTask == nil, player.currentItem == nil else { return }
        let token = epoch
        let repository = store.repository
        loadTask = Task { [weak self] in
            do {
                let url = try await repository.mediaURL(for: track.fileName)
                guard let self, !Task.isCancelled, self.epoch == token else { return }
                self.loadTask = nil
                guard url.isFileURL else { self.failed(); return }
                let item = AVPlayerItem(asset: LocalImporter.asset(for: url))
                self.attach(item, epoch: token)
            } catch {
                guard let self, !Task.isCancelled, self.epoch == token else { return }
                self.failed()
            }
        }
    }

    private func attach(_ item: AVPlayerItem, epoch token: UUID) {
        // Recreate a terminally failed AVPlayer; the item still needs its own status checks.
        if player.status == .failed { player = AVPlayer() }
        let bag = ItemSubscriptions(player: player)
        subscriptions = bag
        bag.observations.append(item.observe(\.status, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.statusChanged(epoch: token) }
        })
        bag.observations.append(player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.transportChanged(epoch: token) }
        })
        bag.observations.append(player.observe(\.status, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.epoch == token, self.player.status == .failed else { return }
                self.failed()
            }
        })
        let nc = NotificationCenter.default
        bag.notifications.append(nc.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item,
                                                queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.ended(epoch: token) }
        })
        bag.notifications.append(nc.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item,
                                                queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.epoch == token else { return }; self.failed()
            }
        })
        player.replaceCurrentItem(with: item)
        bag.time = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
                                                  queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick(epoch: token) }
        }
    }

    private func statusChanged(epoch token: UUID) {
        guard epoch == token, let item = player.currentItem else { return }
        switch item.status {
        case .failed: failed()
        case .readyToPlay:
            guard !isReady else { return }
            isReady = true
            let measured = validDuration(item.duration.seconds)
            if measured > 0 { duration = measured; position = bounded(position) }
            if needsSeek { issueSeek() } else { startOutputIfWanted() }
            updateNowPlaying()
        default: break
        }
    }

    private func startOutputIfWanted() {
        tickSleepTimer()
        guard wantsPlayback, isReady, activeSeek == nil else { return }
        if player.status == .failed { failed(); return }
        do {
            if !sessionActive {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .default)
                try session.setActive(true)
                sessionActive = true
            }
            player.play()
            transportChanged(epoch: epoch)
        } catch {
            pause()
            self.error = String(localized: "Audio output is unavailable. Check your audio route, then try Play again.")
        }
    }

    private func pause(releaseAudio: Bool = true) {
        captureListening()
        listening.breakContinuity()
        mayResumeOccurrence = nil
        wantsPlayback = false
        player.pause()
        isPlaying = false
        checkpoint()
        if releaseAudio { releaseSession() }
        updateNowPlaying()
    }

    private func releaseSession() {
        guard sessionActive else { return }
        sessionActive = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func issueSeek() {
        guard isReady else { return }
        let ticket = UUID(), token = epoch
        let goal = bounded(position)
        listening.breakContinuity()
        activeSeek = ticket; needsSeek = false
        player.seek(to: CMTime(seconds: goal, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self, self.epoch == token, self.activeSeek == ticket else { return }
                self.activeSeek = nil
                self.samplePosition()
                if finished && self.wantsPlayback && self.duration > 0 && goal >= self.duration {
                    self.ended(epoch: token)
                } else { self.startOutputIfWanted() }
                self.updateNowPlaying()
            }
        }
    }

    private func transportChanged(epoch token: UUID) {
        guard epoch == token else { return }
        let actual = wantsPlayback && player.timeControlStatus == .playing
        if isPlaying != actual {
            captureListening()
            listening.breakContinuity()
            isPlaying = actual
            captureListening()
            samplePosition()
            updateNowPlaying()
        }
    }

    /// Reread the *current* time instead of using a clock value captured before a seek.
    private func samplePosition() {
        guard isReady, activeSeek == nil, !needsSeek, !reachedEnd else { return }
        let observed = player.currentTime().seconds
        if observed.isFinite { position = bounded(observed) }
    }

    private func captureListening(ended: Bool = false) {
        guard let track = currentTrack, isReady, activeSeek == nil, !needsSeek else {
            listening.breakContinuity(); return
        }
        let observed = player.currentTime().seconds
        listening.observe(position: observed, at: Date(), playing: isPlaying && wantsPlayback)
        if listening.takeQualification(duration: duration, ended: ended) {
            store.recordHeard(track.id)
        }
    }

    private func finishListening(skipped: Bool) {
        captureListening()
        if skipped, listening.isEarlySkip, let id = currentTrack?.id {
            store.recordEarlySkip(id)
        }
        listening.breakContinuity()
    }

    private func tick(epoch token: UUID) {
        guard epoch == token else { return }
        captureListening()
        samplePosition()
        // Backgrounding, pause, seeks and track changes checkpoint immediately.
        // Throttle whole-library snapshots during uninterrupted playback.
        if abs(position - persistedPosition) >= 45 { persist() }
    }

    private func ended(epoch token: UUID) {
        guard epoch == token, wantsPlayback, activeSeek == nil, !needsSeek else { return }
        // A delayed end notification from before a same-item seek must not skip the track.
        if let item = player.currentItem {
            let end = item.duration.seconds, clock = item.currentTime().seconds
            if end.isFinite, clock.isFinite, clock + 0.1 < end { return }
        }
        captureListening(ended: true)
        if queue.advance(automatic: true) != nil {
            installSelection(autoplay: true)
        } else {
            pause()
            reachedEnd = true
            if duration > 0 { position = duration }
            updateNowPlaying()
        }
        persist()
    }

    private func failed() {
        captureListening()
        samplePosition()
        discardItem()
        listening.breakContinuity()
        wantsPlayback = false; mayResumeOccurrence = nil
        needsSeek = position > 0
        releaseSession(); updateNowPlaying(); persist()
        error = String(localized: "This audio file couldn’t be played. Try again, or import a playable copy from Files.")
    }

    private func discardItem() {
        epoch = UUID(); activeSeek = nil; isReady = false; needsSeek = false; reachedEnd = false
        loadTask?.cancel(); loadTask = nil
        subscriptions = nil
        player.pause(); player.replaceCurrentItem(with: nil)
        isPlaying = false
    }

    private func handle(_ event: SystemMediaEvent) {
        switch event {
        case .play: if !wantsPlayback { resume() }
        case .pause, .routeDisconnected: pause()
        case .toggle: toggle()
        case .next: next()
        case .previous: previous()
        case .seek(let seconds): seek(to: seconds)
        case .interruptionBegan:
            let candidate = wantsPlayback ? queue.current?.id : nil
            sessionActive = false // The system deactivated our session.
            pause(releaseAudio: false)
            mayResumeOccurrence = candidate
        case .interruptionEnded(let canResume):
            let candidate = mayResumeOccurrence; mayResumeOccurrence = nil
            if canResume, let candidate, candidate == queue.current?.id { resume() }
        case .servicesReset:
            samplePosition()
            let offset = position
            sessionActive = false
            installSelection(autoplay: false, offset: offset)
            player = AVPlayer()
            persist()
        }
    }

    private func updateNowPlaying() {
        guard let bridge else { return }
        updateArtworkIfNeeded(bridge)
        bridge.update(track: currentTrack, queue: queue, position: position, duration: duration,
                      playing: isPlaying, wantsPlayback: wantsPlayback)
    }

    private func updateArtworkIfNeeded(_ bridge: SystemMediaBridge) {
        let file = currentTrack?.artworkFileName
        guard artworkFile != file else { return }
        artworkFile = file; artworkTask?.cancel(); artworkTask = nil
        bridge.setArtwork(nil)
        guard let file, let track = currentTrack else { return }
        let library = store
        artworkTask = Task { [weak self] in
            // Decoded only after the store has checked its managed JPEG's byte and pixel bounds.
            let data = try? await library.artworkData(for: track)
            guard let self, !Task.isCancelled, self.artworkFile == file else { return }
            self.bridge?.setArtwork(data); self.updateNowPlaying()
        }
    }

    deinit { loadTask?.cancel(); artworkTask?.cancel(); sleepTask?.cancel() }
}

/// The observer must be removed from the very same AVPlayer before its opaque token is released.
private final class ItemSubscriptions {
    private let player: AVPlayer
    var observations: [NSKeyValueObservation] = []
    var notifications: [NSObjectProtocol] = []
    var time: Any?

    init(player: AVPlayer) { self.player = player }
    deinit {
        observations.forEach { $0.invalidate() }
        for token in notifications { NotificationCenter.default.removeObserver(token) }
        if let time { player.removeTimeObserver(time) }
    }
}
