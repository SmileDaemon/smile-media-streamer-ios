import MediaPlayer
import UIKit
import UserNotifications

/// Lock screen, Control Center and headphone / Bluetooth controls for the page's player (PlaybackService on Android).
/// The page reports what plays (bridge playerState); the buttons go back to it as window.__androidMedia commands.
enum NowPlaying {
    /// Sends a command to the page: play, pause, toggle, next, prev, forward, rewind, seek:<seconds>.
    static var send: ((String) -> Void)?
    /// While the phone's own player is open, AVKit runs these controls itself.
    static var paused = false
    private static var registered = false

    /// { state: playing|paused|closed, title, subtitle, position, duration (ms), hasPrev, hasNext }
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
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: Json.str(s["title"]),
            MPMediaItemPropertyArtist: Json.str(s["subtitle"]).isEmpty ? "Smile Media Streamer" : Json.str(s["subtitle"]),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Json.num(s["position"]) / 1000,
            MPNowPlayingInfoPropertyPlaybackRate: state == "playing" ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
        ]
        let duration = Json.num(s["duration"]) / 1000
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        center.nowPlayingInfo = info
        enable(true)
        commands.nextTrackCommand.isEnabled = s["hasNext"] as? Bool ?? false
        commands.previousTrackCommand.isEnabled = s["hasPrev"] as? Bool ?? false
    }

    private static let artwork: MPMediaItemArtwork? = {
        guard let image = UIImage(named: "Logo") else { return nil }
        return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }()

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
