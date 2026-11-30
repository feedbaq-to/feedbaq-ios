#if canImport(UIKit) && canImport(WebKit) && !os(watchOS) && !os(tvOS)
import UIKit
import WebKit

/// The device side: sheets over the app's top screen, links in the browser, the app's page in Settings.
@MainActor
final class UIKitPlatform: StudyPlatform {
    func present(_ session: StudySession, core: StudyCore) -> StudySheet? {
        guard let top = Self.topViewController() else { return nil }
        let sheet = StudyViewController(session: session, core: core)
        // Shown on the next turn of the main loop, once the core has the study as open.
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                // A sheet still sliding away cannot present: wait for it.
                let coordinator = top.presentedViewController?.transitionCoordinator ?? top.transitionCoordinator
                if let coordinator {
                    coordinator.animate(alongsideTransition: nil) { _ in
                        MainActor.assumeIsolated { Self.show(sheet, over: top, core: core) }
                    }
                } else {
                    Self.show(sheet, over: top, core: core)
                }
            }
        }
        return sheet
    }

    private static func show(_ sheet: StudyViewController, over fallback: UIViewController, core: StudyCore) {
        guard core.session === sheet.session, core.isOpen else { return }
        let presenter = topViewController() ?? fallback
        presenter.present(sheet, animated: true)
        // UIKit refuses some presentations with only a log line. Then the study is not open.
        if sheet.presentingViewController == nil {
            warn("open() could not show the study over \(type(of: presenter)). Call it when no other screen is opening or closing.")
            sheet.dismiss()
        }
    }

    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first { $0.activationState == .foregroundInactive } ?? scenes.first
        let windows = scene?.windows.filter { !$0.isHidden && $0.windowLevel == .normal } ?? []
        var top = (windows.first { $0.isKeyWindow } ?? windows.first)?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    func openURL(_ url: URL) {
        UIApplication.shared.open(url) { opened in
            if !opened { warn("Could not open \(url.absoluteString).") }
        }
    }

    func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url)
    }

    var windowSize: (width: Int, height: Int)? {
        guard let window = UIKitPlatform.topViewController()?.view.window else { return nil }
        return (Int(window.bounds.width.rounded()), Int(window.bounds.height.rounded()))
    }

    var isDebugBuild: Bool {
        #if DEBUG || targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }
}

/// Passes the page's messages on without keeping the sheet alive: WebKit holds its handlers strongly.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: StudyViewController?
    init(_ target: StudyViewController) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated { target?.received(message) }
    }
}

/// The sheet: the study page, a spinner until it shows, and a way out when it cannot load.
@MainActor
final class StudyViewController: UIViewController, StudySheet, WKNavigationDelegate, WKUIDelegate, UIAdaptivePresentationControllerDelegate {
    static let handlerName = "feedbaq"
    static let failedCopy = "The feedback form could not load here. You can open it in your browser instead."

    let session: StudySession
    private let core: StudyCore
    private var webView: WKWebView?
    private let cover = UIView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let failure = UIStackView()
    private var gone = false

    init(session: StudySession, core: StudyCore) {
        self.session = session
        self.core = core
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        // The study page is light; the sheet around it matches.
        overrideUserInterfaceStyle = .light
        presentationController?.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .white

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = .default()
        config.userContentController.add(WeakMessageHandler(self), name: Self.handlerName)

        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = false
        web.allowsLinkPreview = false
        web.isOpaque = false
        web.backgroundColor = .white
        web.scrollView.backgroundColor = .white
        web.scrollView.bounces = false
        if #available(iOS 16.4, *) { web.isInspectable = core.platform.isDebugBuild }
        web.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(web)
        webView = web

        cover.backgroundColor = .white
        cover.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(cover)

        spinner.color = UIColor(white: 0.106, alpha: 1)
        spinner.accessibilityLabel = "Loading"
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.startAnimating()
        cover.addSubview(spinner)

        buildFailure()
        cover.addSubview(failure)

        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: view.topAnchor),
            web.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            web.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            cover.topAnchor.constraint(equalTo: view.topAnchor),
            cover.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            cover.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            cover.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            spinner.centerXAnchor.constraint(equalTo: cover.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: cover.centerYAnchor),
            failure.centerXAnchor.constraint(equalTo: cover.centerXAnchor),
            failure.centerYAnchor.constraint(equalTo: cover.centerYAnchor),
            failure.widthAnchor.constraint(lessThanOrEqualToConstant: 300),
            failure.leadingAnchor.constraint(greaterThanOrEqualTo: cover.leadingAnchor, constant: 24),
            failure.trailingAnchor.constraint(lessThanOrEqualTo: cover.trailingAnchor, constant: -24),
        ])

        refresh()
        web.load(URLRequest(url: session.url))
    }

    private func buildFailure() {
        failure.axis = .vertical
        failure.alignment = .center
        failure.spacing = 14
        failure.translatesAutoresizingMaskIntoConstraints = false

        let label = UILabel()
        label.text = Self.failedCopy
        label.numberOfLines = 0
        label.textAlignment = .center
        label.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .medium))
        label.adjustsFontForContentSizeCategory = true
        label.textColor = UIColor(red: 0.29, green: 0.29, blue: 0.282, alpha: 1)

        let open = button("Open in browser", filled: true) { [weak self] in self?.core.openInBrowser() }
        let close = button("Close", filled: false) { [weak self] in self?.core.close() }
        failure.addArrangedSubview(label)
        failure.addArrangedSubview(open)
        failure.setCustomSpacing(4, after: open)
        failure.addArrangedSubview(close)
    }

    private func button(_ title: String, filled: Bool, action: @escaping () -> Void) -> UIButton {
        var config = filled ? UIButton.Configuration.filled() : UIButton.Configuration.plain()
        config.cornerStyle = .fixed
        config.background.cornerRadius = 12
        config.baseBackgroundColor = UIColor(white: 0.106, alpha: 1)
        config.baseForegroundColor = filled ? .white : UIColor(red: 0.29, green: 0.29, blue: 0.282, alpha: 1)
        config.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 18, bottom: 12, trailing: 18)
        config.attributedTitle = AttributedString(title, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 15, weight: .semibold)]))
        return UIButton(configuration: config, primaryAction: UIAction { _ in action() })
    }

    // MARK: - StudySheet

    func send(_ json: String) {
        webView?.callAsyncJavaScript(
            "if (window.feedbaqHost) window.feedbaqHost(message);",
            arguments: ["message": json], in: nil, in: .page, completionHandler: nil
        )
    }

    func refresh() {
        guard isViewLoaded else { return }
        cover.isHidden = session.shown
        spinner.isHidden = session.failed
        failure.isHidden = !session.failed
        if session.failed { UIAccessibility.post(notification: .screenChanged, argument: failure) }
    }

    func dismiss() {
        guard let presenter = presentingViewController, !isBeingDismissed else {
            // Never shown, or already on its way out.
            if presentingViewController == nil { tearDown() }
            return
        }
        // Dismissing from the presenter also takes anything the page put over the sheet, such as a file picker.
        presenter.dismiss(animated: true)
    }

    // MARK: - Lifecycle

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil { tearDown() }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        // Swiped down: the same as closing.
        core.close()
        tearDown()
    }

    private func tearDown() {
        guard !gone else { return }
        gone = true
        webView?.stopLoading()
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: Self.handlerName)
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        core.sheetGone(session)
    }

    // MARK: - The page

    fileprivate func received(_ message: WKScriptMessage) {
        let origin = message.frameInfo.securityOrigin
        guard !gone, message.frameInfo.isMainFrame, core.isOwn(scheme: origin.protocol, host: origin.host, port: origin.port) else { return }
        core.receive(message.body, from: session)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        let url = navigationAction.request.url
        if core.allows(url) { return decisionHandler(.allow) }
        // A frame inside the study, such as a video, loads where it likes.
        if let frame = navigationAction.targetFrame, !frame.isMainFrame { return decisionHandler(.allow) }
        // A link out opens in the browser.
        if let url, let scheme = url.scheme?.lowercased(), ["http", "https", "mailto", "tel"].contains(scheme) {
            core.platform.openURL(url)
        }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    private func failed(_ error: Error) {
        let error = error as NSError
        // A load the sheet itself stopped, such as a link that opened in the browser.
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
        if error.domain == WKError.errorDomain && error.code == 102 { return }
        warn("\(session.key) could not load: \(error.localizedDescription) Check that the device can reach \(core.origin).")
        core.loadFailed(session)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // iOS ended the page to free memory. It loads again, and a response in progress resumes.
        session.ready = false
        webView.reload()
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void) {
        guard frame.isMainFrame, core.isOwn(scheme: origin.protocol, host: origin.host, port: origin.port) else { return decisionHandler(.deny) }
        let needed: [String]
        switch type {
        case .camera: needed = ["NSCameraUsageDescription"]
        case .microphone: needed = ["NSMicrophoneUsageDescription"]
        case .cameraAndMicrophone: needed = ["NSCameraUsageDescription", "NSMicrophoneUsageDescription"]
        @unknown default: needed = ["NSCameraUsageDescription", "NSMicrophoneUsageDescription"]
        }
        let missing = needed.filter { (Bundle.main.object(forInfoDictionaryKey: $0) as? String)?.isEmpty ?? true }
        if !missing.isEmpty {
            warn("Add \(missing.joined(separator: " and ")) to the app's Info.plist, so people can answer by voice and on video.")
            return decisionHandler(.deny)
        }
        // The page asked: iOS still asks the person once, with the app's own words from Info.plist.
        decisionHandler(.grant)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // A link that asks for a new window opens in the browser.
        if let url = navigationAction.request.url, let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
            core.platform.openURL(url)
        }
        return nil
    }
}
#endif
