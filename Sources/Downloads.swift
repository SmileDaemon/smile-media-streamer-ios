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
/// as On My iPhone › Smile Media Streamer; captures go to the photo library.
final class Downloads: NSObject, URLSessionDownloadDelegate {
    static let shared = Downloads()

    /// Set by the app delegate when iOS wakes the app for this session; called once its events are delivered.
    var backgroundCompletion: (() -> Void)?
    /// (bytes received, bytes expected, downloads running), for the small progress button.
    var onProgress: ((Int64, Int64, Int) -> Void)?
    /// A short message for the person (shown as a toast while the app is open).
    var onMessage: ((String) -> Void)?

    private var finished: [Int: URL] = [:]
    private var failures: [Int: String] = [:]
    private var lastReport = Date.distantPast

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: "local.videobrowser.companion.downloads")
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.httpCookieStorage = nil // the sign-in cookie goes in each request
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    static var folder: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    func wake() { _ = session }

    /// Downloads url with the page's sign-in cookies.
    func start(_ url: URL, cookies: [HTTPCookie]) {
        var request = URLRequest(url: url)
        for (name, value) in HTTPCookie.requestHeaderFields(with: cookies) { request.setValue(value, forHTTPHeaderField: name) }
        let task = session.downloadTask(with: request)
        task.resume()
        devLog("download task \(task.taskIdentifier) resumed in the background session")
        Notify.ask()
        onMessage?("Downloading… It goes on with the app closed, and a notification says when it's done.")
        report(force: true)
    }

    func cancelAll() {
        session.getAllTasks { tasks in tasks.forEach { $0.cancel() } }
    }

    func report(force: Bool = false) {
        guard force || Date().timeIntervalSince(lastReport) > 0.5 else { return }
        lastReport = Date()
        session.getAllTasks { tasks in
            let running = tasks.filter { $0.state == .running || $0.state == .suspended }
            let got = running.reduce(Int64(0)) { $0 + $1.countOfBytesReceived }
            let want = running.reduce(Int64(0)) { $0 + max(0, $1.countOfBytesExpectedToReceive) }
            DispatchQueue.main.async { self.onProgress?(got, want, running.count) }
        }
    }

    // MARK: URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        report()
    }

    /// The file must be moved before this returns.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let http = downloadTask.response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            failures[downloadTask.taskIdentifier] = "the PC answered with error \((downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0)"
            return
        }
        let name = Downloads.fileName(disposition: http.value(forHTTPHeaderField: "Content-Disposition"),
                                      url: downloadTask.originalRequest?.url, mime: http.mimeType)
        let dest = Downloads.unique(Downloads.folder.appendingPathComponent(name))
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            finished[downloadTask.taskIdentifier] = dest
        } catch {
            failures[downloadTask.taskIdentifier] = error.localizedDescription
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { report(force: true) }
        let id = task.taskIdentifier
        // status, file name and error code only: an error's full text carries the address it failed on
        devLog("download task \(id) ended: status=\((task.response as? HTTPURLResponse)?.statusCode ?? 0) saved=\(finished[id]?.lastPathComponent ?? "-") failedEarlier=\(failures[id] != nil) error=\((error as NSError?).map { "\($0.domain) \($0.code)" } ?? "none")")
        if let file = finished.removeValue(forKey: id) {
            done(file, capture: task.originalRequest?.url?.path.contains("/api/captures/") == true)
            return
        }
        if let e = error as? URLError, e.code == .cancelled { failures[id] = nil; return }
        let why = failures.removeValue(forKey: id) ?? error?.localizedDescription ?? "unknown error"
        Notify.post(id: "dl-fail-\(id)", title: "Download failed", body: "Couldn't download the file: \(why)")
        onMessage?("Download failed: \(why)")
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
