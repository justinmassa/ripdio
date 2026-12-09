import SwiftUI
import RIPdioKit

/// Stations (spec 5.7): You FM, the stations you played lately, the AutoPlay switch and the
/// adventurousness slider.
struct StationsView: View {
    let model: AppModel
    @State private var recents: [StationSeed] = []

    var body: some View {
        @Bindable var model = model
        DiscoveryPage(model: model, title: "Stations") {
            DiscoveryHeading(title: "Start listening", top: 8)
            TileGrid {
                StationTile(model: model, seed: StationSeed(kind: .youFM, adventurousness: model.adventurousness),
                            subtitle: "Your favorites, and more")
            }
            if model.isBuildingStation {
                PageNote(text: "Building your station\u{2026}")
            }
            DiscoveryHeading(title: "Tuning")
            VStack(alignment: .leading, spacing: 22) {
                Toggle(isOn: $model.autoPlay) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("AutoPlay")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.rdio(.textPrimary))
                        Text("When your queue runs out, keep playing similar music.")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.rdio(.textSecondary))
                    }
                }
                .toggleStyle(.switch)
                .fixedSize()
                AdventurousnessSlider(value: $model.adventurousness)
            }
            if !recents.isEmpty {
                DiscoveryHeading(title: "Recent stations")
                TileGrid {
                    ForEach(recents, id: \.kind) { seed in
                        StationTile(model: model, seed: seed, subtitle: "Station")
                    }
                }
            }
        }
        .task(id: model.coordinator.queue.current?.id) {
            recents = model.coordinator.recentStations(limit: 12)
        }
    }
}

/// A station in the grid: radio art in the standard tile size, title, and a play circle on hover.
/// The whole tile is one button (art, title and subtitle), so a click anywhere on it and an
/// accessibility press both start the station.
private struct StationTile: View {
    let model: AppModel
    let seed: StationSeed
    let subtitle: String
    @State private var hover = false

    private let side = RdioTheme.Metric.gridTile

    var body: some View {
        Button {
            model.startStation(seed.kind, gesture: PlayGesture.current())
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    Color.rdio(.hairline)
                    Image(systemName: seed.kind == .youFM ? "person.wave.2" : "dot.radiowaves.left.and.right")
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(Color.rdio(.textSecondary))
                    if hover {
                        PlayCircle()
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                            .padding(10)
                    }
                }
                .frame(width: side, height: side)
                Text(seed.kind.displayTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.rdio(.textPrimary))
                    .lineLimit(1)
                    .padding(.top, 8)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.rdio(.textSecondary))
                    .lineLimit(1)
                    .padding(.top, 2)
            }
            .frame(width: side, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel("Play \(seed.kind.displayTitle)")
    }
}
