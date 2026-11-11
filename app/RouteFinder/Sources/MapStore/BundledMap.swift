import Foundation

/// The map the app ships with, copied into the package by `sync_map_assets.sh`. Committed, so a teammate can build the
/// app without the converter's environment; `BundledAssetTests` keeps the copy honest.
extension MapGraph {
    /// The outdoor network is imported from OpenStreetMap, whose licence requires this to stay visible on the map; the text matches the package manifest.
    public static let attribution = "© OpenStreetMap contributors, ODbL — openstreetmap.org/copyright"

    public static func bundled() -> Result<MapGraph, MapStoreError> {
        guard let url = Bundle.module.url(forResource: "a2b_map", withExtension: "sqlite") else { return .failure(.missing) }
        return loadPackage(at: url)
    }
}

extension Floor {
    /// Where the floor's image is; `Floor`'s image bounds place it on the canvas in map metres.
    public var floorplanURL: URL? {
        Bundle.module.resourceURL?.appending(path: "floorplans/\(floorplanImage)")
    }
}
