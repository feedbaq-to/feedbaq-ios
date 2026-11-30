import Foundation
import os

/// One opening of a study: the page in the sheet, from the moment the app opens it until the sheet has gone.
@MainActor
final class StudySession {
    let ref: StudyProtocol.StudyRef
    let id: String
    let url: URL
    let trigger: String?
    let once: Bool
    let extra: [String: Any]
    let openedAt: String
    var ready = false
    var shown = false
    var started = false
    var completed = false
    /// The page could not load, or did not say it was ready in time.
    var failed = false

    var key: String { ref.key }

    init(ref: StudyProtocol.StudyRef, id: String, url: URL, trigger: String?, once: Bool, extra: [String: Any], openedAt: String) {
        self.ref = ref
        self.id = id
        self.url = url
        self.trigger = trigger
        self.once = once
        self.extra = extra
        self.openedAt = openedAt
    }
}

/// The sheet as the core sees it.
@MainActor
protocol StudySheet: AnyObject {
    /// Passes a message to the study page, as JSON text.
    func send(_ json: String)
    /// The session's shown or failed state changed.
    func refresh()
    func dismiss()
}

/// What the core needs from the device. UIKit in an app; a stand-in in tests.
@MainActor
protocol StudyPlatform: AnyObject {
    /// Shows a sheet with the session's page. Nil when there is no screen to show it on.
    func present(_ session: StudySession, core: StudyCore) -> StudySheet?
    func openURL(_ url: URL)
    func openSettings()
    var windowSize: (width: Int, height: Int)? { get }
    var isDebugBuild: Bool { get }
    /// Shows the card that asks first, over the app. Nil when there is no screen. Has a default that shows none.
    func presentCard(_ card: StudyCardInfo, core: StudyCore) -> StudyCardView?
}

/// Somewhere to keep `once` and the connection report across launches.
protocol StudyStorage: AnyObject {
    func string(forKey key: String) -> String?
    func set(_ value: String, forKey key: String)
}

final class DefaultsStorage: StudyStorage {
    private let defaults: UserDefaults
    init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }
    func string(forKey key: String) -> String? { defaults.string(forKey: key) }
    func set(_ value: String, forKey key: String) { defaults.set(value, forKey: key) }
}

/// Sends the connection report. A stand-in in tests.
protocol SeenTransport: AnyObject {
    /// Posts the body, and says whether Feedbaq took it.
    func post(_ url: URL, body: Data, done: @escaping @Sendable (Int?) -> Void)
}

final class URLSessionTransport: SeenTransport {
    func post(_ url: URL, body: Data, done: @escaping @Sendable (Int?) -> Void) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        request.timeoutInterval = 20
        URLSession.shared.dataTask(with: request) { _, response, _ in
            done((response as? HTTPURLResponse)?.statusCode)
        }.resume()
    }
}

let log = Logger(subsystem: "to.feedbaq.sdk", category: "Feedbaq")

func warn(_ message: String) {
    log.warning("[feedbaq] \(message, privacy: .public)")
}

/// Everything the SDK does, on the main thread. `Feedbaq` is its public face.
@MainActor
final class StudyCore {
    static let defaultOrigin = "https://feedbaq.to"
    static let readyTimeout: TimeInterval = 15
    static let seenEvery: TimeInterval = 60 * 60
    static let seenDelay: TimeInterval = 1.5

    private(set) var workspace: String?
    private(set) var origin = StudyCore.defaultOrigin
    private var originParts: (scheme: String, host: String, port: Int?)?
    private var appInfo = AppInfo()
    private var facts: AppFacts?

    private var attributes: [String: Any] = [:]
    private var names = Set<String>()
    private var screen: String?
    private var replay: [String: String]?
    /// Studies whose last response was given up by closing, so the next opening starts again.
    private var abandoned = Set<String>()
    private var listeners: [Feedbaq.Event: [UUID: (Feedbaq.EventInfo) -> Void]] = [:]

    private(set) var session: StudySession?
    private(set) var isOpen = false
    private var sheet: StudySheet?
    private var readyTimer: DispatchWorkItem?
    private var seenTimer: DispatchWorkItem?
    private var lastSeen: (at: Date, names: [String])?

    // Studies that open by themselves (Triggers.swift)
    private var test = false
    private var triggerSettings: (at: Date, settings: Triggers.Settings)?
    private var waitingForSettings: [(Triggers.Settings) -> Void] = []
    private var cardTimer: DispatchWorkItem?
    private var cardView: StudyCardView?
    private var eventsSent: [String: Date] = [:]
    /// Bumped by reset and a new workspace: work begun for one person never ends for another.
    private var generation = 0
    /// The study a card's Start opened, so its finished response counts for the card.
    private var startedFromCard: String?
    /// Events whose study checks details the app had not sent yet.
    private var waiting: [(name: String, context: [String: Any], until: Date)] = []
    /// The card on screen, and what Start opens.
    private(set) var card: (info: StudyCardInfo, trigger: String, context: [String: Any])?

    let platform: StudyPlatform
    let storage: StudyStorage
    let transport: SeenTransport
    let settingsSource: SettingsSource
    let now: () -> Date
    private let readFacts: (AppInfo) -> AppFacts

    init(
        platform: StudyPlatform, storage: StudyStorage = DefaultsStorage(), transport: SeenTransport = URLSessionTransport(),
        now: @escaping () -> Date = Date.init, facts: ((AppInfo) -> AppFacts)? = nil, settings: SettingsSource = URLSessionSettings()
    ) {
        self.platform = platform
        self.storage = storage
        self.transport = transport
        self.settingsSource = settings
        self.now = now
        self.readFacts = facts ?? { AppFacts.read($0) }
    }

    // MARK: - Setup

    func configure(workspace: String, origin: String?, app: AppInfo?, test: Bool = false) {
        self.test = test
        if !Self.isWorkspaceId(workspace) {
            warn("workspace is not a workspace ID, so Feedbaq cannot see this app. Copy it again from Settings → Connect product.")
        }
        let first = self.workspace != workspace
        self.workspace = workspace
        var base = (origin ?? Self.defaultOrigin).trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if let url = URL(string: base), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", let host = url.host?.lowercased() {
            self.origin = base
            originParts = (scheme, host, url.port)
        } else {
            warn("origin \(base) is not an address such as https://feedbaq.to, so the SDK uses \(Self.defaultOrigin).")
            self.origin = Self.defaultOrigin
            originParts = ("https", "feedbaq.to", nil)
        }
        appInfo = app ?? AppInfo()
        facts = nil
        if first {
            lastSeen = nil
            triggerSettings = nil
            // Whoever waited for the last workspace's settings is stale; the next event asks anew.
            waitingForSettings = []
            waiting.removeAll()
            generation += 1
            clearCard()
            reportSeen()
        }
    }

    var app: AppFacts {
        if let facts { return facts }
        let read = readFacts(appInfo)
        facts = read
        return read
    }

    static func isWorkspaceId(_ value: String) -> Bool {
        value.range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: - Commands

    func identify(_ input: [String: Any?], isIdentify: Bool) {
        if input.keys.contains("replayUrl") {
            let raw = input["replayUrl"] ?? nil
            replay = (raw as? String).flatMap(StudyProtocol.replay)
            if raw != nil && replay == nil { warn("replayUrl must be a web address, such as a session link from your replay tool.") }
        }
        attributes = Attributes.merge(attributes, Attributes.clean(input))
        // A trait passed at the top and later in `traits`, or the other way round: the newest wins, as on the web.
        if var traits = attributes["traits"] as? [String: Any] {
            let reserved: Set<String> = ["id", "email", "name", "account", "plan", "release", "environment", "trigger", "user", "flags", "traits", "replayUrl"]
            for key in input.keys where !reserved.contains(key) { traits[key] = nil }
            for key in ((input["traits"] ?? nil) as? [String: Any?] ?? [:]).keys where !reserved.contains(key) { attributes[key] = nil }
            attributes["traits"] = traits
        }
        names.formUnion(Attributes.names(input))
        let current = now()
        waiting.removeAll { $0.until <= current }
        for entry in waiting { consider(entry.name, context: entry.context) }
        sendContext("context")
        reportSeen()
    }

    func setScreen(_ name: String?) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        screen = trimmed.isEmpty ? nil : String(trimmed.prefix(200))
        sendContext("context")
    }

    func reset() {
        generation += 1
        waiting.removeAll()
        clearCard()
        attributes = [:]
        names.removeAll()
        replay = nil
        abandoned.removeAll()
        // A sheet may hold the last person's answers.
        close()
    }

    func open(_ study: String, trigger: String?, once: Bool, context: [String: Any?]) {
        guard workspace != nil else {
            return warn("open() needs Feedbaq.configure(workspace:) first, when the app starts.")
        }
        guard let ref = StudyProtocol.parseStudy(study) else {
            return warn("open() needs a study link from its Share dialog, such as \"\(origin)/acme/feedback\". It got \"\(study)\".")
        }
        // A card waiting over the app goes once any study opens; Start takes its own card away first.
        clearCard()
        if once && storage.string(forKey: doneKey(ref.key)) == "1" { return }
        if isOpen {
            if session?.key == ref.key { return }
            close()
        }
        // Each opening gets a fresh page: the sheet's web view goes when the sheet closes.
        let id = StudyProtocol.randomId()
        let fresh = abandoned.remove(ref.key) != nil
        guard let url = StudyProtocol.embedURL(origin: origin, ref: ref, id: id, appName: app.name, person: personKey, fresh: fresh) else {
            return warn("Could not make an address for \(ref.key).")
        }
        let session = StudySession(
            ref: ref, id: id, url: url, trigger: trigger.flatMap { $0.isEmpty ? nil : String($0.prefix(100)) }, once: once,
            extra: Attributes.clean(context), openedAt: Self.timestamp(now())
        )
        if let previous = self.session, previous !== session { forget(previous) }
        self.session = session
        guard let sheet = platform.present(session, core: self) else {
            self.session = nil
            return warn("open() found no screen to show the study on. Call it once the app's first screen is showing.")
        }
        self.sheet = sheet
        isOpen = true
        startReadyTimer(for: session)
        emit(.open, Feedbaq.EventInfo(study: ref.key, responseId: nil))
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        let s = session
        // Closing in the middle of a response gives it up: the next opening starts from the first screen.
        if let s, s.started && !s.completed { abandoned.insert(s.key) }
        post(["type": "visibility", "open": false])
        emit(.close, Feedbaq.EventInfo(study: s?.key ?? "", responseId: nil))
        sheet?.dismiss()
    }

    /// The sheet has gone: its page goes with it. Only that page: a new opening may have started since.
    func sheetGone(_ gone: StudySession) {
        guard session === gone else { return }
        if isOpen { close() }
        forget(gone)
        session = nil
        sheet = nil
    }

    private func forget(_ s: StudySession) {
        if session === s {
            readyTimer?.cancel()
            readyTimer = nil
        }
    }

    func on(_ event: Feedbaq.Event, _ handler: @escaping (Feedbaq.EventInfo) -> Void) -> UUID {
        let token = UUID()
        listeners[event, default: [:]][token] = handler
        return token
    }

    func off(_ token: UUID) {
        for event in listeners.keys { listeners[event]?[token] = nil }
    }

    /// The study as its own page in the phone's browser, with what the app knows, for when the sheet cannot load it.
    func openInBrowser() {
        guard let s = session else { return }
        let context = hostContext(s)
        let handover: [String: Any] = [
            "page": context["page"] ?? NSNull(),
            "replays": context["replays"] ?? [],
            "openedAt": s.openedAt,
            "attributes": attributesFor(s),
        ]
        guard let url = StudyProtocol.studyPageURL(origin: origin, ref: s.ref, handover: handover) else { return }
        close()
        platform.openURL(url)
    }

    // MARK: - Studies that open by themselves (docs/plans/study-triggers.md)

    /// Something happened in the app, such as "signup_done". A study set to open after it shows its card.
    func track(_ input: String, properties: [String: Any?]) {
        guard let name = Triggers.eventName(input) else {
            return warn("track needs an event name of letters, digits, spaces, _ . : / or -, up to 60 characters, such as Feedbaq.track(\"signup_done\").")
        }
        guard workspace != nil else { return warn("track needs Feedbaq.configure(workspace:) first, when the app starts.") }
        reportEvent(name)
        consider(name, context: Attributes.clean(properties))
    }

    /// Decides on one event. Runs again from identify when the event waited for the person's details.
    private func consider(_ name: String, context: [String: Any]) {
        let generation = self.generation
        loadTriggers { [weak self] settings in
            guard let self, generation == self.generation else { return }
            let studies = Triggers.matching(settings, event: name)
            guard !studies.isEmpty else { return self.say("\"\(name)\" happened. No study opens after it.") }
            guard self.card == nil, self.cardTimer == nil, !self.isOpen else { return self.say("A study or its card is already showing, so no card now.") }
            guard let trigger = self.firstAllowed(studies, settings: settings, quiet: false) else {
                // The app may not have said who this is yet: the event waits a while for identify.
                let missing = studies.contains { $0.audience.contains { Triggers.value(self.attributes, $0.name) == nil } }
                if missing, !self.waiting.contains(where: { $0.name == name }) {
                    self.waiting.append((name, context, self.now().addingTimeInterval(Triggers.identityWait)))
                }
                return
            }
            self.waiting.removeAll { $0.name == name }
            self.say(trigger.delay > 0 ? "\(trigger.study): opens in \(Int(trigger.delay)) seconds." : "\(trigger.study): opened.")
            let timer = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.showCard(trigger, event: name, context: context, settings: settings, generation: generation) }
            }
            self.cardTimer = timer
            DispatchQueue.main.asyncAfter(deadline: .now() + trigger.delay, execute: timer)
        }
    }

    /// The first study that may show to this person now. Says why each other one stays shut.
    private func firstAllowed(_ studies: [Triggers.Live], settings: Triggers.Settings, quiet: Bool) -> Triggers.Live? {
        let memory = Triggers.Memory(json: storage.string(forKey: memoryKey))
        let person = personForTriggers
        let nowMs = now().timeIntervalSince1970 * 1000
        for trigger in studies {
            guard let skip = Triggers.skip(trigger, person: person, attributes: attributes, workspace: workspace ?? "", seen: memory.seen["\(person)|\(trigger.study)"] ?? Triggers.Seen(), now: nowMs, test: test) else { return trigger }
            if !quiet { say("\(trigger.study): not opened, \(Triggers.reason(skip)).") }
        }
        return nil
    }

    /// Start on the card: the study opens in the sheet.
    func startCard() {
        guard let card else { return }
        clearCard()
        startedFromCard = card.info.study
        count(card.info.study, "started")
        open(card.info.study, trigger: card.trigger, once: false, context: card.context)
    }

    /// Not now, or the card's close button.
    func dismissCard() {
        guard let card else { return }
        say("\(card.info.study): closed without starting.")
        clearCard()
    }

    private func clearCard() {
        cardTimer?.cancel()
        cardTimer = nil
        card = nil
        let view = cardView
        cardView = nil
        view?.dismiss()
    }

    private func showCard(_ trigger: Triggers.Live, event: String, context: [String: Any], settings: Triggers.Settings, generation: Int) {
        cardTimer = nil
        guard generation == self.generation, card == nil, !isOpen else { return }
        // The person may have changed during the delay: they must still be in the audience, and not have seen it.
        guard firstAllowed([trigger], settings: settings, quiet: true) != nil else { return say("\(trigger.study): not opened, this person changed during its delay.") }
        let info = StudyCardInfo(study: trigger.study, title: trigger.title, text: trigger.text, accent: trigger.accent, accentInk: trigger.accentInk)
        guard let view = platform.presentCard(info, core: self) else { return }
        remember(trigger.study) { $0.shownAt = self.now().timeIntervalSince1970 * 1000 }
        card = (info, event, context)
        cardView = view
        count(trigger.study, "shown")
    }

    /// How often a card showed, was started and was answered, for the setup page. Test mode counts nothing.
    private func count(_ study: String, _ kind: String) {
        guard !test, let workspace, let url = URL(string: "\(origin)/api/embed/auto-open"),
              let data = try? JSONSerialization.data(withJSONObject: ["workspace": workspace, "study": study, "kind": kind]) else { return }
        transport.post(url, body: data) { _ in }
    }

    private func say(_ message: String) {
        if test { log.info("[feedbaq] \(message, privacy: .public)") }
    }

    private var memoryKey: String { "feedbaq:auto:\(workspace ?? "")" }

    private func remember(_ study: String, _ change: (inout Triggers.Seen) -> Void) {
        var memory = Triggers.Memory(json: storage.string(forKey: memoryKey))
        let nowMs = now().timeIntervalSince1970 * 1000
        let key = "\(personForTriggers)|\(study)"
        var state = memory.seen[key] ?? Triggers.Seen()
        change(&state)
        memory.seen[key] = state
        memory.seen = memory.seen.filter { _, value in value.shownAt.map { nowMs - $0 <= Triggers.forgetAfter * 1000 } ?? true }
        if let json = memory.json { storage.set(json, forKey: memoryKey) }
    }

    /// Who "once" counts for: the signed-in person, or this install until someone signs in.
    private var personForTriggers: String {
        if let personKey { return "p:\(personKey)" }
        if let anon = storage.string(forKey: "feedbaq:anon"), anon.range(of: "^[0-9a-f]{16}$", options: .regularExpression) != nil { return "a:\(anon)" }
        let anon = String(StudyProtocol.randomId().prefix(16))
        storage.set(anon, forKey: "feedbaq:anon")
        return "a:\(anon)"
    }

    private func loadTriggers(_ done: @escaping (Triggers.Settings) -> Void) {
        if let cached = triggerSettings, !test, now().timeIntervalSince(cached.at) < Triggers.settingsTTL { return done(cached.settings) }
        waitingForSettings.append(done)
        guard waitingForSettings.count == 1 else { return }
        guard let workspace, let url = URL(string: "\(origin)/api/embed/studies?workspace=\(workspace)") else { return finishLoading(Triggers.Settings(), keep: false) }
        settingsSource.get(url) { data in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // Another workspace was set up while this was on its way: its answer is not this one's.
                    guard workspace == self.workspace else { return }
                    self.finishLoading(Triggers.settings(from: data), keep: data != nil)
                }
            }
        }
    }

    private func finishLoading(_ settings: Triggers.Settings, keep: Bool) {
        // Offline: nothing opens now, and the next event asks again.
        if keep { triggerSettings = (now(), settings) }
        if keep && settings.studies.isEmpty { say("No live study opens by itself in this app. Turn on Open automatically for a live study, with an event, and check that the workspace has a plan.") }
        let waiting = waitingForSettings
        waitingForSettings = []
        for done in waiting { done(settings) }
    }

    /// Event names go to Feedbaq once an hour each, so the setup page lists them. Never the properties.
    private func reportEvent(_ name: String) {
        guard let workspace, Self.isWorkspaceId(workspace) else { return }
        if let sent = eventsSent[name], now().timeIntervalSince(sent) < Triggers.eventReportEvery { return }
        eventsSent[name] = now()
        let facts = app
        guard facts.platform == "iOS" else { return }
        var appId = facts.id ?? ""
        if appId.range(of: "^[A-Za-z0-9._-]{1,155}$", options: .regularExpression) == nil { appId = "app" }
        let body: [String: Any] = ["workspace": workspace, "events": [name], "app": ["platform": "ios", "id": appId, "debug": platform.isDebugBuild]]
        guard let data = try? JSONSerialization.data(withJSONObject: body), let url = URL(string: "\(origin)/api/embed/seen") else { return }
        transport.post(url, body: data) { status in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if status == nil { self.eventsSent[name] = nil }
                }
            }
        }
    }

    // MARK: - The page

    private var personKey: String? {
        let user = attributes["user"] as? [String: Any]
        for value in [user?["id"], attributes["id"], user?["email"], attributes["email"]] {
            if let text = value as? String, !text.isEmpty { return text }
            if let number = value as? NSNumber, !(number is Bool) { return number.stringValue }
            if let number = value as? Int { return String(number) }
        }
        return nil
    }

    private func startReadyTimer(for s: StudySession) {
        readyTimer?.cancel()
        // A page that never says it is ready fires no error, so only its own message counts.
        let timer = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.session === s, !s.ready else { return }
                warn("\(s.key) did not load in \(Int(Self.readyTimeout)) seconds. Check that the device can reach \(self.origin).")
                self.loadFailed(s)
            }
        }
        readyTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.readyTimeout, execute: timer)
    }

    func loadFailed(_ s: StudySession) {
        guard session === s, !s.ready, !s.failed else { return }
        s.failed = true
        sheet?.refresh()
    }

    /// May the web view go to this address? Only Feedbaq's own pages load in the sheet.
    func allows(_ url: URL?) -> Bool {
        guard let url else { return false }
        if url.absoluteString == "about:blank" { return true }
        return isOwn(scheme: url.scheme, host: url.host, port: url.port)
    }

    /// Whether a page's origin is Feedbaq's own. `port` is nil or 0 for the scheme's own port.
    func isOwn(scheme: String?, host: String?, port: Int?) -> Bool {
        guard let parts = originParts, scheme?.lowercased() == parts.scheme, host?.lowercased() == parts.host else { return false }
        let normal = { (value: Int?) -> Int? in value == 0 ? nil : value }
        let standard = parts.scheme == "https" ? 443 : 80
        return (normal(port) ?? standard) == (parts.port ?? standard)
    }

    /// A message from the study page, from its main frame on Feedbaq's origin.
    func receive(_ body: Any, from s: StudySession) {
        guard session === s, let message = StudyProtocol.read(body, id: s.id) else { return }
        switch message {
        case .ready:
            let first = !s.ready
            s.ready = true
            s.failed = false
            readyTimer?.cancel()
            sendContext("init")
            post(["type": "visibility", "open": isOpen])
            if first { emit(.ready, Feedbaq.EventInfo(study: s.key, responseId: nil)) }
            sheet?.refresh()
        case .shown:
            guard !s.shown else { break }
            s.shown = true
            sheet?.refresh()
        case .started(let responseId):
            s.started = true
            emit(.started, Feedbaq.EventInfo(study: s.key, responseId: responseId))
        case .resumed:
            s.started = true
        case .completed(let responseId):
            s.completed = true
            if s.once { storage.set("1", forKey: doneKey(s.key)) }
            remember(s.key) { $0.answered = true }
            if startedFromCard == s.key { count(s.key, "completed") }
            startedFromCard = nil
            emit(.completed, Feedbaq.EventInfo(study: s.key, responseId: responseId))
        case .status(let kind):
            warn(kind.help(s.key))
        case .close:
            close()
        case .settings:
            platform.openSettings()
        case .layout:
            // Screen recording, which phones do not offer.
            break
        }
    }

    private func attributesFor(_ s: StudySession) -> [String: Any] {
        Attributes.merge(Attributes.merge(attributes, s.extra), s.trigger.map { ["trigger": $0] } ?? [:])
    }

    func hostContext(_ s: StudySession) -> [String: Any] {
        let window: Any = platform.windowSize.map { ["width": $0.width, "height": $0.height] } ?? NSNull()
        var context: [String: Any] = [
            "page": ["url": NSNull(), "title": screen ?? NSNull(), "referrer": NSNull(), "window": window] as [String: Any],
            "replays": replay.map { [$0] } ?? [],
            "openedAt": s.openedAt,
            "app": app.json,
        ]
        if let link = s.ref.link { context["link"] = link }
        return context
    }

    private func sendContext(_ type: String) {
        guard let s = session, s.ready else { return }
        post(["type": type, "context": hostContext(s), "attributes": attributesFor(s)])
    }

    private func post(_ message: [String: Any]) {
        guard let s = session, s.ready, let sheet, let json = StudyProtocol.envelope(id: s.id, message) else { return }
        sheet.send(json)
    }

    private func emit(_ event: Feedbaq.Event, _ info: Feedbaq.EventInfo) {
        for handler in (listeners[event] ?? [:]).values { handler(info) }
    }

    // MARK: - Remembered across launches

    private func doneKey(_ key: String) -> String {
        "feedbaq:done:\(key):\(personKey ?? "")"
    }

    /// Tells Feedbaq the app runs, with the names of the details it sends, so Connect product can
    /// show it. Never the values. At most once an hour, or at once for a name it has not sent before.
    private func reportSeen() {
        guard let workspace, Self.isWorkspaceId(workspace) else { return }
        seenTimer?.cancel()
        let timer = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.sendSeen() }
        }
        seenTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.seenDelay, execute: timer)
    }

    func sendSeen() {
        seenTimer = nil
        guard let workspace else { return }
        let storageKey = "feedbaq:seen:\(workspace)"
        if lastSeen == nil, let stored = storage.string(forKey: storageKey)?.data(using: .utf8),
           let object = (try? JSONSerialization.jsonObject(with: stored)) as? [String: Any],
           let at = object["at"] as? Double, let names = object["names"] as? [String] {
            lastSeen = (Date(timeIntervalSince1970: at / 1000), names)
        }
        let current = names.sorted()
        let before = lastSeen?.names ?? []
        if let lastSeen, now().timeIntervalSince(lastSeen.at) < Self.seenEvery, current.allSatisfy(before.contains) { return }
        let facts = app
        guard facts.platform == "iOS" else { return }
        var appId = facts.id ?? ""
        if appId.range(of: "^[A-Za-z0-9._-]{1,155}$", options: .regularExpression) == nil {
            warn("Could not read this app's bundle ID. Pass app: AppInfo(id: \"com.acme.app\") to Feedbaq.configure, so Connect product can name it.")
            appId = "app"
        }
        let body: [String: Any] = [
            "workspace": workspace, "details": current, "gone": [String](),
            "app": ["platform": "ios", "id": appId, "debug": platform.isDebugBuild],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body), let url = URL(string: "\(origin)/api/embed/seen") else { return }
        let merged = Array(Set(before + current)).sorted()
        let sentAt = now()
        transport.post(url, body: data) { status in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let status else { return } // Offline: it reports next time.
                    guard (200..<300).contains(status) else { return warn("Feedbaq did not take the connection report (\(status)).") }
                    self.lastSeen = (sentAt, merged)
                    let stored: [String: Any] = ["at": (sentAt.timeIntervalSince1970 * 1000).rounded(), "names": merged]
                    if let data = try? JSONSerialization.data(withJSONObject: stored), let text = String(data: data, encoding: .utf8) {
                        self.storage.set(text, forKey: storageKey)
                    }
                }
            }
        }
    }

    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}
