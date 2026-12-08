import Foundation

/// 主题与鱼的目录。内置资源 + 用户目录（后期自定义：往用户目录丢文件夹即可）。
/// 同 id 时后加载的覆盖先加载的（用户 > 内置）。
public struct PondCatalog: Sendable {
    public var themes: [PondTheme] = []
    public var fish: [FishSpecies] = []

    public init(themes: [PondTheme] = [], fish: [FishSpecies] = []) {
        self.themes = themes
        self.fish = fish
    }

    /// 内置资源根目录（含 Themes/ 与 Fish/）。
    public static var builtinRoot: URL? {
        Bundle.module.url(forResource: "Assets", withExtension: nil)
    }

    /// 用户自定义根目录：Application Support/PondKit/{Themes,Fish}/<id>/...
    public static var userRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("PondKit", isDirectory: true)
    }

    public static func load(extraRoots: [URL] = []) -> PondCatalog {
        var catalog = PondCatalog()
        var roots: [URL] = []
        if let b = builtinRoot { roots.append(b) }
        roots.append(userRoot)
        roots += extraRoots
        for root in roots { catalog.merge(root: root) }
        return catalog
    }

    public func theme(_ id: String) -> PondTheme? { themes.first { $0.id == id } }
    public func species(_ id: String) -> FishSpecies? { fish.first { $0.id == id } }

    public mutating func merge(root: URL) {
        for (dir, data) in Self.manifests(in: root.appendingPathComponent("Themes"), file: "theme.json") {
            guard var t = try? JSONDecoder().decode(PondTheme.self, from: data) else { continue }
            t.baseURL = dir
            themes.removeAll { $0.id == t.id }
            themes.append(t)
        }
        for (dir, data) in Self.manifests(in: root.appendingPathComponent("Fish"), file: "fish.json") {
            guard var f = try? JSONDecoder().decode(FishSpecies.self, from: data) else { continue }
            f.baseURL = dir
            fish.removeAll { $0.id == f.id }
            fish.append(f)
        }
    }

    private static func manifests(in dir: URL, file: String) -> [(URL, Data)] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        return items.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { sub in
            guard let data = try? Data(contentsOf: sub.appendingPathComponent(file)) else { return nil }
            return (sub, data)
        }
    }
}
