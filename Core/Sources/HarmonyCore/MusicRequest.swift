import Foundation

/// What someone asked Siri to play, in the parts Siri made out.
public struct MusicRequest: Equatable, Sendable {
    public enum Kind: Sendable { case any, song, album, artist, genre, playlist }
    public var kind: Kind
    public var name: String?
    public var artist: String?
    public var album: String?
    public var genre: String?

    public init(
        kind: Kind = .any, name: String? = nil, artist: String? = nil, album: String? = nil, genre: String? = nil
    ) {
        self.kind = kind
        self.name = name
        self.artist = artist
        self.album = album
        self.genre = genre
    }
}

/// Something in the library that a request can mean.
public enum MusicMatch: Hashable, Sendable {
    case song(Song), album(Album), artist(Artist), playlist(Playlist), genre(Genre)
    case favorites
    /// The whole library.
    case everything
    /// "Play music": whatever was playing, or else anything.
    case anything

    public var title: String {
        switch self {
        case .song(let song): song.title
        case .album(let album): album.name
        case .artist(let artist): artist.name
        case .playlist(let playlist): playlist.name
        case .genre(let genre): genre.name
        case .favorites: "Favorite Songs"
        case .everything: "All Songs"
        case .anything: "Music"
        }
    }

    public var artistName: String? {
        switch self {
        case .song(let song): song.artistName
        case .album(let album): album.artistName
        default: nil
        }
    }

    /// Names the same thing in a later request, as Siri hands back what it was given.
    public var id: String {
        switch self {
        case .song(let song): "song:\(song.id)"
        case .album(let album): "album:\(album.id)"
        case .artist(let artist): "artist:\(artist.id)"
        case .playlist(let playlist): "playlist:\(playlist.id)"
        case .genre(let genre): "genre:\(genre.name)"
        case .favorites: "favorites"
        case .everything: "everything"
        case .anything: "anything"
        }
    }
}

/// Finds what a request means in the library. Speech comes without accents, punctuation or capitals and is
/// sometimes misheard, so names are compared loosely and the closest win.
public struct MusicFinder: Sendable {
    /// Names are prepared once, as every request compares all of them several times.
    private let songs: [(song: Song, title: SpokenName, artist: SpokenName, albumArtist: SpokenName, album: SpokenName)]
    private let albums: [(album: Album, name: SpokenName, artist: SpokenName)]
    private let artists: [(artist: Artist, name: SpokenName)]
    private let genres: [(genre: Genre, name: SpokenName)]
    private let playlists: [(playlist: Playlist, name: SpokenName)]

    public init(songs: [Song], albums: [Album], artists: [Artist], genres: [Genre], playlists: [Playlist]) {
        // Songs share their artists and albums.
        var known: [String: SpokenName] = [:]
        func shared(_ name: String) -> SpokenName {
            if let name = known[name] { return name }
            let spoken = SpokenName(name)
            known[name] = spoken
            return spoken
        }
        self.songs = songs.map {
            (
                $0, SpokenName($0.title), shared($0.artistName), shared($0.albumArtist ?? $0.artistName),
                shared($0.album ?? "")
            )
        }
        self.albums = albums.map { ($0, shared($0.name), shared($0.artistName)) }
        self.artists = artists.map { ($0, shared($0.name)) }
        self.genres = genres.map { ($0, SpokenName($0.name)) }
        self.playlists = playlists.map { ($0, SpokenName($0.name)) }
    }

    /// The best matches, closest first.
    public func matches(for request: MusicRequest, limit: Int = 10) -> [MusicMatch] {
        best(of: [request], limit: limit)
    }

    /// The best matches for words as they were spoken, such as "Yellow by Coldplay" or "my road trip playlist".
    public func matches(for phrase: String, limit: Int = 10) -> [MusicMatch] {
        best(of: Self.readings(of: phrase), limit: limit)
    }

    private func best(of requests: [MusicRequest], limit: Int) -> [MusicMatch] {
        var found = requests.flatMap(scored)
        // "The album Yellow" can turn out to be a song.
        if found.isEmpty {
            found = requests.filter { $0.kind != .any && $0.name != nil }.flatMap { request in
                var request = request
                request.kind = .any
                return scored(request)
            }
        }
        var seen = Set<String>()
        return found.enumerated()
            .sorted { ($1.element.score, $0.offset) < ($0.element.score, $1.offset) }
            .map(\.element.match).filter { seen.insert($0.id).inserted }.prefix(limit).map { $0 }
    }

    // MARK: Scoring

    private typealias Scored = (match: MusicMatch, score: Int)

    /// Matches in the order that settles a tie: an album's title song, for example, comes after the album.
    private func scored(_ request: MusicRequest) -> [Scored] {
        guard let name = request.name.map(SpokenName.init), !name.isEmpty else { return unnamed(request) }
        let artist = request.artist.map(SpokenName.init), album = request.album.map(SpokenName.init)
        func wants(_ kind: MusicRequest.Kind) -> Bool { request.kind == .any || request.kind == kind }
        func by(_ name: SpokenName) -> Bool { artist.map { $0.score(name) > 0 } ?? true }

        var found: [Scored] = []
        func add(_ match: MusicMatch, _ score: Int) { if score > 0 { found.append((match, score)) } }
        if artist == nil, album == nil {
            if wants(.playlist) { for item in playlists { add(.playlist(item.playlist), name.score(item.name)) } }
            if let general = Self.general[name.text] { add(general, 98) }
            if wants(.artist) { for item in artists { add(.artist(item.artist), name.score(item.name)) } }
        }
        if wants(.album), album == nil {
            for item in albums {
                let score = name.score(item.name)
                if score > 0, by(item.artist) { add(.album(item.album), score) }
            }
        }
        if wants(.song) {
            for item in songs {
                let score = name.score(item.title)
                guard score > 0, by(item.artist) || by(item.albumArtist) else { continue }
                if album.map({ $0.score(item.album) > 0 }) ?? true { add(.song(item.song), score) }
            }
        }
        if wants(.genre), artist == nil, album == nil {
            for item in genres { add(.genre(item.genre), name.score(item.name)) }
        }
        return found
    }

    /// Requests such as "songs by Coldplay", which name no title.
    private func unnamed(_ request: MusicRequest) -> [Scored] {
        if let album = request.album {
            return scored(MusicRequest(kind: .album, name: album, artist: request.artist))
        }
        if let artist = request.artist { return scored(MusicRequest(kind: .artist, name: artist)) }
        if let genre = request.genre { return scored(MusicRequest(kind: .genre, name: genre)) }
        return request.kind == .any || request.kind == .song ? [(.anything, 100)] : []
    }

    /// Words that mean a part of the library rather than something in it.
    private static let general: [String: MusicMatch] = {
        var words: [String: MusicMatch] = [:]
        for word in ["music", "some music", "something", "anything"] { words[word] = .anything }
        for word in ["my music", "songs", "my songs", "all songs", "all my songs", "all music", "all my music"]
            + ["everything", "library", "my library"]
        {
            words[word] = .everything
        }
        for favorite in ["favorite", "favourite"] {
            for word in ["\(favorite)s", "\(favorite) songs", "\(favorite) music"] {
                words[word] = .favorites
                words["my \(word)"] = .favorites
            }
        }
        for word in ["liked songs", "my liked songs", "songs i like", "starred songs"] { words[word] = .favorites }
        return words
    }()

    // MARK: Phrases

    /// The ways to take a phrase apart, the most literal first: "Stand by Me" is a title before it's a song by "Me".
    static func readings(of phrase: String) -> [MusicRequest] {
        var readings = [MusicRequest(name: phrase)]
        func add(_ request: MusicRequest) { if !readings.contains(request) { readings.append(request) } }

        var text = SpokenName(phrase).text
        while let filler = ["play ", "some ", "my ", "the "].first(where: text.hasPrefix) {
            text.removeFirst(filler.count)
        }
        add(MusicRequest(name: text))
        for (word, kind) in kinds {
            if text.hasPrefix(word + " ") {
                add(MusicRequest(kind: kind, name: String(text.dropFirst(word.count + 1))))
            }
            if text.hasSuffix(" " + word) { add(MusicRequest(kind: kind, name: String(text.dropLast(word.count + 1)))) }
        }
        for word in [" songs", " music", " tracks"] where text.hasSuffix(word) {
            add(MusicRequest(name: String(text.dropLast(word.count))))
        }
        for (separator, isArtist) in [(" by ", true), (" from ", false), (" on ", false)] {
            var start = text.startIndex
            while let split = text.range(of: separator, range: start..<text.endIndex) {
                start = text.index(before: split.upperBound)
                var title = String(text[..<split.lowerBound]), kind = MusicRequest.Kind.any
                let rest = String(text[split.upperBound...])
                for (word, named) in kinds where title.hasPrefix(word + " ") {
                    title.removeFirst(word.count + 1)
                    kind = named
                }
                let isGeneral = general[title] != nil || title == "tracks"
                if isArtist {
                    add(MusicRequest(kind: kind, name: isGeneral ? nil : title, artist: rest))
                } else {
                    let album = rest.hasPrefix("album ") ? String(rest.dropFirst(6)) : rest
                    add(MusicRequest(kind: kind, name: isGeneral ? nil : title, album: album))
                }
            }
        }
        return readings
    }

    private static let kinds: [(String, MusicRequest.Kind)] = [
        ("playlist", .playlist), ("album", .album), ("song", .song), ("track", .song), ("artist", .artist),
    ]
}

/// A name as someone says it, to compare with the names of songs and artists.
struct SpokenName {
    /// Plain lowercase words, without a leading "the".
    let text: String
    /// The same without spaces.
    private let joined: [UInt8]
    /// Without what follows the name proper, such as "(2011 Remaster)", if anything does.
    private let short: String?
    private let shortJoined: [UInt8]
    var isEmpty: Bool { text.isEmpty }

    init(_ name: String) {
        text = Self.plain(name)
        joined = Self.joined(text)
        let proper = Self.withoutNote(name)
        short = proper.map(Self.plain)
        shortJoined = short.map(Self.joined) ?? joined
    }

    /// How well a name fits what was said, from 0 to 100.
    func score(_ name: SpokenName) -> Int {
        guard !text.isEmpty, !name.text.isEmpty else { return 0 }
        if name.text == text { return 100 }
        // "Yellow (2011 Remaster)" is asked for as "Yellow".
        if name.short == text { return 96 }
        // "AC/DC" and "acdc", or "Blink-182" and "blink182".
        if name.joined == joined { return 94 }
        if name.joined.count > joined.count {
            if name.text.hasPrefix(text + " ") { return 80 }
            if " \(name.text) ".contains(" \(text) ") { return 70 }
        }
        // A letter or two misheard, in a name long enough for that to mean anything.
        let allowed = joined.count / 5
        guard allowed > 0, abs(name.shortJoined.count - joined.count) <= allowed else { return 0 }
        let distance = Self.distance(joined, name.shortJoined, limit: allowed)
        return distance <= allowed ? 60 - distance : 0
    }

    private static func joined(_ text: String) -> [UInt8] { text.utf8.filter { $0 != UInt8(ascii: " ") } }

    private static func plain(_ name: String) -> String {
        let simple = name.utf8.allSatisfy { $0 < 128 }
        let folded =
            simple
            ? name.lowercased()
            : name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        var words = ""
        words.reserveCapacity(folded.utf8.count)
        for character in folded.unicodeScalars {
            switch character {
            case "a"..."z", "0"..."9": words.unicodeScalars.append(character)
            case "&", "+": words += " and "
            case "'", "’", "‘", "`": break
            case _ where character.properties.isAlphabetic || character.properties.numericType != nil:
                words.unicodeScalars.append(character)
            default: words += " "
            }
        }
        var parts = words.split(separator: " ")
        if parts.count > 1, parts[0] == "the" { parts.removeFirst() }
        // A title of only symbols, such as "÷".
        guard !parts.isEmpty else { return folded.trimmingCharacters(in: .whitespacesAndNewlines) }
        return parts.joined(separator: " ")
    }

    /// The name before "(Live)", "[Deluxe]", "- Remastered" or "feat. Someone", or nil if it has nothing like it.
    private static func withoutNote(_ name: String) -> String? {
        let ends = [" (", " [", " - ", " – ", " feat. ", " feat ", " ft. "].compactMap {
            name.range(of: $0, options: .caseInsensitive)?.lowerBound
        }
        guard let end = ends.min(), end > name.startIndex else { return nil }
        return String(name[..<end])
    }

    /// How many letters differ, giving up past `limit`.
    private static func distance(_ a: [UInt8], _ b: [UInt8], limit: Int) -> Int {
        var row = Array(0...b.count)
        for (above, letter) in a.enumerated() {
            var diagonal = row[0], least = above + 1
            row[0] = above + 1
            for column in b.indices {
                let value = min(row[column + 1] + 1, row[column] + 1, diagonal + (letter == b[column] ? 0 : 1))
                diagonal = row[column + 1]
                row[column + 1] = value
                least = min(least, value)
            }
            if least > limit { return limit + 1 }
        }
        return row[b.count]
    }
}
