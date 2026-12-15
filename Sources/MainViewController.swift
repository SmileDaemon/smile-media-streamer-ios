import UIKit
import WebKit

/// Smile Media Streamer for iPhone and iPad.
///
/// The PC runs the library server; this app shows its UI (the same one the desktop and Android apps show) in a web
/// view and adds what a phone needs on top: a first-run screen to pick the PC, a swipe from the left edge to step
/// back, landscape fullscreen, downloads to the Files app, lock-screen and headphone controls, keeping the screen on
/// while a video plays, the phone's own player, new-episode notifications and Wake-on-LAN.
///
/// The page talks to the app through window.android (Bridge.swift), the same bridge the Android app provides.
/// It only answers pages from the PC the app is connected to.
final class MainViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler,
    WKDownloadDelegate, UIGestureRecognizerDelegate {
    static weak var current: MainViewController?
    private static var pendingVideo: String?, pendingView: String?

    private var web: WKWebView?
    private var setupView: SetupView?
    private var errorView: ErrorView?
    private var server: String?
    private var pageReady = false
    private var playing = false
    private var palette = Palette(day: false)
    private let progress = UIProgressView(progressViewStyle: .bar)
    private let downloadButton = UIButton(type: .system)
    private var watchers: [NSKeyValueObservation] = []
    private var nativePlayer: NativePlayer?
    private var forceLandscape = false
    private var edgeFired = false
    private var savedFiles: [ObjectIdentifier: URL] = [:]

    // MARK: - lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        MainViewController.current = self
        // the theme the page last used; before the first page, follow the phone
        palette = Palette(day: Prefs.day ?? (traitCollection.userInterfaceStyle != .dark))
        view.backgroundColor = palette.bg
        NowPlaying.send = { [weak self] command in self?.media(command) }
        Downloads.shared.onMessage = { [weak self] text in self?.toast(text) }
        Downloads.shared.onProgress = { [weak self] got, want, count in self?.showDownloads(got, want, count) }
        setUpDownloadButton()
        Downloads.shared.report(force: true)
        NotificationCenter.default.addObserver(self, selector: #selector(becameActive), name: UIApplication.didBecomeActiveNotification, object: nil)

        server = Prefs.server
        if server == nil { showSetup(message: nil) } else { showWeb() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        nativePlayer?.hostAppeared()
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { palette.day ? .darkContent : .lightContent }
    override var prefersHomeIndicatorAutoHidden: Bool { playing }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        if forceLandscape { return .landscape }
        return UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
    }

    /// The phone switched between light and dark: tell the page (its "Match my phone" setting).
    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previous) else { return }
        refreshBridge()
        web?.evaluateJavaScript("window.__androidSystemTheme && window.__androidSystemTheme(\(systemDark))")
    }

    @objc private func becameActive() {
        if web != nil { refreshBridge() } // Wi-Fi or not, for Wake-on-LAN
        Downloads.shared.report(force: true)
    }

    // MARK: - choosing the PC

    /// svv://connect?server=https://… (the /android page's "Open the app and connect"). A link can come from any web
    /// page, so it never switches the PC by itself: the first time it only fills in the address, later it asks first.
    func handleLink(_ url: URL) {
        guard url.scheme?.lowercased() == "svv", url.host?.lowercased() == "connect",
              let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "server" })?.value,
              let linked = ServerAddress.normalize(raw), linked != server else { return }
        guard let current = server else { showSetup(message: nil, linked: linked); return }
        let alert = UIAlertController(title: "Switch PC?", message: "Connect this app to \(linked) instead of \(current)?", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Switch", style: .default) { [weak self] _ in self?.connect(to: linked) })
        presentAlert(alert)
    }

    private func connect(to url: String) {
        // the alerts-only token belongs to the PC that made it: never send it to another address
        if let old = server, old != url { Alerts.set(token: nil) }
        server = url
        Prefs.server = url
        removeSetup()
        if web == nil { showWeb() }
        else { hideError(); installBridge(); load() }
    }

    private func showSetup(message: String?, linked: String? = nil) {
        setupView?.removeFromSuperview()
        let setup = SetupView(palette: palette, prefill: linked ?? server, message: message, canCancel: server != nil && web != nil)
        setup.onConnect = { [weak self, weak setup] typed in
            guard let self, let setup else { return }
            guard let url = ServerAddress.normalize(typed) else { setup.setStatus("Type the PC's address.", error: true); return }
            setup.setStatus("Connecting to \(url) …", error: false)
            setup.busy(true)
            Task { @MainActor in
                let problem = await ServerAddress.probe(url)
                setup.busy(false)
                if let problem { setup.setStatus(problem, error: true) } else { self.connect(to: url) }
            }
        }
        setup.onTailscale = { [weak self] in self?.openTailscale() }
        setup.onCancel = { [weak self] in self?.removeSetup() }
        cover(with: setup)
        setupView = setup
    }

    private func removeSetup() {
        setupView?.removeFromSuperview()
        setupView = nil
    }

    /// The setup and error screens cover the whole window (their content keeps to the safe area).
    private func cover(with overlay: UIView) {
        overlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(overlay)
        NSLayoutConstraint.activate([
            overlay.topAnchor.constraint(equalTo: view.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            overlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        view.bringSubviewToFront(downloadButton)
    }

    // MARK: - the web UI

    private func showWeb() {
        if web == nil {
            let config = WKWebViewConfiguration()
            config.allowsInlineMediaPlayback = true
            config.mediaTypesRequiringUserActionForPlayback = []
            config.allowsPictureInPictureMediaPlayback = true
            config.allowsAirPlayForMediaPlayback = true
            // the PC tells the app's windows apart by this (lib/remote.js: "iPhone app")
            config.applicationNameForUserAgent = "Mobile/15E148 SmileVideoViewerIOS/\(App.version)"
            config.defaultWebpagePreferences.preferredContentMode = .mobile // iPads too say "iPad", not "Macintosh"
            if #available(iOS 16.4, *) { config.preferences.isElementFullscreenEnabled = true }
            config.userContentController.add(WeakScriptHandler(self), name: "svv")

            let w = WKWebView(frame: .zero, configuration: config)
            w.navigationDelegate = self
            w.uiDelegate = self
            w.allowsLinkPreview = false
            w.allowsBackForwardNavigationGestures = false
            w.isOpaque = false
            w.scrollView.contentInsetAdjustmentBehavior = .never
            #if DEBUG
            if #available(iOS 16.4, *) { w.isInspectable = true }
            #endif
            w.translatesAutoresizingMaskIntoConstraints = false
            view.insertSubview(w, at: 0)
            // inside the safe area, like Android's fitsSystemWindows: the status bar and home indicator stay clear
            NSLayoutConstraint.activate([
                w.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                w.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
                w.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
                w.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            ])

            // back: a swipe from the left edge does what Esc does on the desktop (window.__androidBack)
            let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(edgeSwipe(_:)))
            edge.edges = .left
            edge.delegate = self
            w.addGestureRecognizer(edge)

            progress.progressTintColor = Palette.accent
            progress.trackTintColor = .clear
            progress.translatesAutoresizingMaskIntoConstraints = false
            w.addSubview(progress)
            NSLayoutConstraint.activate([
                progress.topAnchor.constraint(equalTo: w.topAnchor),
                progress.leadingAnchor.constraint(equalTo: w.leadingAnchor),
                progress.trailingAnchor.constraint(equalTo: w.trailingAnchor),
            ])
            watchers.append(w.observe(\.estimatedProgress, options: [.new]) { [weak self] web, _ in
                self?.progress.setProgress(Float(web.estimatedProgress), animated: true)
            })
            watchers.append(w.observe(\.fullscreenState, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { self?.fullscreenChanged() }
            })
            web = w
            paint()
            installBridge()
        }
        hideError()
        load()
    }

    private func load() {
        guard let web, let server, let url = URL(string: server) else { return }
        web.load(URLRequest(url: url))
    }

    private func reload() {
        guard let web else { return }
        if web.url == nil || ServerAddress.origin(of: web.url) != ServerAddress.origin(of: server) { load() } else { web.reload() }
    }

    /// Fullscreen video: turn to landscape, like the Android app; back to free turning afterwards.
    private func fullscreenChanged() {
        guard let web, UIDevice.current.userInterfaceIdiom == .phone else { return }
        let full = web.fullscreenState == .inFullscreen || web.fullscreenState == .enteringFullscreen
        guard full != forceLandscape else { return }
        forceLandscape = full
        setNeedsUpdateOfSupportedInterfaceOrientations()
        view.window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: full ? .landscape : .allButUpsideDown)) { _ in }
    }

    @objc private func edgeSwipe(_ gesture: UIScreenEdgePanGestureRecognizer) {
        switch gesture.state {
        case .began:
            edgeFired = false
        case .changed where !edgeFired && gesture.translation(in: view).x > 70:
            edgeFired = true
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            goBack()
        default:
            break
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    /// Undo one step, the way Esc does on the desktop (dialog → player → details → library).
    private func goBack() {
        guard let web, setupView == nil, errorView == nil else { return }
        web.evaluateJavaScript("(window.__androidBack && window.__androidBack()) ? 1 : 0") { result, _ in
            if (result as? NSNumber)?.intValue == 1 { return }
            if web.canGoBack { web.goBack() }
        }
    }

    private func paint() {
        view.backgroundColor = palette.bg
        web?.backgroundColor = palette.bg
        web?.scrollView.backgroundColor = palette.bg
        web?.underPageBackgroundColor = palette.bg
        setNeedsStatusBarAppearanceUpdate()
    }

    // MARK: - navigation

    private func isMine(_ url: URL?) -> Bool {
        guard let server else { return false }
        return ServerAddress.origin(of: url) == ServerAddress.origin(of: server)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        let scheme = url.scheme?.lowercased() ?? ""
        // no addresses in the log: the PC's own paths only, never its host or a query
        devLog("navigation scheme=\(scheme) mine=\(isMine(url)) path=\(isMine(url) ? url.path : "-") download=\(action.shouldPerformDownload) mainFrame=\(action.targetFrame?.isMainFrame ?? false)")
        if scheme == "svv" { handleLink(url); return decisionHandler(.cancel) }
        if action.shouldPerformDownload { // <a download>: the PC's files download in the background; blobs (recovery codes) right here
            if isMine(url) { startDownload(url); return decisionHandler(.cancel) }
            return decisionHandler(.download)
        }
        if isMine(url) || ["about", "blob", "data"].contains(scheme) { return decisionHandler(.allow) }
        // embedded frames (the 🎞 trailer player, book chapters) stay inside the page
        if let target = action.targetFrame, !target.isMainFrame { return decisionHandler(.allow) }
        // other web pages (themoviedb, Tailscale, Google sign-in…) open outside the app; other kinds of link are dropped
        if Self.outsideSchemes.contains(scheme) { UIApplication.shared.open(url) }
        decisionHandler(.cancel)
    }

    /// The only kinds of link the app hands to iOS: the page never needs another, so a stray `foo://` link can't start some other app.
    private static let outsideSchemes: Set<String> = ["http", "https", "mailto", "tel"]

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let disposition = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        guard response.isForMainFrame, disposition.lowercased().hasPrefix("attachment") || !response.canShowMIMEType else {
            return decisionHandler(.allow)
        }
        devLog("attachment response mine=\(isMine(response.response.url)) path=\(isMine(response.response.url) ? response.response.url?.path ?? "-" : "-")")
        if let url = response.response.url, isMine(url) { startDownload(url); return decisionHandler(.cancel) }
        decisionHandler(.download)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        progress.isHidden = false
        progress.setProgress(0.05, animated: false)
        pageReady = false
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        progress.isHidden = true
        pageReady = isMine(webView.url)
        deliverOpen()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { loadFailed(error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { loadFailed(error) }

    private func loadFailed(_ error: Error) {
        progress.isHidden = true
        let e = error as NSError
        if e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled { return }
        if e.domain == "WebKitErrorDomain" && (e.code == 102 || e.code == 204) { return } // a download took over / media opened by itself
        showError(e.localizedDescription)
    }

    /// iOS may end the page's process while the app is in the background: load it again.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { reload() }

    // MARK: - window.open, alert(), confirm(), prompt()

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url {
            if isMine(url) { webView.load(action.request) }
            else if Self.outsideSchemes.contains(url.scheme?.lowercased() ?? "") { UIApplication.shared.open(url) }
        }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping () -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        presentAlert(alert, orElse: completionHandler)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (Bool) -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        presentAlert(alert) { completionHandler(false) }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        alert.addTextField { $0.text = defaultText }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak alert] _ in completionHandler(alert?.textFields?.first?.text ?? "") })
        presentAlert(alert) { completionHandler(nil) }
    }

    private var topController: UIViewController {
        var top: UIViewController = self
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    /// Shows an alert on top of whatever is open. If another alert is already up, it calls orElse instead.
    private func presentAlert(_ alert: UIAlertController, orElse: (() -> Void)? = nil) {
        let top = topController
        if top is UIAlertController { orElse?(); return }
        top.present(alert, animated: true)
    }

    // MARK: - "can't reach the PC"

    private func showError(_ detail: String?) {
        hideError()
        let screen = ErrorView(palette: palette, server: server ?? "", detail: detail, canWake: wakeJSON != nil)
        screen.onRetry = { [weak self] in self?.hideError(); self?.reload() }
        screen.onWake = { [weak self, weak screen] in self?.wakeAndWait(screen) }
        screen.onTailscale = { [weak self] in self?.openTailscale() }
        screen.onChange = { [weak self] in self?.showSetup(message: nil) }
        cover(with: screen)
        errorView = screen
        if let setupView { view.bringSubviewToFront(setupView) }
    }

    private func hideError() {
        errorView?.removeFromSuperview()
        errorView = nil
    }

    /// Wake the PC, then keep trying to reach it for two minutes and open the library when it answers.
    private func wakeAndWait(_ screen: ErrorView?) {
        let local = WakeOnLan.onLocalNetwork
        screen?.setWakeStatus(local ? "Sending the wake-up signal…"
                                    : "This phone isn't on Wi-Fi. Wake-on-LAN only works on the PC's home network (Tailscale can't carry it). Sending anyway…")
        let json = wakeJSON
        Task { @MainActor [weak self] in
            let sent = await Task.detached { WakeOnLan.send(json) }.value
            guard sent > 0 else { screen?.setWakeStatus("The PC's network details aren't saved yet. Connect to it once while it's on."); return }
            let until = Date().addingTimeInterval(120)
            while let self, let screen, self.errorView === screen, Date() < until {
                screen.setWakeStatus("Wake-up sent. Waiting for the PC to start… (\(Int(until.timeIntervalSinceNow)) s)")
                if let server = self.server, await ServerAddress.probe(server) == nil { self.hideError(); self.reload(); return }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
            if let self, let screen, self.errorView === screen {
                screen.setWakeStatus("The PC didn't answer. Check that Wake-on-LAN is turned on for its network card (see Settings → This phone app)."
                                     + (local ? "" : " And be on the PC's home Wi-Fi."))
            }
        }
    }

    // MARK: - the bridge (window.android)

    private var systemDark: Bool { traitCollection.userInterfaceStyle == .dark }
    private var wakeJSON: String? { server.flatMap { Prefs.wake(for: $0) } }

    private func info() -> [String: Any] {
        ["version": App.version, "versionCode": App.build, "server": server ?? "", "tailscale": false, "tv": false,
         "platform": "ios", "ios": UIDevice.current.systemVersion,
         "device": UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone",
         "nativeCluster": true] // playNative takes { cluster } (a cluster video); 0.1.1 and older don't
    }

    private func bridgeState() -> [String: Any] {
        ["info": info(), "systemDark": systemDark, "wakeInfo": wakeJSON ?? "", "canWake": wakeJSON != nil,
         "alertsOn": Alerts.on, "alertToken": Prefs.alertToken ?? "", "localNet": WakeOnLan.onLocalNetwork]
    }

    /// The bridge for the next pages (it carries the PC's origin and the current values).
    private func installBridge() {
        guard let web, let server else { return }
        let scripts = web.configuration.userContentController
        scripts.removeAllUserScripts()
        scripts.addUserScript(WKUserScript(source: Bridge.script(origin: ServerAddress.origin(of: server), state: bridgeState()),
                                           injectionTime: .atDocumentStart, forMainFrameOnly: true))
        scripts.addUserScript(WKUserScript(source: Bridge.endScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    }

    /// Brings the bridge's values up to date in the open page and for the next ones.
    private func refreshBridge() {
        installBridge()
        guard let json = Json.encode(bridgeState()) else { return }
        web?.evaluateJavaScript("window.__svvIos && window.__svvIos.set(\(json))")
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "svv", message.frameInfo.isMainFrame, let server,
              ServerAddress.origin(of: message.frameInfo.securityOrigin) == ServerAddress.origin(of: server),
              let body = message.body as? [String: Any], let method = body["m"] as? String else { return }
        let args = body["a"] as? [Any] ?? []
        let a0 = args.count > 0 ? Json.str(args[0]) : "", a1 = args.count > 1 ? Json.str(args[1]) : ""
        let flag = args.first as? Bool ?? false
        switch method {
        case "changeServer": showSetup(message: nil)
        case "checkUpdate": if flag { toast("The iPhone app updates from where it was installed (SideStore, AltStore or TestFlight), not from the PC.") }
        case "openTailscale": openTailscale()
        case "keepScreenOn": UIApplication.shared.isIdleTimerDisabled = flag
        case "setTheme": setTheme(a0, background: a1)
        case "share": share(a1)
        case "notify": Notify.ask { ok in if ok { Notify.post(id: "messages", title: a0, body: a1) } }
        case "saveWake": saveWake(a0)
        case "wake":
            let json = wakeJSON
            DispatchQueue.global(qos: .userInitiated).async { WakeOnLan.send(json) }
        case "playNative": playNative(a0)
        case "setAlerts":
            Alerts.set(token: a0)
            if !a0.isEmpty { Notify.ask() }
            refreshBridge()
        case "playerState": playerState(a0)
        default: break
        }
    }

    /// theme.js: the page switched to "day" or "night"; background is its --bg color (#rrggbb).
    private func setTheme(_ theme: String, background: String) {
        let day = theme == "day"
        Prefs.day = day
        palette = Palette(day: day)
        if let bg = UIColor(hex: background) { palette.bg = bg } // high contrast: pure black / white
        paint()
    }

    /// The share sheet (watch-together invites).
    private func share(_ text: String) {
        let sheet = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        if let pop = sheet.popoverPresentationController { // iPad
            pop.sourceView = view
            pop.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            pop.permittedArrowDirections = []
        }
        topController.present(sheet, animated: true)
    }

    /// The PC's Wake-on-LAN details from /api/wol, kept for when it's asleep.
    private func saveWake(_ json: String) {
        guard let server, let o = Json.parse(json), o["cards"] is [Any] else { return }
        Prefs.setWake(json, for: server)
        refreshBridge()
    }

    /// { state: playing|paused|closed, kind: 'music' or none, title, subtitle, album, artwork, position, duration (ms), hasPrev, hasNext }
    private func playerState(_ json: String) {
        guard let s = Json.parse(json) else { return }
        playing = Json.str(s["state"]) == "playing" && Json.str(s["kind"]) != "music" // the home indicator hides for videos only
        NowPlaying.update(s)
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        // a song's cover for the lock screen: only the PC's own cover addresses, fetched with the sign-in cookie
        if let address = NowPlaying.takeCoverToFetch(), let url = URL(string: address), isMine(url), url.path.hasPrefix("/api/music/cover/") {
            signInCookies { cookies in NowPlaying.fetchCover(address, url: url, cookies: cookies) }
        }
    }

    /// From the lock screen, Control Center or headphones.
    private func media(_ command: String) {
        web?.evaluateJavaScript("window.__androidMedia && window.__androidMedia(\(Json.quote(command)))")
    }

    // MARK: - the phone's own player

    /// json: { id, title, start, hls, audioCount }; for a video on another PC { id, peer, title, start }; for a video in
    /// the cluster { cluster, title, start }, where cluster is its key as the page put it in /clusterstream/<key>
    private func playNative(_ json: String) {
        guard nativePlayer == nil, let server, let o = Json.parse(json) else { return }
        // the key is encodeURIComponent's characters only (no / ? #), within the PC's 300-character limit
        let cluster = Json.str(o["cluster"])
        let fromCluster = cluster.count <= 300 && cluster.matches("^[A-Za-z0-9%._~!*'()-]+\\z") && !cluster.matches("^\\.+\\z")
        let id = fromCluster ? cluster : Json.str(o["id"])
        guard fromCluster || id.isVideoId else { return }
        let peer = Json.str(o["peer"])
        let fromPeer = !fromCluster && peer.matches("^[a-f0-9]{1,32}$")
        let request = NativePlayer.Request(id: id, peer: fromPeer ? peer : nil, cluster: fromCluster, title: Json.str(o["title"]),
                                           start: Json.num(o["start"]), hls: !fromPeer && !fromCluster && (o["hls"] as? Bool ?? false))
        signInCookies { [weak self] cookies in
            guard let self, self.nativePlayer == nil else { return }
            NowPlaying.paused = true
            let player = NativePlayer(request: request, server: server, cookies: cookies) { [weak self] result in
                NowPlaying.paused = false
                self?.nativePlayer = nil
                self?.nativeDone(result)
            }
            self.nativePlayer = player
            player.present(on: self.topController)
        }
    }

    /// Back from the phone's player: the page saves where it stopped.
    private func nativeDone(_ result: [String: Any]) {
        guard let json = Json.encode(result) else { return }
        web?.evaluateJavaScript("window.__androidNativeDone && window.__androidNativeDone(\(json))")
    }

    /// The web view's cookies for the PC (the sign-in), for requests the app makes itself.
    private func signInCookies(_ then: @escaping ([HTTPCookie]) -> Void) {
        guard let web, let host = server.flatMap({ URL(string: $0)?.host?.lowercased() }) else { return then([]) }
        web.configuration.websiteDataStore.httpCookieStore.getAllCookies { all in
            then(all.filter { cookie in
                let domain = cookie.domain.lowercased()
                return domain == host || ("." + host).hasSuffix(domain.hasPrefix(".") ? domain : "." + domain)
            })
        }
    }

    // MARK: - downloads

    private func startDownload(_ url: URL) {
        signInCookies { cookies in
            devLog("download path=\(url.path) with \(cookies.count) cookie(s)") // only the PC's own links come here
            Downloads.shared.start(url, cookies: cookies)
        }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

    /// Files the page makes itself (blob: links, e.g. recovery codes) are saved here, straight to the Files app.
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let dest = Downloads.unique(Downloads.folder.appendingPathComponent(Downloads.clean(suggestedFilename)))
        savedFiles[ObjectIdentifier(download)] = dest
        completionHandler(dest)
    }

    func downloadDidFinish(_ download: WKDownload) {
        let name = savedFiles.removeValue(forKey: ObjectIdentifier(download))?.lastPathComponent ?? "The file"
        toast("Saved \(name). It's in the Files app.")
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        savedFiles[ObjectIdentifier(download)] = nil
        toast("Couldn't save the file: \(error.localizedDescription)")
    }

    private func setUpDownloadButton() {
        var c = UIButton.Configuration.filled()
        c.baseBackgroundColor = Palette.accent
        c.baseForegroundColor = .white
        c.cornerStyle = .capsule
        c.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14)
        downloadButton.configuration = c
        downloadButton.isHidden = true
        downloadButton.addAction(UIAction { [weak self] _ in self?.downloadsMenu() }, for: .touchUpInside)
        downloadButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(downloadButton)
        NSLayoutConstraint.activate([
            downloadButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            downloadButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
        ])
    }

    private func showDownloads(_ got: Int64, _ want: Int64, _ count: Int) {
        downloadButton.isHidden = count == 0
        guard count > 0 else { return }
        let percent = want > 0 ? " \(Int(Double(got) / Double(want) * 100))%" : ""
        downloadButton.configuration?.title = "⬇" + (count > 1 ? " \(count) files" : "") + percent
        view.bringSubviewToFront(downloadButton)
    }

    private func downloadsMenu() {
        let sheet = UIAlertController(title: "Downloads", message: "They go on with the app closed. Finished files are in the Files app.", preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "Open the Files app", style: .default) { _ in MainViewController.openFiles() })
        sheet.addAction(UIAlertAction(title: "Stop all downloads", style: .destructive) { _ in Downloads.shared.cancelAll() })
        sheet.addAction(UIAlertAction(title: "Close", style: .cancel))
        if let pop = sheet.popoverPresentationController { pop.sourceView = downloadButton; pop.sourceRect = downloadButton.bounds }
        presentAlert(sheet)
    }

    /// The Files app, at this app's folder.
    static func openFiles() {
        let path = Downloads.folder.path
        guard let url = URL(string: "shareddocuments://" + (path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path)) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: - a tapped notification opens that video or page

    static func open(video: String?, view name: String?) {
        if let video, video.isVideoId { pendingVideo = video }
        if let name, name.matches("^[a-z]{1,30}$") { pendingView = name }
        current?.deliverOpen()
    }

    private func deliverOpen() {
        guard let web, pageReady else { return }
        if let name = Self.pendingView {
            Self.pendingView = nil
            web.evaluateJavaScript("window.__androidView && window.__androidView(\(Json.quote(name)))")
        }
        if let video = Self.pendingVideo {
            Self.pendingVideo = nil
            web.evaluateJavaScript("window.__androidOpen && window.__androidOpen(\(Json.quote(video)))")
        }
    }

    // MARK: - helpers

    private func openTailscale() {
        // the App Store page shows "Open" when Tailscale is installed
        if let url = URL(string: "https://apps.apple.com/app/id1470499037") { UIApplication.shared.open(url) }
    }

    private func toast(_ text: String) {
        let label = UILabel()
        label.text = text
        label.numberOfLines = 0
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 15)
        label.textColor = .white
        let bubble = UIView()
        bubble.backgroundColor = UIColor(white: 0.12, alpha: 0.94)
        bubble.layer.cornerRadius = 12
        bubble.alpha = 0
        bubble.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        bubble.addSubview(label)
        view.addSubview(bubble)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 12),
            label.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -12),
            label.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -16),
            bubble.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            bubble.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -64),
            bubble.widthAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor, constant: -40),
            bubble.widthAnchor.constraint(lessThanOrEqualToConstant: 480),
        ])
        UIView.animate(withDuration: 0.2) { bubble.alpha = 1 }
        UIView.animate(withDuration: 0.3, delay: 3.5, options: []) { bubble.alpha = 0 } completion: { _ in bubble.removeFromSuperview() }
    }
}
