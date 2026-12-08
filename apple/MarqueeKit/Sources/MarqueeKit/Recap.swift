import Foundation
import MarqueeAPI

public typealias ListeningRecap = Components.Schemas.ListeningRecap
public typealias RecapEntry = Components.Schemas.RecapEntry
public typealias MuseVideoResult = Components.Schemas.MuseVideoResult

/// Year in music (MUSIC-22) and Muse for movies and shows (USER-15).
@MainActor
public extension AppSession {
    private var recapAPI: Client {
        get throws {
            guard let client else { throw MarqueeError(t("Not connected")) }
            return client
        }
    }

    /// Years with music in your history, newest first.
    func recapYears() async throws -> [Int] {
        try await recapAPI.recapYears().ok.body.json
    }

    func recap(year: Int) async throws -> ListeningRecap {
        try await recapAPI.listeningRecap(query: .init(year: year)).ok.body.json
    }

    /// Makes (or refreshes) "Your Top Songs <year>".
    func saveRecapPlaylist(year: Int) async throws -> Playlist {
        switch try await recapAPI.recapPlaylist(query: .init(year: year)) {
        case .created(let c): return try c.body.json
        case .notFound: throw MarqueeError(t("There's no music to save for {year}.", ["year": String(year)]))
        default: throw MarqueeError(t("Couldn't save the playlist."))
        }
    }

    /// Movies and shows matching a description, best first; with `includeVod`, films and series
    /// on demand that fit too (in `vod`).
    func museVideo(_ prompt: String, library: Int64? = nil, limit: Int = 40, includeVod: Bool = false) async throws -> MuseVideoResult {
        switch try await recapAPI.museVideo(body: .json(.init(prompt: prompt, libraryId: library, limit: limit,
                                                              includeVod: includeVod ? true : nil))) {
        case .ok(let ok): return try ok.body.json
        case .badRequest(let r): throw MarqueeError((try? r.body.json.message) ?? t("Muse didn't understand that."))
        case .serviceUnavailable(let r): throw MarqueeError((try? r.body.json.message) ?? t("Muse isn't available right now."))
        default: throw MarqueeError(t("Muse didn't answer."))
        }
    }
}

/// Example Muse prompts for movies and shows; show them with t(prompt).
public let videoMuseSuggestions = [tk("90s sci-fi with time travel"), tk("feel-good comedy under 90 minutes"),
                                   tk("acclaimed war films I haven't seen"), tk("family animation")]
