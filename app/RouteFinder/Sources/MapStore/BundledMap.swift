import Foundation

/// The map the app ships with, copied into the package by `sync_map_assets.sh`. Committed, so a teammate can build the
/// app without the converter's environment; `BundledAssetTests` keeps the copy honest.
public enum BundledMap {
    /// The outdoor network is imported from OpenStreetMap, whose licence requires this to stay visible on the map; the text matches the package manifest.
    public static let attribution = "© OpenStreetMap contributors, ODbL — openstreetmap.org/copyright"

    public static func load() -> Result<MapGraph, MapStoreError> {
        guard let url = Bundle.module.url(forResource: "a2b_map", withExtension: "sqlite") else { return .failure(.missing) }
        return loadPackage(at: url)
    }

    /// Where the floor's image is; `Floor`'s image bounds place it on the canvas in map metres.
    public static func floorplanURL(_ floor: Floor) -> URL? {
        Bundle.module.resourceURL?.appending(path: "floorplans/\(floor.floorplanImage)")
    }
}
