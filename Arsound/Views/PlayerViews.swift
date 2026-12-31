import ArsoundCore
import AVKit
import ImageIO
import SwiftUI
import UIKit

/// Installed with `safeAreaInset`. Opening the player and toggling playback are sibling
/// buttons; neither sighted users nor VoiceOver users have to hit a nested gesture target.
struct MiniPlayer: View {
    let onOpen: () -> Void
    @EnvironmentObject private var player: PlaybackController
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(onOpen: @escaping () -> Void) { self.onOpen = onOpen }

    var body: some View {
        if let track = player.currentTrack {
            HStack(spacing: 4) {
                Button(action: onOpen) {
                    HStack(spacing: 12) {
                        if !typeSize.isAccessibilitySize {
                            PlayerArtwork(track: track, side: 46)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: track.title)
                                .font(.headline)
                                .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                            if !track.artist.isEmpty && !typeSize.isAccessibilitySize {
                                Text(verbatim: track.artist)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Open Now Playing")
                .accessibilityValue(Text(verbatim: [track.title, track.artist].filter { !$0.isEmpty }.joined(separator: ", ")))
                .accessibilityIdentifier("player.open")

                Button(action: player.toggle) {
                    Image(systemName: player.wantsPlayback ? "pause.fill" : "play.fill")
                        .font(.title2.weight(.semibold))
                        .frame(minWidth: 48, minHeight: 48)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(player.wantsPlayback ? Text("Pause") : Text("Play"))
                .accessibilityIdentifier("player.mini.playPause")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
            .background {
                if reduceTransparency { Color(uiColor: .systemBackground) } else { Rectangle().fill(.regularMaterial) }
            }
            .overlay(alignment: .top) { Divider().accessibilityHidden(true) }
        }
    }
}

/// Scrolls rather than clipping controls at large type sizes. In a short landscape window,
/// the artwork moves beside the controls so transport and navigation remain easy to reach.
struct NowPlayingView: View {
    @EnvironmentObject private var player: PlaybackController
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var openSheet: PlayerSheet?
    @State private var showSleepTimer = false

    var body: some View {
        NavigationStack {
            Group {
                if let current = player.currentTrack {
                    playerBody(store.track(id: current.id) ?? current)
                } else {
                    ContentUnavailableView {
                        Label("Nothing playing", systemImage: "music.note")
                    } description: {
                        Text("Choose a track from your library to begin.")
                    } actions: {
                        Button("Close Player") { dismiss() }
                    }
                }
            }
            .navigationTitle("Now Playing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: { dismiss() }) {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("player.close")
                }
                ToolbarItem(placement: .primaryAction) {
                    PlayerOutputPicker().frame(width: 44, height: 44)
                }
            }
        }
        .presentationDragIndicator(.visible)
        .confirmationDialog("Sleep timer", isPresented: $showSleepTimer, titleVisibility: .visible) {
            ForEach([15, 30, 45, 60], id: \.self) { minutes in
                Button("\(minutes) minutes") { player.setSleepTimer(minutes: minutes) }
            }
            if player.sleepRemaining != nil {
                Button("Turn off timer", role: .destructive) { player.setSleepTimer(minutes: nil) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $openSheet) { sheet in
            switch sheet {
            case .queue:
                QueueView()
            case .lyrics(let trackID):
                LyricsView(trackID: trackID)
            }
        }
    }

    private func playerBody(_ track: Track) -> some View {
        GeometryReader { proxy in
            let wide = proxy.size.width >= 620 && !typeSize.isAccessibilitySize
            let availableWidth = max(0, proxy.size.width - 40)
            let side = wide
                ? min(300, availableWidth * 0.35, max(120, proxy.size.height - 44))
                : min(360, availableWidth, max(108, proxy.size.height * (typeSize.isAccessibilitySize ? 0.20 : 0.40)))
            ScrollView {
                if wide {
                    HStack(alignment: .center, spacing: 32) {
                        PlayerArtwork(track: track, side: side)
                        details(track)
                    }
                    .frame(maxWidth: 840)
                    .padding(.horizontal, 20)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                } else {
                    VStack(spacing: 20) {
                        PlayerArtwork(track: track, side: side)
                        details(track)
                    }
                    .frame(maxWidth: 480)
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 24)
                    .frame(maxWidth: .infinity)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func details(_ track: Track) -> some View {
        let entryID = player.queue.current?.id
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: track.title)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("player.title")
                if !track.artist.isEmpty {
                    Text(verbatim: track.artist).font(.title3).foregroundStyle(.secondary)
                }
                if let album = track.album, !album.isEmpty {
                    Text(verbatim: album).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            PlayerTimeline(position: player.position, duration: player.duration) { seconds in
                // A late drag-end must not seek another occurrence, even of the same recording.
                guard let entryID, player.queue.current?.id == entryID else { return }
                player.seek(to: seconds)
            }
            .id(entryID)
            transport
            Divider().accessibilityHidden(true)
            utilities(track)
            if player.isWaveQueue {
                Button {
                    Task { await player.markNotForMe(track.id) }
                } label: {
                    Label("Not for Me", systemImage: "hand.thumbsdown")
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("wave.notForMe")
            }
        }
    }

    @ViewBuilder private var transport: some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: 8) {
                HStack {
                    Spacer(minLength: 0); previousButton; Spacer(minLength: 0)
                    playPauseButton
                    Spacer(minLength: 0); nextButton; Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 4) {
                    shuffleButton
                    repeatButton
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
        } else {
            HStack(spacing: 0) {
                shuffleButton; Spacer(minLength: 0)
                previousButton; Spacer(minLength: 0)
                playPauseButton; Spacer(minLength: 0)
                nextButton; Spacer(minLength: 0); repeatButton
            }
            .buttonStyle(.plain)
        }
    }

    private var shuffleButton: some View {
        Button(action: player.toggleShuffle) {
            HStack(spacing: 1) {
                ModeGlyph(symbol: "shuffle", enabled: player.queue.shuffleEnabled)
                if typeSize.isAccessibilitySize { Text("Shuffle").font(.caption) }
            }
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Shuffle")
        .accessibilityValue(player.queue.shuffleEnabled ? Text("On") : Text("Off"))
        .accessibilityAddTraits(player.queue.shuffleEnabled ? .isSelected : [])
        .accessibilityIdentifier("player.shuffle")
    }

    private var previousButton: some View {
        Button(action: player.previous) {
            Image(systemName: "backward.fill").font(.system(size: typeSize.isAccessibilitySize ? 30 : 24))
                .frame(minWidth: 48, minHeight: 48).contentShape(Rectangle())
        }
        .accessibilityLabel("Previous track")
        .accessibilityIdentifier("player.previous")
    }

    private var playPauseButton: some View {
        Button(action: player.toggle) {
            Image(systemName: player.wantsPlayback ? "pause.fill" : "play.fill")
                .font(.system(size: typeSize.isAccessibilitySize ? 30 : 24, weight: .semibold))
                .foregroundStyle(Color(uiColor: .systemBackground))
                .frame(width: 62, height: 62)
                .background { Circle().fill(Color.primary) }
                .contentShape(Circle())
        }
        .accessibilityLabel(player.wantsPlayback ? Text("Pause") : Text("Play"))
        .accessibilityIdentifier("player.playPause")
    }

    private var nextButton: some View {
        Button(action: player.next) {
            Image(systemName: "forward.fill").font(.system(size: typeSize.isAccessibilitySize ? 30 : 24))
                .frame(minWidth: 48, minHeight: 48).contentShape(Rectangle())
        }
        .accessibilityLabel("Next track")
        .accessibilityIdentifier("player.next")
        .disabled(!canSkipForward)
    }

    private var repeatButton: some View {
        Button {
            switch player.queue.repeatMode {
            case .off: player.setRepeat(.all)
            case .all: player.setRepeat(.one)
            case .one: player.setRepeat(.off)
            }
        } label: {
            HStack(spacing: 1) {
                ModeGlyph(symbol: player.queue.repeatMode == .one ? "repeat.1" : "repeat",
                          enabled: player.queue.repeatMode != .off)
                if typeSize.isAccessibilitySize { Text("Repeat").font(.caption) }
            }
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Repeat")
        .accessibilityValue(repeatDescription)
        .accessibilityHint("Cycles through off, all tracks and one track.")
        .accessibilityIdentifier("player.repeat")
    }

    private var canSkipForward: Bool {
        guard let index = player.queue.currentIndex else { return false }
        return index + 1 < player.queue.entries.count || player.queue.repeatMode == .all
    }

    private var repeatDescription: Text {
        switch player.queue.repeatMode {
        case .off: return Text("Off")
        case .all: return Text("All tracks")
        case .one: return Text("One track")
        }
    }

    private func utilities(_ track: Track) -> some View {
        // Exactly three controls, not an adaptive grid that can allocate an empty fourth
        // narrow cell. Use the full available width and let large type stack the controls.
        let stacked = typeSize >= .xxLarge
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        return layout {
            Button { openSheet = .queue } label: {
                utilityLabel("Queue", symbol: "list.bullet", stacked: stacked)
            }
            .accessibilityIdentifier("player.queue")
            Button { openSheet = .lyrics(track.id) } label: {
                utilityLabel("Lyrics", symbol: "text.quote", stacked: stacked)
            }
            .accessibilityIdentifier("player.lyrics")
            Button { showSleepTimer = true } label: {
                utilityLabel("Timer", symbol: player.sleepRemaining == nil ? "moon" : "moon.fill",
                             stacked: stacked, remaining: player.sleepRemaining)
            }
            // Preserve the actual visible label for accessibility, rather than replacing
            // it with a different label that leaves the text as a separate audit node.
            .accessibilityHint("Sleep timer")
            .accessibilityValue(player.sleepRemaining.map { Text(verbatim: PlayerTime.spoken($0)) } ?? Text("Off"))
            .accessibilityIdentifier("player.sleep")
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .transaction { if reduceMotion { $0.disablesAnimations = true } }
    }

    private func utilityLabel(_ title: LocalizedStringKey, symbol: String, stacked: Bool,
                              remaining: TimeInterval? = nil) -> some View {
        let layout = stacked
            ? AnyLayout(HStackLayout(alignment: .center, spacing: 10))
            : AnyLayout(VStackLayout(alignment: .center, spacing: 5))
        return layout {
            Image(systemName: symbol)
                .font(.title3)
                .accessibilityHidden(true)
            VStack(alignment: stacked ? .leading : .center, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if let remaining {
                    Text(verbatim: PlayerTime.clock(remaining))
                        .font(.caption.monospacedDigit())
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityHidden(true) // The enclosing button exposes the spoken time.
                }
            }
        }
        .multilineTextAlignment(stacked ? .leading : .center)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: stacked ? .leading : .center)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

}

private enum PlayerSheet: Identifiable {
    case queue, lyrics(UUID)

    var id: String {
        switch self {
        case .queue: return "queue"
        case .lyrics(let id): return "lyrics-\(id.uuidString)"
        }
    }
}

/// The small dot provides a persistent non-color cue for active shuffle/repeat modes.
private struct ModeGlyph: View {
    let symbol: String
    let enabled: Bool

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 19, weight: .semibold))
            .foregroundStyle(enabled ? Color.accentColor : Color.primary)
            .frame(width: 44, height: 44)
            .overlay(alignment: .bottom) {
                if enabled { Circle().fill(Color.primary).frame(width: 4, height: 4).padding(.bottom, 3) }
            }
            .contentShape(Rectangle())
    }
}

private struct PlayerTimeline: View {
    let position: Double
    let duration: Double
    let onSeek: (Double) -> Void
    @State private var editing = false
    @State private var draft: Double?
    @Environment(\.dynamicTypeSize) private var typeSize

    init(position: Double, duration: Double, onSeek: @escaping (Double) -> Void) {
        self.position = position
        self.duration = duration
        self.onSeek = onSeek
    }

    private var length: Double { duration.isFinite ? max(0, duration) : 0 }
    private var time: Double { clamp(draft ?? position) }
    private func clamp(_ value: Double) -> Double { value.isFinite ? min(max(0, value), length) : 0 }

    var body: some View {
        VStack(spacing: 0) {
            Slider(value: Binding(
                get: { length > 0 ? time / length : 0 },
                set: { fraction in
                    let target = clamp(fraction * length)
                    if editing { draft = target } else if length > 0 { onSeek(target) }
                }
            ), in: 0...1, onEditingChanged: { began in
                if began {
                    draft = clamp(position)
                    editing = true
                } else {
                    let target = draft
                    editing = false
                    draft = nil
                    if let target, length > 0 { onSeek(clamp(target)) }
                }
            }) { Text("Playback position") }
            .frame(minHeight: 44)
            .disabled(length <= 0)
            .accessibilityLabel("Playback position")
            .accessibilityValue(Text("\(PlayerTime.spoken(time)) of \(PlayerTime.spoken(length))"))
            .accessibilityAdjustableAction { direction in
                guard length > 0 else { return }
                switch direction {
                case .increment: onSeek(clamp(time + 15))
                case .decrement: onSeek(clamp(time - 15))
                @unknown default: break
                }
            }
            .accessibilityIdentifier("player.seek")
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        elapsedClock
                        remainingClock
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        elapsedClock
                        Spacer()
                        remainingClock
                    }
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(Color.primary)
        }
    }

    // Keep the spoken label equal to the visible text. The hint explains each clock,
    // without replacing its accessible text with a longer phrase that cannot fit.
    private var elapsedClock: some View {
        Text(verbatim: PlayerTime.clock(time))
            .fixedSize(horizontal: true, vertical: true)
            .accessibilityHint("Elapsed time")
            .accessibilityValue(Text(verbatim: PlayerTime.spoken(time)))
    }

    private var remainingClock: some View {
        Text(verbatim: length > 0 ? "−" + PlayerTime.clock(length - time) : "–:––")
            .fixedSize(horizontal: true, vertical: true)
            .accessibilityHint("Remaining time")
            .accessibilityValue(Text(verbatim: PlayerTime.spoken(max(0, length - time))))
    }
}

private enum PlayerTime {
    private static let spokenFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .full
        formatter.zeroFormattingBehavior = .dropAll
        return formatter
    }()

    // Also handles absent duration, indefinite AVAsset times, and malformed metadata.
    static func clock(_ interval: TimeInterval) -> String {
        let seconds = Int(safe(interval))
        let hours = seconds / 3_600
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, seconds / 60 % 60, seconds % 60) }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    static func spoken(_ interval: TimeInterval) -> String {
        let whole = safe(interval).rounded(.down)
        guard whole >= 1, let value = spokenFormatter.string(from: whole), !value.isEmpty else {
            return String(localized: "0 seconds")
        }
        return value
    }

    private static func safe(_ value: Double) -> Double {
        value.isFinite ? min(Double(Int32.max), max(0, value)) : 0
    }
}

/// The only image source is an imported local cover. Image I/O samples directly to the target
/// size off the main actor. Failed or missing covers get the same quiet, original disc mark.
struct PlayerArtwork: View {
    let track: Track
    let side: CGFloat
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.displayScale) private var displayScale
    @State private var image: CGImage?
    @State private var loadedFile: String?

    init(track: Track, side: CGFloat) {
        self.track = track
        self.side = side
    }

    private static let thumbnails: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 120
        cache.totalCostLimit = 20 * 1024 * 1024
        return cache
    }()

    private struct Request: Equatable, Sendable {
        let fileName: String?
        let pixels: Int
    }

    var body: some View {
        let pixels = Int(min(1024, max(64, (side * displayScale).rounded(.up))))
        let request = Request(fileName: track.artworkFileName, pixels: pixels)
        ZStack {
            if let image, let loadedFile, loadedFile == track.artworkFileName {
                Image(decorative: image, scale: displayScale)
                    .resizable().scaledToFill()
            } else {
                Color(uiColor: .secondarySystemGroupedBackground)
                Circle().fill(Color.accentColor.opacity(0.13)).padding(side * 0.13)
                Circle().strokeBorder(Color.accentColor.opacity(0.22), lineWidth: 1).padding(side * 0.21)
                Circle().strokeBorder(Color.accentColor.opacity(0.19), lineWidth: 1).padding(side * 0.25)
                Image(systemName: "music.note")
                    .font(.system(size: max(14, side * 0.22), weight: .medium))
                    .foregroundStyle(.primary)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: min(18, side * 0.16), style: .continuous))
        .accessibilityHidden(true)
        .task(id: request) {
            guard let name = request.fileName else {
                if !Task.isCancelled { loadedFile = nil; image = nil }
                return
            }
            let key = "\(track.id.uuidString):\(name):\(request.pixels)" as NSString
            if let cached = Self.thumbnails.object(forKey: key) {
                guard !Task.isCancelled else { return }
                image = cached; loadedFile = name
                return
            }
            guard let data = try? await store.artworkData(for: track), !Task.isCancelled else { return }
            let thumbnail = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let source = CGImageSourceCreateWithData(data as CFData,
                    [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: request.pixels
                ]
                return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            }.value
            guard !Task.isCancelled else { return }
            if let thumbnail {
                Self.thumbnails.setObject(thumbnail, forKey: key, cost: thumbnail.bytesPerRow * thumbnail.height)
            }
            image = thumbnail
            loadedFile = name
        }
    }
}

/// The system owns discovery, route names, and the AirPlay picker; no network discovery
/// or private playback routing is implemented by this app.
private struct PlayerOutputPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        picker.tintColor = .label
        picker.activeTintColor = .systemBlue
        picker.accessibilityIdentifier = "player.audioOutput"
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
