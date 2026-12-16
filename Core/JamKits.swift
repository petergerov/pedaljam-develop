import Foundation

/// The bass and pad kits (.pbkit, PedalBeat's bass kits): found in the app's bundle (`BassKits/`) and the user's
/// folder, loaded on a background queue and handed to the engine. A kit the audio thread may still use is kept until
/// it has let go (`reclaim`).
public final class JamKits: @unchecked Sendable {
    public struct Kit: Sendable, Hashable {
        public let id: String
        public let name: String
        public let url: URL
    }

    private let engine: JamEngine
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "pedaljam.kits", qos: .userInitiated)
    private var kits: [Kit] = []
    private var loadedBass: LoadedBassKit?, loadedPad: LoadedBassKit?
    private var retired: [LoadedBassKit] = []
    /// The user's own kits (imported or downloaded).
    public let userFolder: URL
    public var onChange: (@Sendable () -> Void)?

    public init(engine: JamEngine, userFolder: URL? = nil) {
        self.engine = engine
        self.userFolder = userFolder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PedalJam/Kits", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.userFolder, withIntermediateDirectories: true)
        rescan()
    }

    public var all: [Kit] { lock.withLock { kits } }

    /// The kits in the bundles' `BassKits/` and the user's folder (a user's kit wins over a bundled one of its id).
    public func rescan(bundles: [Bundle] = ResourceBundles.all(JamKits.self)) {
        var dirs = [userFolder]
        dirs += bundles.compactMap { $0.resourceURL?.appendingPathComponent("BassKits", isDirectory: true) }
        dirs.append(URL(fileURLWithPath: "Resources/BassKits", isDirectory: true))   // tools: the repo's
        var found: [String: Kit] = [:]
        for d in dirs {
            for url in (try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? []
            where url.pathExtension.lowercased() == "pbkit" {
                guard let m = try? KitFile.readManifest(url: url), m.isBass, found[m.id] == nil else { continue }
                found[m.id] = Kit(id: m.id, name: m.name, url: url)
            }
        }
        lock.withLock { kits = found.values.sorted { $0.name < $1.name } }
        onChange?()
    }

    /// Copies a .pbkit into the user's folder.
    @discardableResult
    public func importKit(from url: URL) throws -> Kit {
        let m = try KitFile.readManifest(url: url)
        guard m.isBass else { throw KitFileError.badManifest("not a bass kit") }
        let dest = userFolder.appendingPathComponent(m.id + ".pbkit")
        if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
        try FileManager.default.copyItem(at: url, to: dest)
        rescan()
        return Kit(id: m.id, name: m.name, url: dest)
    }

    public var bassKitID: String? { lock.withLock { loadedBass?.manifest.id } }
    /// The kits asked for last (a project keeps them; one not installed stays asked for).
    public private(set) var requestedBass: String? = "pedalbeat.bass-electric"
    public private(set) var requestedPad: String?
    public var padKitID: String? { lock.withLock { loadedPad?.manifest.id } }

    /// The bass's kit (nil: PedalBeat's synth bass).
    public func selectBass(id: String?) { load(id, pad: false) }
    /// The pads' sampled kit (Celli, Contrabass: `PadSound.kitID`; nil: none).
    public func selectPad(id: String?) { load(id, pad: true) }

    private func load(_ id: String?, pad: Bool) {
        if pad { requestedPad = id } else { requestedBass = id }
        reclaim()
        guard let id, let kit = all.first(where: { $0.id == id }) else { publish(nil, pad: pad); return }
        if (pad ? padKitID : bassKitID) == id { return }
        queue.async { [weak self] in
            guard let self, let loaded = try? LoadedBassKit(url: kit.url) else { return }
            self.publish(loaded, pad: pad)
            self.onChange?()
        }
    }

    private func publish(_ kit: LoadedBassKit?, pad: Bool) {
        lock.withLock {
            let old = pad ? loadedPad : loadedBass
            if let old, old !== kit { retired.append(old) }
            if pad { loadedPad = kit } else { loadedBass = kit }
            (pad ? engine.padKitSlot : engine.bassKitSlot).published.store(kit?.bits ?? 0, ordering: .releasing)
        }
        reclaim()
    }

    private func reclaim() {
        let pending: Bool = lock.withLock {
            let b = engine.bassKitSlot, p = engine.padKitSlot
            let keep: Set<Int> = [b.published.load(ordering: .acquiring), b.inUse.load(ordering: .acquiring),
                                  p.published.load(ordering: .acquiring), p.inUse.load(ordering: .acquiring)]
            retired.removeAll { !keep.contains($0.bits) }
            return !retired.isEmpty
        }
        if pending { DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.reclaim() } }
    }
}
