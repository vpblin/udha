import Foundation
import Observation

@MainActor @Observable
final class TokenMonitor {
    struct Row: Identifiable {
        let path: String
        let mode: TokenMode
        let sample: TokenMeter.Sample
        let stats: TokenStats
        var id: String { path }
    }

    private(set) var rows: [Row] = []
    private(set) var refreshed: Date?
    private(set) var refreshing = false
    var problem: String?
    @ObservationIgnored private var timer: Timer?

    func start(_ config: ConfigStore) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval:90,repeats:true) { [weak self, weak config] _ in
            Task { @MainActor in
                if let config { await self?.refresh(config) }
            }
        }
        Task { await refresh(config) }
    }

    func stop() { timer?.invalidate(); timer = nil }

    func refresh(_ config: ConfigStore) async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            let library = try ConnectionLibrary.load()
            let sessions = config.config.sessions
            let paths = Set((library.folders + sessions.filter(\.enabled).map(\.directory)).compactMap { try? ProjectFile($0).path })
            let feeds = Dictionary(sessions.map { ($0.id, ClaudeStatusSidecar.snapshotFile(for: $0.id)) }, uniquingKeysWith: { a, _ in a })
            let meter = TokenMeter(codexHome:FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex"),
                                   statusFile:{ feeds[$0] ?? URL(fileURLWithPath:"/dev/null") })
            var refreshedRows = [Row]()
            var failures = 0
            for path in paths.sorted() {
                do {
                    let file = try ProjectFile(path)
                    guard try file.tokenPreferences().enabled else { continue }
                    let ids = sessions.filter { $0.tool == .claude && (try? ProjectFile($0.directory).key) == file.key }.map(\.id)
                    let sample = await Task.detached(priority:.utility) { meter.read(folder:path,sessions:ids) }.value
                    let latest = try file.tokenPreferences()
                    guard latest.enabled, (try? ProjectFile(path).key) == file.key else { continue }
                    let old = try TokenStats.load(file)
                    var stats = old
                    if let value = sample.claude { stats.sample("Claude",total:value) }
                    if let value = sample.codex { stats.sample("Codex",total:value) }
                    if stats != old { try stats.save(file) }
                    refreshedRows.append(Row(path:path,mode:latest.mode,sample:sample,stats:stats))
                } catch { failures += 1 }
            }
            rows = refreshedRows
            refreshed = Date()
            problem = failures > 0 ? "Some project counters could not be read or saved." : nil
        } catch {
            rows = []
            problem = "Could not read the connections registry. Refresh after checking project access."
        }
    }

    func setMode(_ mode: TokenMode, path: String) {
        do {
            try ProjectFile(path).update {
                guard $0.enabled else { throw MemoryFailure("Project memory is off.") }
                $0.tokenMode = mode
            }
            if let i = rows.firstIndex(where: { $0.path == path }) {
                let row = rows[i]
                rows[i] = Row(path:path,mode:mode,sample:row.sample,stats:row.stats)
            }
            problem = nil
        } catch { problem = error.localizedDescription }
    }
}
