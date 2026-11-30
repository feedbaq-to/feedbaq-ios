import Foundation

/// Feedbaq in your app. Set it up once when the app starts, then open studies where they fit:
///
///     Feedbaq.configure(workspace: "your-workspace-id")
///     Feedbaq.identify(["email": user.email, "plan": user.plan])
///     Feedbaq.open("https://feedbaq.to/acme/feedback", trigger: "settings")
///     Feedbaq.track("signup_done")
///     Feedbaq.on(.completed) { event in print(event.responseId ?? "") }
///
/// Every call is safe from any thread. The work happens on the main thread, in the order of the calls.
public enum Feedbaq {
    public static let sdkVersion = "1.0.0"

    /// What the SDK tells you about.
    public enum Event: String, CaseIterable, Sendable {
        case open, ready, started, completed, close
    }

    public struct EventInfo: Sendable, Equatable {
        /// The study, as "workspace/study".
        public let study: String
        /// Set on started and completed.
        public let responseId: String?
    }

    /// Sets Feedbaq up for your workspace. Call it once, when the app starts.
    /// - Parameters:
    ///   - workspace: The workspace ID from Settings → Connect product.
    ///   - app: The app's name, bundle ID or version, where the SDK reads them wrong from Info.plist.
    ///   - origin: Feedbaq's address. Only for testing against another copy of Feedbaq.
    ///   - test: Test mode for studies that open by themselves: a card shows each time its event comes,
    ///     whoever saw it before, and the log says why a study opens or not. Try it in debug builds.
    public static func configure(workspace: String, app: AppInfo? = nil, origin: String? = nil, test: Bool = false) {
        onMain { $0.configure(workspace: workspace, origin: origin, app: app, test: test) }
    }

    /// Something happened in the app, such as "signup_done". A study set to open after it, under Open
    /// automatically in Feedbaq, shows a small card; Start opens the study. Properties go with the response.
    public static func track(_ event: String, properties: [String: Any?] = [:]) {
        let box = Box(properties)
        onMain { $0.track(event, properties: box.value) }
    }

    /// Who is signed in: email, name, id, plan, company or any attribute you track. Later calls add to earlier ones.
    /// Values can be strings, numbers, booleans or nil, and `user`, `flags` and `traits` can hold one level more.
    public static func identify(_ attributes: [String: Any?]) {
        let box = Box(attributes)
        onMain { $0.identify(box.value, isIdentify: true) }
    }

    /// More attributes, such as a feature flag, or `replayUrl` from your session replay tool.
    public static func setContext(_ attributes: [String: Any?]) {
        let box = Box(attributes)
        onMain { $0.identify(box.value, isIdentify: false) }
    }

    /// The screen the person is on, such as "Checkout". Stored with the response.
    public static func setScreen(_ name: String?) {
        onMain { $0.setScreen(name) }
    }

    /// Opens a study in a sheet over the app.
    /// - Parameters:
    ///   - study: The study's link from its Share dialog, the panel link too.
    ///   - trigger: A name for what opened the study, such as "settings-feedback". Stored with the response.
    ///   - once: Do not open again for this person once they have completed this study.
    ///   - context: Extra attributes for this opening only.
    public static func open(_ study: String, trigger: String? = nil, once: Bool = false, context: [String: Any?] = [:]) {
        let box = Box(context)
        onMain { $0.open(study, trigger: trigger, once: once, context: box.value) }
    }

    /// Closes the sheet. A response in the middle is given up, as when the person closes it.
    public static func close() {
        onMain { $0.close() }
    }

    /// The person signed out: forget them, and close a study they had open.
    public static func reset() {
        onMain { $0.reset() }
    }

    /// Calls you back, on the main thread, when the event happens. Keep the subscription to stop later.
    @discardableResult
    public static func on(_ event: Event, _ handler: @escaping @MainActor (EventInfo) -> Void) -> Subscription {
        let subscription = Subscription()
        let box = Box(handler)
        onMain { core in
            let token = core.on(event) { info in box.value(info) }
            subscription.attach { core.off(token) }
        }
        return subscription
    }

    /// Stops the callback it came from.
    public final class Subscription: @unchecked Sendable {
        private let lock = NSLock()
        private var stop: (@MainActor () -> Void)?
        private var cancelled = false

        @MainActor fileprivate func attach(_ stop: @escaping @MainActor () -> Void) {
            lock.lock()
            let alreadyCancelled = cancelled
            if !alreadyCancelled { self.stop = stop }
            lock.unlock()
            if alreadyCancelled { stop() }
        }

        public func cancel() {
            lock.lock()
            cancelled = true
            let stop = self.stop
            self.stop = nil
            lock.unlock()
            if let stop { onMainActor(stop) }
        }
    }

    // MARK: - Internals

    @MainActor static let core = StudyCore(platform: makePlatform())

    @MainActor private static func makePlatform() -> StudyPlatform {
        #if canImport(UIKit) && canImport(WebKit) && !os(watchOS) && !os(tvOS)
        return UIKitPlatform()
        #else
        return NoPlatform()
        #endif
    }

    private static func onMain(_ work: @escaping @MainActor (StudyCore) -> Void) {
        let box = Box(work)
        onMainActor { box.value(core) }
    }
}

/// Runs work on the main thread: now when the caller is on it, else next, in call order.
func onMainActor(_ work: @escaping @MainActor () -> Void) {
    let box = Box(work)
    if Thread.isMainThread {
        MainActor.assumeIsolated { box.value() }
    } else {
        DispatchQueue.main.async { MainActor.assumeIsolated { box.value() } }
    }
}

/// Carries a value to the main thread. Every value in it is read only there.
struct Box<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// Where there is no screen: open() warns and shows nothing.
@MainActor
final class NoPlatform: StudyPlatform {
    func present(_ session: StudySession, core: StudyCore) -> StudySheet? { nil }
    func openURL(_ url: URL) {}
    func openSettings() {}
    var windowSize: (width: Int, height: Int)? { nil }
    var isDebugBuild: Bool { true }
}
