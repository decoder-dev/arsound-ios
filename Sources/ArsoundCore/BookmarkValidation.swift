import Foundation

public extension SoundCloudBookmark {
    /// Syntax check only. It never contacts SoundCloud and cannot determine the
    /// availability or permissions of a particular public-looking permalink.
    static func isValidURL(_ url: URL) -> Bool {
        guard url.baseURL == nil else { return false }
        let raw = url.absoluteString
        guard raw.utf8.count <= 2_048,
              raw.utf8.allSatisfy({ (33...126).contains($0) }),
              let separator = raw.range(of: "://"),
              raw[..<separator.lowerBound].lowercased() == "https"
        else { return false }

        // Match the *entire* literal authority. No userinfo, encoded host,
        // explicit port (even an empty one), trailing dot or subdomain.
        let remainder = raw[separator.upperBound...]
        guard let slash = remainder.firstIndex(of: "/") else { return false }
        let authority = remainder[..<slash].lowercased()
        guard authority == "soundcloud.com" || authority == "www.soundcloud.com" else { return false }
        let path = remainder[remainder.index(after: slash)...]
        let parts = path.split(separator: "/", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return false }
        // Reject percent encoding rather than decoding and normalizing it: an
        // encoded slash, query delimiter, or dot segment isn't a literal slug.
        for part in parts {
            guard (1...128).contains(part.utf8.count),
                  !part.lowercased().hasPrefix("s-"),
                  part.utf8.allSatisfy({ isAlphanumeric($0) || $0 == 45 || $0 == 95 }),
                  part.utf8.contains(where: isAlphanumeric)
            else { return false }
        }
        let creator = parts[0].lowercased()
        guard !reservedRootPaths.contains(creator) else { return false }
        if parts.count == 3 { return parts[1] == "sets" }
        return !reservedCreatorPaths.contains(parts[1].lowercased())
    }

    private static func isAlphanumeric(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
    }

    private static var reservedRootPaths: Set<String> {
        ["about", "account", "artists", "charts", "connect", "creator", "developers",
         "discover", "download", "embed", "for-artists", "go", "help", "imprint",
         "jobs", "login", "mobile", "notifications", "oauth", "oauth2", "pages",
         "people", "privacy", "pro", "search", "settings", "signin", "signup",
         "stations", "stream", "terms-of-use", "upload", "users", "you"]
    }

    private static var reservedCreatorPaths: Set<String> {
        ["albums", "comments", "followers", "following", "likes", "popular-tracks",
         "recommended", "reposts", "sets", "spotlight", "stations", "tracks"]
    }
}
