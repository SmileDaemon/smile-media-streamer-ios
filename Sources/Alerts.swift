import BackgroundTasks
import Foundation

/// New-episode alerts while the app is closed (AlertJobService on Android). iOS runs the check now and then, at times
/// it picks: about hourly at best, less often when the battery is low or the app is rarely opened, and not at all
/// after the app was swiped away in the app switcher. The app asks the PC with its alerts-only token (made in
/// Settings → This phone app; /api/alerts shows nothing but the new-episode list) and shows a notification for each
/// one not seen yet. Needs Tailscale (or the home network) to reach the PC. No push service: the phone asks.
enum Alerts {
    static let taskId = "local.videobrowser.companion.alerts"

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskId, using: nil) { task in
            guard let task = task as? BGAppRefreshTask else { task.setTaskCompleted(success: false); return }
            run(task)
        }
    }

    static var on: Bool { Prefs.alertToken != nil }

    /// Turn the check on (with the token from the PC) or off (nil or "").
    static func set(token: String?) {
        guard let token, !token.isEmpty else {
            Prefs.alertToken = nil
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskId)
            return
        }
        Prefs.alertToken = token
        if Prefs.alertSince == 0 { Prefs.alertSince = Date().timeIntervalSince1970 * 1000 }
        schedule()
    }

    /// Asks iOS for the next check, an hour from now at the earliest.
    static func schedule() {
        guard on else { return }
        let request = BGAppRefreshTaskRequest(identifier: taskId)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 3600)
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func run(_ task: BGAppRefreshTask) {
        schedule()
        let work = Task { await check() }
        task.expirationHandler = { work.cancel() }
        Task {
            await work.value
            task.setTaskCompleted(success: !work.isCancelled)
        }
    }

    static func check() async {
        guard let server = Prefs.server, let token = Prefs.alertToken, let url = URL(string: server + "api/alerts") else { return }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") // in a header, so the token never appears in a URL
        guard let result = try? await URLSession.shared.data(for: request), let http = result.1 as? HTTPURLResponse else { return }
        if http.statusCode == 401 || http.statusCode == 403 { set(token: nil); return } // revoked on the PC: stop asking
        guard http.statusCode == 200, let o = (try? JSONSerialization.jsonObject(with: result.0)) as? [String: Any] else { return }
        if (o["enabled"] as? Bool) == false { return }

        let since = Prefs.alertSince
        var newest = since, shown = 0
        for n in o["notices"] as? [[String: Any]] ?? [] {
            let at = Json.num(n["at"])
            guard at > since else { continue }
            newest = max(newest, at)
            shown += 1
            if shown > 5 { continue } // a burst of new files: five notifications are enough
            let id = Json.str(n["id"])
            Notify.post(id: "ep-" + id, title: "New episode: \(Json.str(n["show"])) \(Json.str(n["code"]))", body: Json.str(n["title"]),
                        info: id.isVideoId ? ["openVideo": id] : [:], thread: "episodes")
        }
        Prefs.alertSince = newest
        announcements(o["announcements"] as? [[String: Any]] ?? [])
    }

    /// 📣 Unread announcements (already filtered for this person by the PC): one notification each, at most 3.
    private static func announcements(_ list: [[String: Any]]) {
        guard !list.isEmpty else { return }
        var since = Prefs.annSince
        if since == 0 { since = Date().timeIntervalSince1970 * 1000 - 24 * 3600 * 1000 } // first time: only the last day
        var newest = since, shown = 0
        for a in list {
            let at = Json.num(a["at"])
            guard at > since else { continue }
            newest = max(newest, at)
            shown += 1
            if shown > 3 { continue }
            // a video leaving the library opens its details (with ⬇ Download a copy); anything else the Announcements page
            let videoId = Json.str(a["videoId"])
            let leaving = Json.str(a["kind"]) == "media-removed" && videoId.isVideoId
            Notify.post(id: "ann-" + Json.str(a["id"]), title: leaving ? "⏳ Leaving the library soon" : "📣 Smile Media Streamer",
                        body: Json.str(a["text"]), info: leaving ? ["openVideo": videoId] : ["openView": "announcements"], thread: "announcements")
        }
        Prefs.annSince = newest
    }
}
