import Foundation

#if !UDHA_AGENT
/// `fetch_time`: the Time section, read from the phone.
///
/// The counting stays here — prompts from every box, this Mac's active
/// minutes, the meeting store and the client rules all live on the Mac — so
/// the phone asks for a week and gets back the same `TimeWeek` the desktop's
/// Time pane draws, already rolled up.
///
/// A refresh asks each box for its prompts and recounts as their replies land
/// (up to a minute), so one request can produce several `time_week` replies:
/// the cached week at once if there is one, then each recount.
extension MobileBridge {

    func handleFetchTime(_ payload: [String: Any]) {
        guard let tracker = timeTracker else {
            relay.sendRelay(["type": "time_week", "error": "Time is not available on this host"])
            return
        }
        let at = (payload["week"] as? Double).map(Date.init(timeIntervalSince1970:)) ?? Date()
        let start = TimeTracker.weekStart(containing: at)

        if let cached = tracker.week(starting: start) {
            sendTimeWeek(cached, tracker: tracker, computing: true)
        }
        let before = tracker.lastRefresh
        tracker.refresh(weekStarting: start)

        v2.timeWatch?.cancel()
        v2.timeWatch = Task { @MainActor [weak self, weak tracker] in
            var seen = before
            for _ in 0..<70 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                guard let self, let tracker else { return }
                guard tracker.lastRefresh != seen, !tracker.isComputing,
                      let week = tracker.week(starting: start) else { continue }
                seen = tracker.lastRefresh
                self.sendTimeWeek(week, tracker: tracker, computing: false)
            }
        }
    }

    private func sendTimeWeek(_ w: TimeWeek, tracker: TimeTracker, computing: Bool) {
        let order = config.config.timeTracking.clients.map(\.name)
        func colorIndex(_ name: String) -> Int {
            if name == TimeWeek.unassigned { return -1 }
            return order.firstIndex(of: name) ?? 0
        }
        let days: [[String: Any]] = w.days.map { d in
            var row: [String: Any] = ["date": d.date.timeIntervalSince1970, "minutes": d.minutes,
                                      "byClient": d.byClient]
            if let f = d.first { row["first"] = f.timeIntervalSince1970 }
            if let l = d.last { row["last"] = l.timeIntervalSince1970 }
            return row
        }
        let clients: [[String: Any]] = w.clients.map { c in
            ["name": c.name, "org": c.org, "minutes": c.minutes, "meetingMinutes": c.meetingMinutes,
             "prompts": c.prompts, "color": colorIndex(c.name)]
        }
        var payload: [String: Any] = [
            "type": "time_week",
            "start": w.start.timeIntervalSince1970,
            "minutes": w.minutes,
            "meetingMinutes": w.meetingMinutes,
            "prompts": w.prompts,
            "byOrg": w.byOrg,
            "days": days,
            "clients": clients,
            "computing": computing,
            "notCounted": tracker.hostsWithoutActivity,
        ]
        if let at = tracker.lastRefresh { payload["refreshedAt"] = at.timeIntervalSince1970 }
        relay.sendRelay(payload)
    }
}
#endif
