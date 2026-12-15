import AVKit
import UIKit

/// The phone's own player (NativePlayerActivity on Android): Apple's AVPlayerViewController, which offers the
/// file's sound tracks and subtitles, AirPlay and picture-in-picture, and goes on playing with the screen locked. It
/// plays the PC's /stream/<id> (or the adaptive /api/hls/<id>/master.m3u8), a peer's /peerstream/<peer>/<id> or a
/// cluster video's /clusterstream/<key> with the app's sign-in cookie, and hands the position (and the video's length)
/// back to the page when it closes.
///
/// iPhones play MP4 / MOV / M4V (H.264, HEVC; AAC, AC3, E-AC3) themselves. Anything else (MKV, AVI, WebM…) fails to
/// open, and the player then switches to the adaptive stream, which the PC converts as it goes. That stream carries
/// only the file's first sound track.
final class NativePlayer: NSObject, AVPlayerViewControllerDelegate {
    struct Request {
        let id: String      // a cluster video's id is its key, as the page put it in /clusterstream/<key>
        let peer: String?   // a video on another PC (peers.js), played through this one
        let cluster: Bool   // a video in the cluster (cluster.js), played through this PC
        let title: String
        let start: Double
        let hls: Bool
    }

    private let request: Request
    private let server: String
    private let cookies: [HTTPCookie]
    private let onDone: ([String: Any]) -> Void
    private weak var host: UIViewController?
    private let controller = AVPlayerViewController()
    private let player = AVPlayer()
    private var usingHls: Bool
    private var triedOther = false
    private var startAt: Double
    private var started = false, ended = false, inPip = false, finished = false
    private var statusWatch: NSKeyValueObservation?
    private var itemWatchers: [NSObjectProtocol] = []

    init(request: Request, server: String, cookies: [HTTPCookie], onDone: @escaping ([String: Any]) -> Void) {
        self.request = request
        self.server = server
        self.cookies = cookies
        self.onDone = onDone
        self.usingHls = request.hls
        self.startAt = request.start
        super.init()
    }

    func present(on host: UIViewController) {
        self.host = host
        controller.player = player
        controller.delegate = self
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.modalPresentationStyle = .fullScreen
        open(hls: usingHls, at: startAt)
        host.present(controller, animated: true)
    }

    private var currentSeconds: Double {
        let t = player.currentTime().seconds
        return started && t.isFinite ? t : startAt
    }

    private func open(hls: Bool, at seconds: Double) {
        usingHls = hls
        startAt = seconds
        started = false
        let path: String
        if request.cluster { path = "clusterstream/\(request.id)" }
        else if let peer = request.peer { path = "peerstream/\(peer)/\(request.id)" }
        else { path = hls ? "api/hls/\(request.id)/master.m3u8" : "stream/\(request.id)" }
        guard let url = URL(string: server + path) else { return fail("That video's address isn't valid.") }

        let asset = AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: cookies])
        let item = AVPlayerItem(asset: asset)
        let title = AVMutableMetadataItem()
        title.identifier = .commonIdentifierTitle
        title.value = request.title as NSString
        title.extendedLanguageTag = "und"
        item.externalMetadata = [title]

        statusWatch = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            DispatchQueue.main.async { self?.statusChanged(item) }
        }
        itemWatchers.forEach { NotificationCenter.default.removeObserver($0) }
        itemWatchers = [
            NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                self?.ended = true
                self?.close()
            },
            NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] note in
                let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                self?.playbackFailed(error)
            },
        ]
        player.replaceCurrentItem(with: item)
    }

    private func statusChanged(_ item: AVPlayerItem) {
        guard item === player.currentItem, !finished else { return }
        switch item.status {
        case .readyToPlay where !started:
            started = true
            if startAt > 1 {
                let to = CMTime(seconds: startAt, preferredTimescale: 600)
                player.seek(to: to, toleranceBefore: CMTime(seconds: 2, preferredTimescale: 600), toleranceAfter: .zero) { [weak self] _ in
                    self?.player.play()
                }
            } else {
                player.play()
            }
        case .failed:
            playbackFailed(item.error)
        default:
            break
        }
    }

    /// A format this iPhone can't play → the adaptive stream (the PC converts it); the adaptive stream failing → the original file.
    private func playbackFailed(_ error: Error?) {
        guard !finished else { return }
        if !triedOther && request.peer == nil && !request.cluster { // peers and the cluster have no adaptive stream
            triedOther = true
            open(hls: !usingHls, at: currentSeconds)
            return
        }
        fail("This iPhone can't play this video (\(error?.localizedDescription ?? "unknown error")). Use the app's own player instead.")
    }

    /// Closes the player (at the end of the video).
    private func close() {
        if controller.presentingViewController != nil { controller.dismiss(animated: true) { self.finish() } }
        else { finish() }
    }

    /// The person closed the player, or it ended: hand the position back to the page.
    private func finish() {
        guard !finished else { return }
        finished = true
        var t = currentSeconds
        let length = player.currentItem?.duration.seconds ?? 0
        let d = started && length.isFinite && length > 0 ? length : 0 // a cluster video's position is saved with its length
        if ended, d > 0 { t = d }
        player.pause()
        statusWatch = nil
        itemWatchers.forEach { NotificationCenter.default.removeObserver($0) }
        itemWatchers = []
        player.replaceCurrentItem(with: nil)
        onDone(["id": request.id, "t": t.isFinite ? t : 0, "d": d, "ended": ended, "cluster": request.cluster])
    }

    private func fail(_ message: String) {
        guard !finished else { return }
        finished = true
        player.pause()
        player.replaceCurrentItem(with: nil)
        if controller.presentingViewController != nil { controller.dismiss(animated: true) }
        onDone(["id": request.id, "t": startAt.isFinite ? startAt : 0, "ended": false, "cluster": request.cluster, "error": message])
    }

    /// The app's screen is showing again. If the player went away without telling us (and isn't in picture-in-picture), it was closed.
    func hostAppeared() {
        if !inPip && !finished && controller.presentingViewController == nil { finish() }
    }

    // MARK: AVPlayerViewControllerDelegate

    func playerViewController(_ playerViewController: AVPlayerViewController,
                              willEndFullScreenPresentationWithAnimationCoordinator coordinator: UIViewControllerTransitionCoordinator) {
        coordinator.animate(alongsideTransition: nil) { context in
            if !context.isCancelled && !self.inPip { self.finish() }
        }
    }

    func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
        inPip = true
    }

    func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
        inPip = false
        // closed from the small window (not brought back to full size): done
        DispatchQueue.main.async {
            if self.controller.presentingViewController == nil { self.finish() }
        }
    }

    /// The small window's "full size" button: show the player again.
    func playerViewController(_ playerViewController: AVPlayerViewController,
                              restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        guard let host, controller.presentingViewController == nil, !finished else { completionHandler(true); return }
        var top: UIViewController = host
        while let p = top.presentedViewController, !p.isBeingDismissed { top = p }
        top.present(controller, animated: true) { completionHandler(true) }
    }
}
