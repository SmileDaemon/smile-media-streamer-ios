import AVFoundation
import MediaPlayer
import UIKit
import UserNotifications

/// Lock screen, Control Center and headphone / Bluetooth controls for the page's player (PlaybackService on Android).
/// The page reports what plays (bridge playerState); the buttons go back to it as window.__androidMedia commands.
/// Music (music.js, kind 'music') also gets its album and cover, and keeps playing with the screen locked: the page's
/// <audio> goes on in the background because of UIBackgroundModes audio and the .playback audio session.
enum NowPlaying {
    /// Sends a command to the page: play, pause, toggle, next, prev, forward, rewind, seek:<seconds>.
    static var send: ((String) -> Void)?
    /// While the phone's own player is open, AVKit runs these controls itself.
    static var paused = false
    private static var registered = false
    private static var musicMode = false
    /// The cover the page asked for last (a song's artwork address), and the last one that loaded.
    private static var wantedCover = ""
    private static var cover: (address: String, art: MPMediaItemArtwork)?
    private static var loadingCover = "", failedCover = ""

    /// { state: playing|paused|closed, kind: 'music' (songs; none for videos), title, subtitle, album, artwork
    ///   (the cover's address on the PC), position, duration (ms), hasPrev, hasNext }
    static func update(_ s: [String: Any]) {
        guard !paused else { return }
        let center = MPNowPlayingInfoCenter.default()
        let commands = MPRemoteCommandCenter.shared()
        let state = Json.str(s["state"])
        guard state == "playing" || state == "paused" else {
            center.nowPlayingInfo = nil
            enable(false)
            return
        }
        register()
        let music = Json.str(s["kind"]) == "music"
        setAudioMode(music: music)
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: Json.str(s["title"]),
            MPMediaItemPropertyArtist: Json.str(s["subtitle"]).isEmpty ? "Smile Media Streamer" : Json.str(s["subtitle"]),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Json.num(s["position"]) / 1000,
            MPNowPlayingInfoPropertyPlaybackRate: state == "playing" ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: (music ? MPNowPlayingInfoMediaType.audio : .video).rawValue,
        ]
        if music, !Json.str(s["album"]).isEmpty { info[MPMediaItemPropertyAlbumTitle] = Json.str(s["album"]) }
        let duration = Json.num(s["duration"]) / 1000
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        wantedCover = music ? Json.str(s["artwork"]) : ""
        if let cover, !wantedCover.isEmpty, cover.address == wantedCover { info[MPMediaItemPropertyArtwork] = cover.art }
        else if let logo { info[MPMediaItemPropertyArtwork] = logo }
        center.nowPlayingInfo = info
        enable(true)
        commands.nextTrackCommand.isEnabled = s["hasNext"] as? Bool ?? false
        commands.previousTrackCommand.isEnabled = s["hasPrev"] as? Bool ?? false
    }

    private static let logo: MPMediaItemArtwork? = {
        guard let image = UIImage(named: "Logo") else { return nil }
        return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }()

    /// Videos keep AppDelegate's .moviePlayback mode, which tunes the sound for films; songs get the plain mode.
    private static func setAudioMode(music: Bool) {
        guard music != musicMode else { return }
        musicMode = music
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: music ? .default : .moviePlayback)
    }

    /// The cover address the last update asked for, if it still has to be fetched: each album's once, and not again after
    /// it failed or was refused. Taking it counts as starting to fetch it.
    static func takeCoverToFetch() -> String? {
        guard !wantedCover.isEmpty, cover?.address != wantedCover, loadingCover != wantedCover, failedCover != wantedCover else { return nil }
        loadingCover = wantedCover
        return wantedCover
    }

    /// Fetches a song's cover with the sign-in cookies. MainViewController checks first that the address is the PC's.
    static func fetchCover(_ address: String, url: URL, cookies: [HTTPCookie]) {
        var request = URLRequest(url: url, timeoutInterval: 20)
        for (name, value) in HTTPCookie.requestHeaderFields(with: cookies) { request.setValue(value, forHTTPHeaderField: name) }
        CoverFetch.session.dataTask(with: request) { data, response, _ in
            let ok = (response as? HTTPURLResponse)?.statusCode == 200 && (data?.count ?? 0) <= 10_000_000
            let image = ok ? data.flatMap { UIImage(data: $0) } : nil
            DispatchQueue.main.async {
                if loadingCover == address { loadingCover = "" }
                guard let image else { failedCover = address; return }
                let art = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                cover = (address, art)
                // still that album: show it now rather than at the next update
                let center = MPNowPlayingInfoCenter.default()
                guard !paused, wantedCover == address, var info = center.nowPlayingInfo else { return }
                info[MPMediaItemPropertyArtwork] = art
                center.nowPlayingInfo = info
            }
        }.resume()
    }

    private static func register() {
        guard !registered else { return }
        registered = true
        let c = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ name: String) {
            command.addTarget { _ in
                if !paused { send?(name) }
                return .success
            }
        }
        on(c.playCommand, "play")
        on(c.pauseCommand, "pause")
        on(c.togglePlayPauseCommand, "toggle")
        on(c.nextTrackCommand, "next")
        on(c.previousTrackCommand, "prev")
        c.skipForwardCommand.preferredIntervals = [10]
        c.skipBackwardCommand.preferredIntervals = [10]
        on(c.skipForwardCommand, "forward")
        on(c.skipBackwardCommand, "rewind")
        c.changePlaybackPositionCommand.addTarget { event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            if !paused { send?("seek:\(event.positionTime)") }
            return .success
        }
    }

    private static func enable(_ on: Bool) {
        let c = MPRemoteCommandCenter.shared()
        for command in [c.playCommand, c.pauseCommand, c.togglePlayPauseCommand, c.skipForwardCommand,
                        c.skipBackwardCommand, c.changePlaybackPositionCommand] { command.isEnabled = on }
        if !on { c.nextTrackCommand.isEnabled = false; c.previousTrackCommand.isEnabled = false }
    }
}

/// The session song covers come through: no cookie store or cache of its own (the sign-in cookie goes in each request),
/// and no redirects, so the cookie never goes anywhere but the PC.
private final class CoverFetch: NSObject, URLSessionTaskDelegate {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: CoverFetch(), delegateQueue: nil)
    }()

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Local notifications (no push service is involved anywhere).
enum Notify {
    /// Asks for permission the first time; afterwards it just reports the answer.
    static func ask(_ then: ((Bool) -> Void)? = nil) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { ok, _ in
            DispatchQueue.main.async { then?(ok) }
        }
    }

    /// Shows a notification now. The same id replaces an earlier one.
    static func post(id: String, title: String, body: String, info: [String: String] = [:], thread: String? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = info
        if let thread { content.threadIdentifier = thread }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}
