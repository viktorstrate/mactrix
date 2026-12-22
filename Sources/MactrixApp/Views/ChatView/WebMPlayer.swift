import WebKit

/// WebKit can decode WebM on systems where AVPlayer can't. Only a fixed, app-owned
/// page is loaded. Neither the sender's filename nor the media bytes become markup.
@MainActor
final class WebMPlayer {
  enum Event {
    case playing, paused, failed
    case progress(TimeInterval, TimeInterval?)
  }

  private let directory: URL
  private let view: WKWebView
  private let events = Events()

  init(url: URL, host: NSView, video: Bool, report: @escaping (Event) -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    self.directory = directory
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    let page = directory.appendingPathComponent("player.html")
    do {
      // The SDK download and this directory are on the same temporary volume.
      try FileManager.default.linkItem(at: url, to: directory.appendingPathComponent("clip.webm"))
      try Self.page.write(to: page, atomically: true, encoding: .utf8)
    } catch {
      try? FileManager.default.removeItem(at: directory)
      throw error
    }

    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.mediaTypesRequiringUserActionForPlayback = []
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    configuration.userContentController.add(events, contentWorld: .defaultClient, name: "playback")
    configuration.userContentController.addUserScript(
      WKUserScript(
        source: Self.controls(video: video), injectionTime: .atDocumentEnd, forMainFrameOnly: true,
        in: .defaultClient))
    view = WKWebView(frame: host.bounds, configuration: configuration)
    view.navigationDelegate = events
    view.alphaValue = 0
    events.report = { [weak view] event in
      if video, case .playing = event { view?.alphaValue = 1 }
      report(event)
    }
    if video {
      view.autoresizingMask = [.width, .height]
    } else {
      // Audio keeps the native waveform, keyboard controls, and accessibility labels.
      view.frame = NSRect(x: 0, y: 0, width: 1, height: 1)
      view.setAccessibilityElement(false)
    }
    host.addSubview(view)
    view.loadFileURL(page, allowingReadAccessTo: directory)
  }

  func play() { run("media.play().catch(failed); void 0") }
  func pause() { run("media.pause()") }
  func seek(to fraction: Double) { run("seek(\(fraction))") }

  private func run(_ script: String) {
    view.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self] result in
      if case .failure = result { self?.events.report?(.failed) }
    }
  }

  isolated deinit {
    events.report = nil
    view.pauseAllMediaPlayback(completionHandler: nil)
    view.stopLoading()
    view.removeFromSuperview()
    try? FileManager.default.removeItem(at: directory)
  }

  private static let page = """
    <!doctype html>
    <meta http-equiv="Content-Security-Policy"
      content="default-src 'none'; media-src file:; style-src 'unsafe-inline'">
    <style>body{margin:0;background:black} video{width:100vw;height:100vh}</style>
    <video src="clip.webm" playsinline controls preload="auto"></video>
    """

  // Only this script in the app's isolated content world can talk to the native controls.
  private static func controls(video: Bool) -> String {
    """
    const media = document.querySelector("video");
    const seekableDuration = () =>
      Number.isFinite(media.duration) && media.duration > 0 && media.seekable.length
        ? media.duration : null;
    const seek = fraction => {
      const duration = seekableDuration();
      if (duration) media.currentTime = duration * fraction;
    };
    const report = event => window.webkit.messageHandlers.playback.postMessage({
      event, position: media.currentTime, duration: seekableDuration()
    });
    const failed = () => report("error");
    for (const event of ["playing","pause","error"]) {
      media.addEventListener(event, () => report(event));
    }
    if (!\(video)) media.addEventListener("timeupdate", () => report("timeupdate"));
    media.addEventListener("ended", () => { media.currentTime = 0; report("pause"); });
    media.play().catch(failed);
    """
  }

  private final class Events: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    var report: ((Event) -> Void)?

    func userContentController(
      _ userContentController: WKUserContentController,
      didReceive message: WKScriptMessage
    ) {
      guard let body = message.body as? [String: Any] else { return }
      switch body["event"] as? String {
      case "playing": report?(.playing)
      case "pause": report?(.paused)
      case "error": report?(.failed)
      case "timeupdate":
        if let position = body["position"] as? Double, position.isFinite {
          report?(.progress(position, body["duration"] as? Double))
        }
      default: break
      }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
      report?(.failed)
    }

    func webView(
      _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
      withError error: Error
    ) {
      report?(.failed)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { report?(.failed) }
  }
}
