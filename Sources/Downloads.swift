import Foundation
import Photos
import UniformTypeIdentifiers

/// A line for the smoke test's copy of the app's log (build/smoke/app.log). Debug builds only: the installed app logs nothing.
func devLog(_ text: @autoclosure () -> String) {
    #if DEBUG
    NSLog("[svv] %@", text())
    #endif
}

/// ⬇ Download, backups and 📷 captures (DownloadManager on Android). Downloads run in a background URL session, so a
/// film keeps downloading after the app is closed. Files go to the app's Documents folder, which the Files app shows
/// as On My iPhone › Smile Media Streamer; captures go to the photo library. If iOS's background transfer service
/// can't be reached, a download moves to a session inside the app, which only runs while the app is open.
final class Downloads: NSObject, URLSessionDownloadDelegate {
    static let shared = Downloads()

    /// Set by the app delegate when iOS wakes the app for this session; called once its events are delivered.
    var backgroundCompletion: (() -> Void)?
    /// (bytes received, bytes expected, downloads running), for the small progress button.
    var onProgress: ((Int64, Int64, Int) -> Void)?
    /// A short message for the person (shown as a toast while the app is open).
    var onMessage: ((String) -> Void)?

    // keyed by Downloads.key: the two sessions each count their tasks from 1
    private var finished: [String: URL] = [:]
    private var failures: [String: String] = [:]
    /// The requests started in this run (with their cookie), for moving one to the in-app session.
    private var requests: [String: URLRequest] = [:]
    private var lastReport = Date.distantPast

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: "local.videobrowser.companion.downloads")
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.httpCookieStorage = nil // the sign-in cookie goes in each request
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    /// For when iOS's background transfer service can't be reached (GitHub's simulators can't reach it; a phone could
    /// fail the same way): the file still comes, but only while the app stays open.
    private lazy var inApp: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    static var folder: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    private static func key(_ session: URLSession, _ task: URLSessionTask) -> String {
        (session.configuration.identifier == nil ? "app-" : "bg-") + String(task.taskIdentifier)
    }

    func wake() { _ = session }

    /// Downloads url with the page's sign-in cookies.
    func start(_ url: URL, cookies: [HTTPCookie]) {
        var request = URLRequest(url: url)
        for (name, value) in HTTPCookie.requestHeaderFields(with: cookies) { request.setValue(value, forHTTPHeaderField: name) }
        let task = session.downloadTask(with: request)
        requests[Downloads.key(session, task)] = request
        task.resume()
        devLog("download task \(task.taskIdentifier) resumed in the background session")
        Notify.ask()
        onMessage?("Downloading… It goes on with the app closed, and a notification says when it's done.")
        report(force: true)
    }

    func cancelAll() {
        for s in [session, inApp] { s.getAllTasks { tasks in tasks.forEach { $0.cancel() } } }
    }

    func report(force: Bool = false) {
        guard force || Date().timeIntervalSince(lastReport) > 0.5 else { return }
        lastReport = Date()
        let background = session, app = inApp // read here, on the main queue, not in the callbacks
        background.getAllTasks { bgTasks in app.getAllTasks { appTasks in
            let running = (bgTasks + appTasks).filter { $0.state == .running || $0.state == .suspended }
            let got = running.reduce(Int64(0)) { $0 + $1.countOfBytesReceived }
            let want = running.reduce(Int64(0)) { $0 + max(0, $1.countOfBytesExpectedToReceive) }
            DispatchQueue.main.async { self.onProgress?(got, want, running.count) }
        } }
    }

    // MARK: URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        report()
    }

    /// The file must be moved before this returns.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let k = Downloads.key(session, downloadTask)
        guard let http = downloadTask.response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            failures[k] = "the PC answered with error \((downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0)"
            return
        }
        let name = Downloads.fileName(disposition: http.value(forHTTPHeaderField: "Content-Disposition"),
                                      url: downloadTask.originalRequest?.url, mime: http.mimeType)
        let dest = Downloads.unique(Downloads.folder.appendingPathComponent(name))
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            finished[k] = dest
        } catch {
            failures[k] = error.localizedDescription
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { report(force: true) }
        let k = Downloads.key(session, task)
        let request = requests.removeValue(forKey: k) ?? task.originalRequest
        // status, file name and error code only: an error's full text carries the address it failed on
        devLog("download task \(k) ended: status=\((task.response as? HTTPURLResponse)?.statusCode ?? 0) saved=\(finished[k]?.lastPathComponent ?? "-") failedEarlier=\(failures[k] != nil) error=\((error as NSError?).map { "\($0.domain) \($0.code)" } ?? "none")")
        if let file = finished.removeValue(forKey: k) {
            done(file, capture: request?.url?.path.contains("/api/captures/") == true)
            return
        }
        if let e = error as? URLError, e.code == .cancelled { failures[k] = nil; return }
        // the background transfer service never took it on (nothing came back from the PC): fetch it in the app, once
        if session.configuration.identifier != nil, task.response == nil, task.countOfBytesReceived == 0, failures[k] == nil,
           let e = error as? URLError, Downloads.serviceMissing.contains(e.code), let request {
            let again = inApp.downloadTask(with: request)
            again.resume()
            devLog("download task \(k) moved to the in-app session as app-\(again.taskIdentifier)")
            onMessage?("Downloading inside the app: keep it open until the download is done.")
            return
        }
        let why = failures.removeValue(forKey: k) ?? error?.localizedDescription ?? "unknown error"
        Notify.post(id: "dl-fail-\(k)", title: "Download failed", body: "Couldn't download the file: \(why)")
        onMessage?("Download failed: \(why)")
    }

    /// How a background task ends when iOS's transfer service can't be reached: "unknown error" (-1) when the session
    /// couldn't be set up, as on GitHub's simulators, or the service dropping or holding the session.
    private static let serviceMissing: Set<URLError.Code> = [.unknown, .backgroundSessionWasDisconnected, .backgroundSessionInUseByAnotherProcess]

    /// In-app session only (background sessions follow redirects on their own): the PC never redirects, so a redirect
    /// to another address is refused and the sign-in cookie never follows it.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let from = task.originalRequest?.url, to = request.url
        let sameScheme = from?.scheme?.lowercased() == to?.scheme?.lowercased()
        let sameHost = from?.host?.lowercased() == to?.host?.lowercased()
        let same = sameScheme && sameHost && from?.port == to?.port
        if !same { devLog("download task \(Downloads.key(session, task)) refused a redirect to another address") }
        completionHandler(same ? request : nil) // nil: the task ends with the 3xx, reported as "the PC answered with error 3xx"
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            self.backgroundCompletion?()
            self.backgroundCompletion = nil
        }
    }

    // MARK: finished files

    private func done(_ file: URL, capture: Bool) {
        if capture { saveToPhotos(file); return }
        Notify.post(id: "dl-" + file.lastPathComponent, title: "Downloaded",
                    body: "\(file.lastPathComponent) is in Files › On My iPhone › Smile Media Streamer.", info: ["openFiles": "1"])
        onMessage?("Downloaded \(file.lastPathComponent). It's in the Files app.")
    }

    /// 📷 captures go where the phone keeps pictures and videos; if that isn't allowed they stay in Files.
    private func saveToPhotos(_ file: URL) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async { self.onMessage?("Saved \(file.lastPathComponent) in the Files app (Photos access is off).") }
                return
            }
            let video = ["mp4", "mov", "m4v"].contains(file.pathExtension.lowercased())
            PHPhotoLibrary.shared().performChanges({
                PHAssetCreationRequest.forAsset().addResource(with: video ? .video : .photo, fileURL: file, options: nil)
            }) { ok, _ in
                DispatchQueue.main.async {
                    if ok { try? FileManager.default.removeItem(at: file); self.onMessage?("Saved to Photos.") }
                    else { self.onMessage?("Couldn't add it to Photos; \(file.lastPathComponent) is in the Files app.") }
                }
            }
        }
    }

    // MARK: names

    /// The file's own name from the PC (filename*=UTF-8''… or filename="…"), made safe for the Files app.
    static func fileName(disposition: String?, url: URL?, mime: String?) -> String {
        var name = ""
        if let d = disposition {
            if let r = d.range(of: "filename\\*=UTF-8''[^;\\s]+", options: [.regularExpression, .caseInsensitive]) {
                let raw = String(d[r]).replacingOccurrences(of: "^filename\\*=UTF-8''", with: "", options: [.regularExpression, .caseInsensitive])
                name = raw.removingPercentEncoding ?? raw
            } else if let r = d.range(of: "filename=\"[^\"]+\"", options: [.regularExpression, .caseInsensitive]) {
                name = String(d[r]).replacingOccurrences(of: "^filename=\"|\"$", with: "", options: [.regularExpression, .caseInsensitive])
            }
        }
        if name.isEmpty { name = url?.lastPathComponent ?? "" }
        name = clean(name)
        if (name as NSString).pathExtension.isEmpty, let ext = mime.flatMap({ UTType(mimeType: $0)?.preferredFilenameExtension }) {
            name += "." + ext
        }
        return name
    }

    static func clean(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "[\\\\/:*?\"<>|\\x00-\\x1f]", with: "_", options: .regularExpression)
        s = s.replacingOccurrences(of: "^[. ]+", with: "", options: .regularExpression)
        if s.count > 120 { // keep the ending (.mp4)
            let ext = (s as NSString).pathExtension
            let keep = ext.isEmpty || ext.count > 7 ? "" : "." + ext
            s = String(s.prefix(120 - keep.count)) + keep
        }
        return s.isEmpty ? "download" : s
    }

    /// name.ext, or name (2).ext if that exists, and so on.
    static func unique(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let dir = url.deletingLastPathComponent(), ext = url.pathExtension, base = url.deletingPathExtension().lastPathComponent
        for n in 2...999 {
            let candidate = dir.appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
            if !fm.fileExists(atPath: candidate.path) { return candidate }
        }
        return dir.appendingPathComponent(UUID().uuidString + (ext.isEmpty ? "" : "." + ext))
    }
}
