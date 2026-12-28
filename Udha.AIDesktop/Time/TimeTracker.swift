import AppKit
import Foundation

/// Hours worked, per client, for the Time section.
///
/// Four inputs, all kept in `~/Library/Application Support/Udha.AI/Time/`
/// so history outlives Claude's 30-day transcript cleanup and survives a box
/// being off: the prompts typed on every machine (`prompts.jsonl`, this Mac's
/// read from its transcripts, each box's asked for over the bridge), one line
/// per active minute on this Mac (`activity-<yyyy-MM>.jsonl`), the time you
/// add by hand (`manual.json`), and the recorded meetings (read live from the
/// meeting store).
@MainActor
@Observable
final class TimeTracker {
    /// Every week counted so far, keyed by its Monday. A week being
    /// recounted keeps showing its last result.
    private(set) var weeks: [Date: TimeWeek] = [:]
    /// This week — what the sidebar badge and the title bar read.
    var week: TimeWeek? { weeks[Self.weekStart(containing: Date())] }
    func week(starting start: Date) -> TimeWeek? { weeks[start] }
    private(set) var isComputing = false
    private(set) var lastRefresh: Date?
    /// Where hours come from: Udha's own rules, or Toggl once a token is set in Settings → Keys.
    enum Source { case rules, toggl }
    private(set) var source: Source = .rules
    private(set) var togglError: String?
    /// Reads the Toggl token from the Keychain (set by AppCore).
    @ObservationIgnored var togglToken: () -> String? = { nil }
    /// Boxes whose agent can't report prompts yet (built before this feature).
    private(set) var hostsWithoutActivity: [String] = []
    /// Time you added by hand (`manual.json`), in the order it was added.
    private(set) var entries: [TimeEntry] = []
    /// Set when `manual.json` is there but can't be read. Hand-added time
    /// can't change until it's fixed, so the file is never overwritten.
    private(set) var entriesError: String?

    @ObservationIgnored private let config: ConfigStore
    @ObservationIgnored private let meetings: MeetingCenter
    @ObservationIgnored private let remoteHosts: RemoteHostDirectory
    @ObservationIgnored private let scanner = PromptActivityScanner()
    @ObservationIgnored private var prompts = Set<PromptEvent>()
    @ObservationIgnored private var activity: [ActivityMinute] = []
    @ObservationIgnored private var sampler: Timer?
    @ObservationIgnored private var seenRemoteAt: [String: Date] = [:]
    @ObservationIgnored private var recount: Task<Void, Never>?
    /// The latest count started for each week. Counts run in parallel, so an
    /// older one can finish last; only the latest lands.
    @ObservationIgnored private var latestCount: [Date: Int] = [:]

    private let directory: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Udha.AI/Time", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    init(config: ConfigStore, meetings: MeetingCenter, remoteHosts: RemoteHostDirectory) {
        self.config = config
        self.meetings = meetings
        self.remoteHosts = remoteHosts
        loadLog()
        loadEntries()
    }

    func start() {
        sampler?.invalidate()
        sampler = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sampleMinute() }
        }
    }

    // MARK: - Week

    static func weekStart(containing date: Date, calendar: Calendar = .current) -> Date {
        var cal = calendar
        cal.firstWeekday = 2  // Monday
        return cal.dateInterval(of: .weekOfYear, for: date)?.start ?? cal.startOfDay(for: date)
    }

    /// Re-read every source and recompute `start`'s week. Asks each box for
    /// its prompts first and recomputes again when they arrive.
    func refresh(weekStarting start: Date) {
        if let token = togglToken()?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
            if source != .toggl { weeks = [:] }
            source = .toggl
            recount?.cancel()
            refreshToggl(start, token: token)
            return
        }
        if source != .rules { weeks = [:]; togglError = nil }
        source = .rules
        let since = start.addingTimeInterval(-86_400)
        hostsWithoutActivity = []
        for host in remoteHosts.connectedHosts {
            guard let client = remoteHosts.client(for: host) else { continue }
            if client.hostActivitySupported { client.requestActivity(since: since) }
            else { hostsWithoutActivity.append(host) }
        }
        compute(start)
        // Box replies land asynchronously — a box still reading its
        // transcripts for the first time can take half a minute. Recount
        // whenever one arrives, for up to a minute.
        // A newer refresh (another week picked) cancels this one, or its
        // recount would land over the week now on screen.
        recount?.cancel()
        recount = Task { @MainActor [weak self] in
            for _ in 0..<30 {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { return }
                guard let self, self.hasNewRemote() else { continue }
                self.compute(start)
            }
        }
    }

    private func refreshToggl(_ start: Date, token: String) {
        isComputing = true
        let count = (latestCount[start] ?? 0) + 1
        latestCount[start] = count
        let end = Calendar.current.date(byAdding: .day, value: 7, to: start)!
        let configured = config.config.timeTracking.clients
        Task { @MainActor [weak self] in
            do {
                let data = try await TogglClient(token: token).week(from: start, to: end)
                guard let self, self.latestCount[start] == count, self.source == .toggl else { return }
                self.weeks[start] = TogglRollup.week(starting: start, data: data, configured: configured)
                self.togglError = nil
                self.lastRefresh = Date()
            } catch {
                self?.togglError = error.localizedDescription
            }
            self?.isComputing = false
        }
    }

    private func hasNewRemote() -> Bool {
        remoteHosts.connectedHosts.contains { host in
            guard let at = remoteHosts.client(for: host)?.hostPromptsAt else { return false }
            return at != seenRemoteAt[host]
        }
    }

    private func compute(_ start: Date) {
        absorbRemote()
        isComputing = true
        let count = (latestCount[start] ?? 0) + 1
        latestCount[start] = count
        let entryRows = entries
        let scanner = scanner
        let since = start.addingTimeInterval(-86_400)
        let cfg = config.config.timeTracking
        let weekEnd = start.addingTimeInterval(8 * 86_400)
        let meetingRows = meetings.store.meetings.compactMap { m -> TimeMeeting? in
            guard let end = m.endedAt else { return nil }
            var row = TimeMeeting(start: m.createdAt, end: end, title: m.title, summary: m.summary,
                                  calendarAccount: m.calendarEvent?.account ?? "")
            // Read the transcript only for meetings this week can see; it is
            // what tells a call from a recorder left running.
            if end > since, m.createdAt < weekEnd {
                let lines = meetings.store.loadTranscript(for: m).filter {
                    !TimeMeeting.noise.contains($0.text.trimmingCharacters(in: .whitespaces).lowercased())
                }
                if !lines.isEmpty { row.speech = lines.map { ($0.startTime, $0.endTime) } }
            }
            return row
        }
        let activityRows = activity
        let known = prompts
        Task.detached(priority: .utility) { [weak self] in
            let local = scanner.events(since: since).map { e -> PromptEvent in
                var e = e; e.host = "mac"; return e
            }
            let all = known.union(local)
            let week = TimeRollup.week(starting: start, prompts: Array(all), meetings: meetingRows,
                                       entries: entryRows, activity: activityRows, config: cfg)
            await MainActor.run {
                guard let self else { return }
                self.persist(local)
                if self.latestCount[start] == count { self.weeks[start] = week }
                self.isComputing = false
                self.lastRefresh = Date()
            }
        }
    }

    private func absorbRemote() {
        var fresh: [PromptEvent] = []
        for host in remoteHosts.connectedHosts {
            guard let client = remoteHosts.client(for: host), let at = client.hostPromptsAt,
                  at != seenRemoteAt[host] else { continue }
            seenRemoteAt[host] = at
            fresh += client.hostPrompts
        }
        persist(fresh)
    }

    // MARK: - Hand-added time

    private var entriesFile: URL { directory.appendingPathComponent("manual.json") }

    /// What was added by hand in `start`'s week, earliest first.
    func entries(inWeekStarting start: Date) -> [TimeEntry] {
        let end = Calendar.current.date(byAdding: .day, value: 7, to: start) ?? start.addingTimeInterval(7 * 86_400)
        return entries.filter { $0.end > start && $0.start < end }.sorted { $0.start < $1.start }
    }

    func addEntry(start: Date, end: Date, client: String, note: String) throws {
        guard entriesError == nil else { throw TimeEntryError.unreadable }
        let entry = try TimeEntry.validated(start: start, end: end, client: client, note: note, existing: entries)
        try saveEntries(entries + [entry])
        compute(Self.weekStart(containing: entry.start))
    }

    func deleteEntry(id: UUID) throws {
        guard entriesError == nil else { throw TimeEntryError.unreadable }
        guard let entry = entries.first(where: { $0.id == id }) else { return }
        try saveEntries(entries.filter { $0.id != id })
        compute(Self.weekStart(containing: entry.start))
    }

    private func saveEntries(_ updated: [TimeEntry]) throws {
        try TimeEntryFile.save(updated, to: entriesFile)
        entries = updated
    }

    private func loadEntries() {
        do {
            entries = try TimeEntryFile.load(from: entriesFile)
        } catch {
            entriesError = "Couldn’t read \(entriesFile.path), so hand-added time isn’t counted. Fix or move the file, then reopen Udha."
        }
    }

    // MARK: - Mac activity

    private func sampleMinute() {
        let cfg = config.config.timeTracking
        // With Toggl, hours come from Toggl: no need to record what's in front.
        guard source != .toggl, cfg.captureMacActivity, SystemInputState.idleSeconds() < 90 else { return }
        let front = NSWorkspace.shared.frontmostApplication
        let name = front?.localizedName ?? "?"
        let bundle = front?.bundleIdentifier ?? ""
        if cfg.excludedApps.contains(where: { $0 == name || $0 == bundle }) { return }
        let minute = ActivityMinute(at: Date(), app: name)
        activity.append(minute)
        append(["t": minute.at.timeIntervalSince1970, "a": name], to: activityFile(for: minute.at))
    }

    private func activityFile(for date: Date) -> URL {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM"
        return directory.appendingPathComponent("activity-\(f.string(from: date)).jsonl")
    }

    // MARK: - Log

    private var promptsFile: URL { directory.appendingPathComponent("prompts.jsonl") }

    private func persist(_ events: [PromptEvent]) {
        let new = events.filter { !prompts.contains($0) }
        guard !new.isEmpty else { return }
        prompts.formUnion(new)
        var text = ""
        for e in new {
            var w = e.wire; w["h"] = e.host
            if let data = try? JSONSerialization.data(withJSONObject: w),
               let line = String(data: data, encoding: .utf8) { text += line + "\n" }
        }
        appendRaw(text, to: promptsFile)
    }

    private func append(_ object: [String: Any], to url: URL) {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let line = String(data: data, encoding: .utf8) else { return }
        appendRaw(line + "\n", to: url)
    }

    private func appendRaw(_ text: String, to url: URL) {
        guard let data = text.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile(); handle.write(data); try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    private func loadLog() {
        if let text = try? String(contentsOf: promptsFile, encoding: .utf8) {
            for line in text.split(separator: "\n") {
                guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let e = PromptEvent(wire: obj, host: obj["h"] as? String ?? "") else { continue }
                prompts.insert(e)
            }
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.lastPathComponent.hasPrefix("activity-") {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") {
                guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let t = obj["t"] as? Double else { continue }
                activity.append(ActivityMinute(at: Date(timeIntervalSince1970: t), app: obj["a"] as? String ?? "?"))
            }
        }
    }
}
