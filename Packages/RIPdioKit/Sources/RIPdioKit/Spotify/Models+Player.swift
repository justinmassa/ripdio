import Foundation

public struct Device: Codable, Sendable, Hashable {
    /// Nil for some restricted devices.
    public let id: String?
    public let name: String
    public let type: String
    public let isActive: Bool
    public let volumePercent: Int?

    public init(id: String?, name: String, type: String, isActive: Bool, volumePercent: Int?) {
        self.id = id; self.name = name; self.type = type; self.isActive = isActive
        self.volumePercent = volumePercent
    }
}

public struct PlaybackState: Codable, Sendable {
    public let device: Device?
    public let isPlaying: Bool
    public let progressMs: Int?
    public let item: Track?
    public let context: ContextRef?
    public let shuffle: Bool
    public let repeatMode: RepeatMode

    private enum CodingKeys: String, CodingKey {
        case device, isPlaying, progressMs, item, context
        case shuffle = "shuffleState", repeatMode = "repeatState"
    }

    public init(device: Device?, isPlaying: Bool, progressMs: Int?, item: Track?, context: ContextRef?,
                shuffle: Bool, repeatMode: RepeatMode) {
        self.device = device; self.isPlaying = isPlaying; self.progressMs = progressMs; self.item = item
        self.context = context; self.shuffle = shuffle; self.repeatMode = repeatMode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        device = try c.decodeIfPresent(Device.self, forKey: .device)
        isPlaying = try c.decodeIfPresent(Bool.self, forKey: .isPlaying) ?? false
        progressMs = try c.decodeIfPresent(Int.self, forKey: .progressMs)
        item = try? c.decodeIfPresent(Track.self, forKey: .item)  // podcast episodes don't fit Track
        context = try? c.decodeIfPresent(ContextRef.self, forKey: .context)
        shuffle = try c.decodeIfPresent(Bool.self, forKey: .shuffle) ?? false
        repeatMode = try c.decodeIfPresent(RepeatMode.self, forKey: .repeatMode) ?? .off
    }
}
