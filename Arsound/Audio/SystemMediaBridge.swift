import ArsoundCore
@preconcurrency import AVFoundation
import Foundation
@preconcurrency import MediaPlayer
import UIKit

/// Value-only events cross from AVFoundation/MediaPlayer queues to the main-actor controller.
enum SystemMediaEvent: Sendable {
    case play, pause, toggle, next, previous, seek(Double)
    case interruptionBegan, interruptionEnded(canResume: Bool), routeDisconnected, servicesReset
}

/// Instantiated on the first explicit Play, not on app launch. Never removes other clients' targets.
final class SystemMediaBridge {
    private let center = MPRemoteCommandCenter.shared()
    private var commandTokens: [(MPRemoteCommand, Any)] = []
    private var notificationTokens: [NSObjectProtocol] = []
    private var artwork: MPMediaItemArtwork?
    private var hasPublished = false

    init(send: @escaping @Sendable (SystemMediaEvent) -> Void) {
        func bind(_ command: MPRemoteCommand, _ event: SystemMediaEvent) {
            let token = command.addTarget { _ in send(event); return .success }
            commandTokens.append((command, token))
        }
        bind(center.playCommand, .play)
        bind(center.pauseCommand, .pause)
        bind(center.togglePlayPauseCommand, .toggle)
        bind(center.previousTrackCommand, .previous)
        bind(center.nextTrackCommand, .next)
        let seekToken = center.changePlaybackPositionCommand.addTarget { event in
            guard let seek = event as? MPChangePlaybackPositionCommandEvent,
                  seek.positionTime.isFinite else { return .commandFailed }
            send(.seek(seek.positionTime))
            return .success
        }
        commandTokens.append((center.changePlaybackPositionCommand, seekToken))

        let notifications = NotificationCenter.default
        notificationTokens.append(notifications.addObserver(forName: AVAudioSession.interruptionNotification,
                                                            object: nil, queue: .main) { note in
            guard let value = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber,
                  let type = AVAudioSession.InterruptionType(rawValue: value.uintValue) else { return }
            switch type {
            case .began: send(.interruptionBegan)
            case .ended:
                let raw = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? NSNumber)?.uintValue ?? 0
                send(.interruptionEnded(canResume: AVAudioSession.InterruptionOptions(rawValue: raw).contains(.shouldResume)))
            @unknown default: break
            }
        })
        notificationTokens.append(notifications.addObserver(forName: AVAudioSession.routeChangeNotification,
                                                            object: nil, queue: .main) { note in
            guard let value = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber,
                  AVAudioSession.RouteChangeReason(rawValue: value.uintValue) == .oldDeviceUnavailable else { return }
            send(.routeDisconnected)
        })
        notificationTokens.append(notifications.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
                                                            object: nil, queue: .main) { _ in send(.servicesReset) })
    }

    @MainActor func setArtwork(_ data: Data?) {
        artwork = nil
        guard let data, let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { return }
        artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    @MainActor func update(track: Track?, queue: PlaybackQueue, position: Double, duration: Double,
                           playing: Bool, wantsPlayback: Bool) {
        let available = track != nil
        let index = queue.currentIndex ?? 0
        center.playCommand.isEnabled = available && !wantsPlayback
        // A Pause issued during an interruption must be able to cancel the deferred resume.
        center.pauseCommand.isEnabled = available
        center.togglePlayPauseCommand.isEnabled = available
        center.previousTrackCommand.isEnabled = available
        center.nextTrackCommand.isEnabled = available && (index + 1 < queue.entries.count || queue.repeatMode == .all)
        center.changePlaybackPositionCommand.isEnabled = available && duration > 0
        guard let track else {
            if hasPublished { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
            hasPublished = false
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyPlaybackQueueIndex: index,
            MPNowPlayingInfoPropertyPlaybackQueueCount: queue.entries.count,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyIsLiveStream: false
        ]
        if !track.artist.isEmpty { info[MPMediaItemPropertyArtist] = track.artist }
        if let album = track.album { info[MPMediaItemPropertyAlbumTitle] = album }
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        hasPublished = true
    }

    deinit {
        for (command, token) in commandTokens { command.removeTarget(token) }
        for token in notificationTokens { NotificationCenter.default.removeObserver(token) }
    }
}
