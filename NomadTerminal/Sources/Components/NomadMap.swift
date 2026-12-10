import SwiftUI
import MapboxMaps

/// One place for how Nomad maps look. Default is Mapbox Standard in its
/// bright daytime preset (colorful terrain, water, forests, 3D buildings)
/// — satellite is an opt-in toggle, not the first impression, because
/// raw imagery reads dark and muddy, especially in autumn/winter.
/// Offline tiles already cover both `.standard` and `.standardSatellite`.
enum NomadMap {
    /// Time-of-day lighting, but only dims when it's actually evening.
    static var lightPreset: StandardLightPreset {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<6: return .dawn
        case 6..<20: return .day
        case 20..<22: return .dusk
        default: return .night
        }
    }

    static func style(satellite: Bool) -> MapboxMaps.MapStyle {
        satellite ? .standardSatellite(lightPreset: lightPreset) : .standard(lightPreset: lightPreset)
    }

    // MARK: 3D

    /// Real 3D relief, at every zoom. Mapbox Standard alone shows mountains only when
    /// zoomed out and goes flat close in, which is exactly where a route is read; this
    /// pins the terrain on with a constant exaggeration.
    static let demSourceId = "nomad-dem"
    static let demTileset = "mapbox://mapbox.mapbox-terrain-dem-v1"
    static let terrainExaggeration = 1.4

    /// The user's 2D / 3D choice, shared by every map and remembered. 3D by default.
    static let prefers3DKey = "io.nomadterminal.map3D"
    static var prefers3D: Bool {
        get { UserDefaults.standard.object(forKey: prefers3DKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: prefers3DKey) }
    }

    /// Camera tilt for a whole-route / overview camera in 3D.
    static let overviewPitch: CGFloat = 55
    static func pitch(_ is3D: Bool) -> CGFloat { is3D ? overviewPitch : 0 }
}

/// Drop into any `Map { }` to get the relief in 3D.
struct NomadTerrain: MapContent {
    var body: some MapContent {
        RasterDemSource(id: NomadMap.demSourceId).url(NomadMap.demTileset).maxzoom(14)
        Terrain(sourceId: NomadMap.demSourceId).exaggeration(NomadMap.terrainExaggeration)
    }
}
