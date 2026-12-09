import SwiftUI

/// Original SF Symbol choices for the shell. No Rdio artwork, logo or wordmark is used anywhere.
enum Icons {
    static func sidebar(_ route: Route) -> String {
        switch route {
        case .home: "house"
        case .trending: "chart.line.uptrend.xyaxis"
        case .newReleases: "calendar"
        case .recommendations: "hand.thumbsup"
        case .browse: "square.grid.2x2"
        case .stations: "dot.radiowaves.left.and.right"
        case .favorites: "heart"
        case .playlists, .playlist: "music.note.list"
        case .raidio: "sparkles"
        default: "circle"
        }
    }

    static let back = "chevron.left"
    static let forward = "chevron.right"
    static let search = "magnifyingglass"
    static let caret = "chevron.down"
    static let sparkle = "sparkles"

    static let previous = "backward.end.alt.fill"
    static let next = "forward.end.alt.fill"
    static let play = "play.fill"
    static let pause = "pause.fill"
    static let shuffle = "shuffle"
    static let repeatAll = "repeat"
    static let repeatOne = "repeat.1"
    static let volume = "speaker.wave.2.fill"
    static let queue = "list.bullet"
    static let remote = "hifispeaker.fill"
    static let followingSpotify = "music.note.list"
    static let close = "xmark"
    static let moveToTop = "arrow.up"
    static let nowPlayingSpeaker = "speaker.wave.2.fill"
}
