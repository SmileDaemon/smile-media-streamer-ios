import Foundation

/// The page's window.android, the same bridge the Android app provides (MainActivity.Bridge), so the page's phone code
/// (public/android.js, mobile.js, theme.js, offline.js…) works unchanged. window.androidApp.platform is "ios" here.
///
/// Android's bridge answers the page synchronously. A WKWebView can't, so the getters (info, wakeInfo, alertsOn…)
/// read values the app keeps up to date inside the page (window.__svvIos.set, see MainViewController.refreshBridge),
/// and every other call is a message to the app (MainViewController.userContentController). The script is only
/// installed for pages from the connected PC, and the app checks each message's origin again.
enum Bridge {
    static func script(origin: String, state: [String: Any]) -> String {
        let initial = Json.encode(state) ?? "{}"
        return """
        (() => {
          'use strict';
          if (location.origin !== \(Json.quote(origin)) || window.android) return;
          const S = \(initial);
          const post = (m, ...a) => { try { window.webkit.messageHandlers.svv.postMessage({ m, a }); } catch (e) {} };
          const str = v => (v == null ? '' : String(v));
          Object.defineProperty(window, '__svvIos', { value: Object.freeze({ set(o) { Object.assign(S, o); } }) });
          window.android = Object.freeze({
            info: () => JSON.stringify(S.info),
            changeServer: () => post('changeServer'),
            checkUpdate: manual => post('checkUpdate', !!manual),
            openTailscale: () => post('openTailscale'),
            keepScreenOn: on => post('keepScreenOn', !!on),
            setTheme: (theme, bg) => post('setTheme', str(theme), str(bg)),
            share: (title, text) => post('share', str(title), str(text)),
            notify: (title, text) => post('notify', str(title), str(text)),
            saveWake: json => {
              try { const w = JSON.parse(json); if (w && Array.isArray(w.cards)) { S.wakeInfo = str(json); S.canWake = true; } } catch (e) {}
              post('saveWake', str(json));
            },
            wakeInfo: () => S.wakeInfo || '',
            canWake: () => !!S.canWake,
            wake: () => { post('wake'); return !!S.localNet; },
            playNative: json => post('playNative', str(json)),
            setAlerts: token => { S.alertToken = str(token); S.alertsOn = !!token; post('setAlerts', str(token)); },
            alertsOn: () => !!S.alertsOn,
            alertToken: () => S.alertToken || '',
            systemDark: () => !!S.systemDark,
            playerState: json => post('playerState', str(json)),
          });
          // iOS before 16.4 has no element fullscreen inside apps: the video goes to the phone's own fullscreen instead
          const V = HTMLVideoElement.prototype;
          if (!V.requestFullscreen && V.webkitEnterFullscreen) V.requestFullscreen = function () { this.webkitEnterFullscreen(); return Promise.resolve(); };
        })();
        """
    }

    /// Runs once the page's HTML is read.
    static let endScript = """
    (() => {
      if (!window.__svvIos) return;
      // no zooming in when a small text field gets the focus (the Android app doesn't zoom either)
      const vp = document.querySelector('meta[name=viewport]');
      if (vp && !/maximum-scale/.test(vp.content)) vp.content += ', maximum-scale=1';
      // a long press on a poster or card shouldn't bring up iOS's "Save image" menu
      const st = document.createElement('style');
      st.textContent = 'body.ios-app img, body.ios-app .card { -webkit-touch-callout: none; }';
      document.head.append(st);
    })();
    """
}
