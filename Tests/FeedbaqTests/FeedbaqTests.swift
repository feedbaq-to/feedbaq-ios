import XCTest
@testable import Feedbaq

final class StudyProtocolTests: XCTestCase {
    func testParsesStudyLinks() {
        XCTAssertEqual(StudyProtocol.parseStudy("https://feedbaq.to/acme/feedback"), .init(workspace: "acme", study: "feedback"))
        XCTAssertEqual(StudyProtocol.parseStudy("https://feedbaq.to/acme/feedback#panel"), .init(workspace: "acme", study: "feedback"))
        XCTAssertEqual(StudyProtocol.parseStudy("https://feedbaq.to/feedback"), .init(workspace: "fastfeedback", study: "feedback"))
        XCTAssertEqual(StudyProtocol.parseStudy("acme/feedback"), .init(workspace: "acme", study: "feedback"))
        XCTAssertEqual(
            StudyProtocol.parseStudy("https://feedbaq.to/acme/feedback?utm_source=app#panel&plan=pro"),
            .init(workspace: "acme", study: "feedback", link: "?utm_source=app#plan=pro")
        )
        XCTAssertNil(StudyProtocol.parseStudy("https://feedbaq.to/"))
        XCTAssertNil(StudyProtocol.parseStudy("Acme/Feedback"))
        XCTAssertNil(StudyProtocol.parseStudy("a/b/c"))
        XCTAssertNil(StudyProtocol.parseStudy(""))
    }

    func testEmbedAddressKeepsThePersonAfterTheHash() throws {
        let ref = StudyProtocol.StudyRef(workspace: "acme", study: "feedback")
        let url = try XCTUnwrap(StudyProtocol.embedURL(origin: "https://feedbaq.to", ref: ref, id: "abc", appName: "Acme & Co", person: "a@b.co", fresh: true))
        XCTAssertEqual(url.absoluteString, "https://feedbaq.to/embed/acme/feedback#i=abc&t=app&v=1&a=Acme%20%26%20Co&u=a%40b.co&n=1")
        XCTAssertNil(url.query)
    }

    func testReadsOnlyItsOwnMessages() {
        let id = "abc"
        func message(_ fields: [String: Any]) -> String {
            String(data: try! JSONSerialization.data(withJSONObject: fields), encoding: .utf8)!
        }
        let responseId = "0b7c2a8e-2f7d-4b8e-9c55-3d1c1f0e6a11"
        XCTAssertEqual(StudyProtocol.read(message(["feedbaq": 1, "id": id, "type": "ready"]), id: id), .ready)
        XCTAssertEqual(StudyProtocol.read(message(["feedbaq": 1, "id": id, "type": "settings"]), id: id), .settings)
        XCTAssertEqual(StudyProtocol.read(message(["feedbaq": 1, "id": id, "type": "completed", "responseId": responseId]), id: id), .completed(responseId: responseId))
        XCTAssertEqual(StudyProtocol.read(message(["feedbaq": 1, "id": id, "type": "status", "kind": "paused"]), id: id), .status(.paused))
        XCTAssertNil(StudyProtocol.read(message(["feedbaq": 1, "id": "other", "type": "ready"]), id: id))
        XCTAssertNil(StudyProtocol.read(message(["feedbaq": 2, "id": id, "type": "ready"]), id: id))
        XCTAssertNil(StudyProtocol.read(message(["feedbaq": 1, "id": id, "type": "started", "responseId": "nope"]), id: id))
        XCTAssertNil(StudyProtocol.read(message(["feedbaq": 1, "id": id, "type": "status", "kind": "gone"]), id: id))
        XCTAssertNil(StudyProtocol.read(["feedbaq": 1, "id": id, "type": "ready"], id: id), "only JSON text counts")
        XCTAssertNil(StudyProtocol.read("not json", id: id))
        XCTAssertNil(StudyProtocol.read(String(repeating: "x", count: 32_001), id: id))
    }

    func testReplayLinksNameTheirTool() {
        XCTAssertEqual(StudyProtocol.replay("https://acme.sentry.io/replays/1")?["tool"], "sentry")
        XCTAssertEqual(StudyProtocol.replay("https://eu.posthog.com/replay/1")?["tool"], "posthog")
        XCTAssertEqual(StudyProtocol.replay("https://sentry.io.evil.com/1")?["tool"], "custom")
        XCTAssertNil(StudyProtocol.replay("javascript:alert(1)"))
    }

    func testHandoverGoesAfterTheHash() throws {
        let ref = StudyProtocol.StudyRef(workspace: "acme", study: "feedback")
        let url = try XCTUnwrap(StudyProtocol.studyPageURL(origin: "https://feedbaq.to", ref: ref, handover: ["openedAt": "now"]))
        XCTAssertEqual(url.absoluteString, "https://feedbaq.to/acme/feedback#fq=%7B%22openedAt%22%3A%22now%22%7D")
        let home = try XCTUnwrap(StudyProtocol.studyPageURL(origin: "https://feedbaq.to", ref: .init(workspace: "fastfeedback", study: "feedback"), handover: [:]))
        XCTAssertTrue(home.absoluteString.hasPrefix("https://feedbaq.to/feedback#"))
    }
}

final class AttributesTests: XCTestCase {
    func testKeepsPlainValuesAndOneLevelOfObjects() {
        let missing: String? = nil
        let plan: String? = "pro"
        let clean = Attributes.clean([
            "email": "a@b.co", "plan": plan, "seats": 3, "trial": false, "nothing": missing,
            "user": ["id": 7, "deep": ["no": 1]] as [String: Any?],
            "date": Date(),
        ])
        XCTAssertEqual(clean["email"] as? String, "a@b.co")
        XCTAssertEqual(clean["plan"] as? String, "pro")
        XCTAssertEqual(clean["seats"] as? Int, 3)
        XCTAssertEqual(clean["trial"] as? Bool, false)
        XCTAssertNil(clean["nothing"])
        XCTAssertNil(clean["date"])
        XCTAssertEqual((clean["user"] as? [String: Any])?["id"] as? Int, 7)
        XCTAssertNil((clean["user"] as? [String: Any])?["deep"])
    }

    func testNamesIncludeDetailsWithoutValues() {
        let missing: String? = nil
        let names = Attributes.names(["email": missing, "plan": "pro", "job_title": "PM", "bad key": 1, "flags": ["beta": true] as [String: Any?]])
        XCTAssertEqual(names, ["email", "plan", "job_title", "flags"])
    }

    func testMergeWinsKeyByKey() {
        let merged = Attributes.merge(["plan": "free", "user": ["id": 1]], ["plan": "pro", "user": ["email": "a@b.co"], "replayUrl": "x"])
        XCTAssertEqual(merged["plan"] as? String, "pro")
        XCTAssertEqual((merged["user"] as? [String: Any])?.count, 2)
        XCTAssertNil(merged["replayUrl"])
    }
}

// MARK: - The core, with a stand-in for the screen

@MainActor
final class FakeSheet: StudySheet {
    var sent: [[String: Any]] = []
    var refreshed = 0
    var dismissed = false
    weak var core: StudyCore?
    var session: StudySession?

    func send(_ json: String) {
        sent.append((try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:])
    }
    func refresh() { refreshed += 1 }
    func dismiss() {
        dismissed = true
        if let session { core?.sheetGone(session) }
    }
}

@MainActor
final class FakePlatform: StudyPlatform {
    var sheets: [FakeSheet] = []
    var opened: [URL] = []
    var settings = 0
    func present(_ session: StudySession, core: StudyCore) -> StudySheet? {
        let sheet = FakeSheet()
        sheet.core = core
        sheet.session = session
        sheets.append(sheet)
        return sheet
    }
    func openURL(_ url: URL) { opened.append(url) }
    func openSettings() { settings += 1 }
    var windowSize: (width: Int, height: Int)? { (393, 852) }
    var isDebugBuild: Bool { true }
}

final class MemoryStorage: StudyStorage {
    var values: [String: String] = [:]
    func string(forKey key: String) -> String? { values[key] }
    func set(_ value: String, forKey key: String) { values[key] = value }
}

final class FakeTransport: SeenTransport, @unchecked Sendable {
    var bodies: [[String: Any]] = []
    var status: Int? = 200
    func post(_ url: URL, body: Data, done: @escaping @Sendable (Int?) -> Void) {
        bodies.append((try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:])
        done(status)
    }
}

@MainActor
final class StudyCoreTests: XCTestCase {
    let workspace = "0b7c2a8e-2f7d-4b8e-9c55-3d1c1f0e6a11"
    let responseId = "11111111-2222-3333-4444-555555555555"
    var platform: FakePlatform!
    var storage: MemoryStorage!
    var transport: FakeTransport!
    var core: StudyCore!

    override func setUp() async throws {
        platform = FakePlatform()
        storage = MemoryStorage()
        transport = FakeTransport()
        core = StudyCore(platform: platform, storage: storage, transport: transport, facts: { info in
            AppFacts(name: info.name ?? "Acme", id: "com.acme.app", version: "2.1", build: "45", platform: "iOS", osVersion: "26.0", device: "iPhone17,1")
        })
        core.configure(workspace: workspace, origin: "http://localhost:3117/", app: nil)
    }

    private func page(_ fields: [String: Any]) -> String {
        var all = fields
        all["feedbaq"] = 1
        all["id"] = core.session?.id
        return String(data: try! JSONSerialization.data(withJSONObject: all), encoding: .utf8)!
    }

    private func deliver(_ fields: [String: Any]) {
        guard let session = core.session else { return XCTFail("no session") }
        core.receive(page(fields), from: session)
    }

    func testOpensAndSendsContextWhenThePageIsReady() throws {
        core.identify(["email": "a@b.co", "plan": "pro"], isIdentify: true)
        core.setScreen("Settings")
        var events: [Feedbaq.Event] = []
        for event in Feedbaq.Event.allCases { _ = core.on(event) { _ in events.append(event) } }

        core.open("http://localhost:3117/acme/feedback#panel", trigger: "settings", once: false, context: ["flags": ["beta": true]])
        let session = try XCTUnwrap(core.session)
        XCTAssertTrue(session.url.absoluteString.hasPrefix("http://localhost:3117/embed/acme/feedback#i=\(session.id)&t=app&v=1&a=Acme&u=a%40b.co"))
        XCTAssertEqual(events, [.open])

        deliver(["type": "ready"])
        let sheet = try XCTUnwrap(platform.sheets.first)
        XCTAssertEqual(sheet.sent.map { $0["type"] as? String }, ["init", "visibility"])
        let initial = sheet.sent[0]
        let attributes = try XCTUnwrap(initial["attributes"] as? [String: Any])
        XCTAssertEqual(attributes["email"] as? String, "a@b.co")
        XCTAssertEqual(attributes["trigger"] as? String, "settings")
        XCTAssertEqual((attributes["flags"] as? [String: Any])?["beta"] as? Bool, true)
        let context = try XCTUnwrap(initial["context"] as? [String: Any])
        XCTAssertEqual((context["page"] as? [String: Any])?["title"] as? String, "Settings")
        XCTAssertEqual((context["app"] as? [String: Any])?["id"] as? String, "com.acme.app")
        XCTAssertEqual((context["app"] as? [String: Any])?["sdk"] as? String, "ios \(Feedbaq.sdkVersion)")
        XCTAssertEqual(sheet.sent[1]["open"] as? Bool, true)

        deliver(["type": "started", "responseId": responseId])
        deliver(["type": "completed", "responseId": responseId])
        deliver(["type": "close"])
        XCTAssertEqual(events, [.open, .ready, .started, .completed, .close])
        XCTAssertTrue(sheet.dismissed)
        XCTAssertNil(core.session)
    }

    func testIgnoresMessagesForAnotherOpening() throws {
        core.open("acme/feedback", trigger: nil, once: false, context: [:])
        let session = try XCTUnwrap(core.session)
        core.receive(#"{"feedbaq":1,"id":"someone-else","type":"close"}"#, from: session)
        XCTAssertTrue(core.isOpen)
    }

    func testClosingMidResponseStartsAgainNextTime() throws {
        core.open("acme/feedback", trigger: nil, once: false, context: [:])
        deliver(["type": "ready"])
        deliver(["type": "started", "responseId": responseId])
        core.close()
        core.open("acme/feedback", trigger: nil, once: false, context: [:])
        XCTAssertTrue(try XCTUnwrap(core.session).url.absoluteString.hasSuffix("&n=1"))
        core.close()
        core.open("acme/feedback", trigger: nil, once: false, context: [:])
        XCTAssertFalse(try XCTUnwrap(core.session).url.absoluteString.contains("n=1"))
    }

    func testOnceSkipsAStudyThePersonCompleted() throws {
        core.identify(["id": 42], isIdentify: true)
        core.open("acme/feedback", trigger: nil, once: true, context: [:])
        deliver(["type": "ready"])
        deliver(["type": "completed", "responseId": responseId])
        core.close()
        core.open("acme/feedback", trigger: nil, once: true, context: [:])
        XCTAssertFalse(core.isOpen)
        // Another person on the same phone still gets it.
        core.reset()
        core.identify(["id": 43], isIdentify: true)
        core.open("acme/feedback", trigger: nil, once: true, context: [:])
        XCTAssertTrue(core.isOpen)
    }

    func testOnlyFeedbaqPagesLoadInTheSheet() {
        XCTAssertTrue(core.allows(URL(string: "http://localhost:3117/embed/acme/x")))
        XCTAssertTrue(core.allows(URL(string: "about:blank")))
        XCTAssertFalse(core.allows(URL(string: "http://localhost:3118/embed/acme/x")))
        XCTAssertFalse(core.allows(URL(string: "https://localhost:3117/embed/acme/x")))
        XCTAssertFalse(core.allows(URL(string: "https://evil.com/?http://localhost:3117/")))
        XCTAssertTrue(core.isOwn(scheme: "http", host: "localhost", port: 3117))
        XCTAssertFalse(core.isOwn(scheme: "http", host: "localhost", port: 0))
        core.configure(workspace: workspace, origin: nil, app: nil)
        XCTAssertTrue(core.isOwn(scheme: "https", host: "feedbaq.to", port: 0))
        XCTAssertTrue(core.isOwn(scheme: "https", host: "FEEDBAQ.TO", port: 443))
    }

    func testSettingsAndBadLinks() throws {
        core.open("not a study", trigger: nil, once: false, context: [:])
        XCTAssertNil(core.session)
        core.open("acme/feedback", trigger: nil, once: false, context: [:])
        deliver(["type": "settings"])
        XCTAssertEqual(platform.settings, 1)
    }

    func testReportsTheAppWithDetailNamesOnly() throws {
        core.identify(["email": "a@b.co", "plan": nil as String?], isIdentify: true)
        core.sendSeen()
        let body = try XCTUnwrap(transport.bodies.last)
        XCTAssertEqual(body["workspace"] as? String, workspace)
        XCTAssertEqual(body["details"] as? [String], ["email", "plan"])
        XCTAssertEqual(body["app"] as? [String: AnyHashable], ["platform": "ios", "id": "com.acme.app", "debug": true])
        let expectation = expectation(description: "stored")
        DispatchQueue.main.async { expectation.fulfill() }
        wait(for: [expectation], timeout: 1)
        XCTAssertNotNil(storage.values["feedbaq:seen:\(workspace)"])
        // Nothing new within the hour: no second report.
        core.sendSeen()
        XCTAssertEqual(transport.bodies.count, 1)
        core.identify(["company": "Acme"], isIdentify: true)
        core.sendSeen()
        XCTAssertEqual(transport.bodies.count, 2)
    }

    func testOpenInBrowserHandsOverWhatTheAppKnows() throws {
        core.identify(["email": "a@b.co"], isIdentify: true)
        core.open("acme/feedback", trigger: nil, once: false, context: [:])
        core.openInBrowser()
        let url = try XCTUnwrap(platform.opened.first)
        XCTAssertTrue(url.absoluteString.hasPrefix("http://localhost:3117/acme/feedback#fq="))
        XCTAssertFalse(core.isOpen)
    }
}
