import Foundation

/// Audio copied into this app's Media directory from a file chosen by the listener.
public struct Track: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var title: String
    public var artist: String
    public var album: String?
    public var duration: Double
    public var fileName: String
    public var addedAt: Date
    public var isFavorite: Bool
    public var lyrics: String?
    public var artworkFileName: String?

    public init(id: UUID = UUID(), title: String, artist: String = "", album: String? = nil,
                duration: Double = 0, fileName: String, addedAt: Date = Date(),
                isFavorite: Bool = false, lyrics: String? = nil, artworkFileName: String? = nil) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.fileName = fileName
        self.addedAt = addedAt
        self.isFavorite = isFavorite
        self.lyrics = lyrics
        self.artworkFileName = artworkFileName
    }
}

/// Membership is ordered; a playlist references the canonical track rather than copying its media.
public struct Playlist: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var trackIDs: [UUID]

    public init(id: UUID = UUID(), name: String, trackIDs: [UUID] = []) {
        self.id = id
        self.name = name
        self.trackIDs = trackIDs
    }
}

/// Each occurrence has its own identity, even when the same track appears twice.
public struct QueueEntry: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var trackID: UUID

    public init(id: UUID = UUID(), trackID: UUID) {
        self.id = id
        self.trackID = trackID
    }
}

public enum RepeatMode: String, Codable, Hashable, CaseIterable, Sendable {
    case off, all, one
}

/// A user-saved page, not an audio source. Validate the public URL again on opening it.
public struct SoundCloudBookmark: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var title: String
    public var url: URL

    public init(id: UUID = UUID(), title: String, url: URL) {
        self.id = id
        self.title = title
        self.url = url
    }
}

/// Versioned, atomic persistence unit. Imported source paths, credentials and audio bytes are not retained.
public struct LibrarySnapshot: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public var schemaVersion: Int
    public var tracks: [Track]
    public var playlists: [Playlist]
    public var queue: PlaybackQueue
    public var position: Double
    public var bookmarks: [SoundCloudBookmark]
    public var wave: WaveState?
    public var isWaveQueue: Bool?
    /// Absent in older v1 snapshots. An empty reference is a bookmark, not an imported playlist.
    public var yandexReferences: [YandexPlaylistReference]?
    /// User-confirmed provider page bookmarks, never audio or raw catalog data.
    public var yandexProviderMappings: [YandexProviderPlaylistMapping]?

    public init(schemaVersion: Int = LibrarySnapshot.currentSchemaVersion,
                tracks: [Track] = [], playlists: [Playlist] = [],
                queue: PlaybackQueue = PlaybackQueue(), position: Double = 0,
                bookmarks: [SoundCloudBookmark] = [], wave: WaveState? = nil, isWaveQueue: Bool? = nil,
                yandexReferences: [YandexPlaylistReference]? = nil,
                yandexProviderMappings: [YandexProviderPlaylistMapping]? = nil) {
        self.schemaVersion = schemaVersion
        self.tracks = tracks
        self.playlists = playlists
        self.queue = queue
        self.position = position
        self.bookmarks = bookmarks
        self.wave = wave
        self.isWaveQueue = isWaveQueue
        self.yandexReferences = yandexReferences
        self.yandexProviderMappings = yandexProviderMappings
    }
}
