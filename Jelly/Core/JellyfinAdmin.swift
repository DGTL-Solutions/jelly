import Foundation

/// What admins of a Jellyfin server can do from Jelly: read the library in again, update plugins, restart.
extension JellyfinClient {
    struct SystemInfo: Decodable {
        var version: String?
        var hasPendingRestart: Bool?
    }

    private struct Plugin: Decodable {
        var id: String
        var name: String
        var version: String
        var status: String?
    }

    private struct Package: Decodable {
        struct Release: Decodable { var version: String }
        var guid: String?
        var name: String
        var versions: [Release]?
    }

    /// An installed plugin with a newer version in the server's plugin repositories.
    struct PluginUpdate: Identifiable, Hashable {
        var id: String
        /// The package's name in the repository, which can differ from the plugin's own.
        var name: String
        var installed: String
        var newest: String
    }

    func systemInfo() async throws -> SystemInfo { try await get("System/Info") }

    func pluginUpdates() async throws -> [PluginUpdate] {
        async let plugins: [Plugin] = get("Plugins")
        async let packages: [Package] = get("Packages")
        return Self.updates(plugins: try await plugins.map { ($0.id, $0.version) },
                            packages: try await packages.map { ($0.guid ?? "", $0.name, ($0.versions ?? []).map(\.version)) })
    }

    /// A plugin that was updated is listed twice until the restart; its newest version counts.
    static func updates(plugins: [(id: String, version: String)], packages: [(id: String, name: String, versions: [String])]) -> [PluginUpdate] {
        func key(_ id: String) -> String { id.replacingOccurrences(of: "-", with: "").lowercased() }
        var installed: [String: String] = [:]
        for plugin in plugins {
            if let known = installed[key(plugin.id)], !Version.isOlder(known, than: plugin.version) { continue }
            installed[key(plugin.id)] = plugin.version
        }
        return packages.compactMap { package in
            guard let current = installed[key(package.id)], let newest = package.versions.max(by: { Version.isOlder($0, than: $1) }),
                  Version.isOlder(current, than: newest) else { return nil }
            return PluginUpdate(id: package.id, name: package.name, installed: current, newest: newest)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func install(_ update: PluginUpdate) async throws {
        _ = try await send("Packages/Installed/\(update.name)", method: "POST",
                           query: ["assemblyGuid": update.id, "version": update.newest], timeout: 120)
    }

    func restart() async throws { _ = try await send("System/Restart", method: "POST") }

    func scanLibrary() async throws { _ = try await send("Library/Refresh", method: "POST") }

    private struct ActiveSession: Decodable {
        struct Item: Decodable { var name: String? }
        var nowPlayingItem: Item?
    }

    /// How many people are watching something right now.
    func viewerCount() async throws -> Int {
        let sessions: [ActiveSession] = try await get("Sessions", query: ["ActiveWithinSeconds": "300"])
        return sessions.filter { $0.nowPlayingItem != nil }.count
    }
}
