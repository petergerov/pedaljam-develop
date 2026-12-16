import Foundation

/// Where PedalBeat's resources (kits, song packs, models) are: the bundle of the code that asks and the main
/// bundle, plus the embedded plug-in. The standalone iPad app may run PedalBeat in its own process (`HostModel`,
/// when the system doesn't list the plug-in to it); the resources then stay in PedalBeatAU.appex inside the app.
public enum ResourceBundles {
    public static func all(_ anchor: AnyClass) -> [Bundle] {
        var list = [Bundle(for: anchor), Bundle.main]
        if let plugins = Bundle.main.builtInPlugInsURL,
           let items = try? FileManager.default.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil) {
            list += items.filter { $0.pathExtension == "appex" }.compactMap { Bundle(url: $0) }
        }
        var seen = Set<URL>()
        return list.filter { seen.insert($0.bundleURL).inserted }
    }
}
