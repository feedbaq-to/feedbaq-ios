import XCTest
@testable import Feedbaq

/// Studies that open by themselves: the rules (Triggers) and track in the core.
final class TriggerRuleTests: XCTestCase {
    func testTheSampleBucketIsTheSameNumberAsOnTheWeb() {
        XCTAssertEqual(Triggers.bucket("p:u_1", "acme/onboarding"), 4)
        XCTAssertEqual(Triggers.bucket("a:0123456789abcdef", "acme/a"), 76)
        XCTAssertEqual(Triggers.bucket("p:ana@acme.com", "feedbaq/after-publish"), 71)
    }

    func testAnAppKeepsOnlyStudiesThatOpenAfterAnEvent() {
        let json = #"{"on":true,"gapHours":24,"studies":[{"study":"acme/page","when":"page","pages":["/welcome"],"events":[],"audience":[]},{"study":"acme/after-signup","when":"event","events":["Signup_Done"],"audience":[{"name":"plan","op":"is","values":["pro"]}],"delay":0,"repeat":"until_answered","waitDays":7,"sample":100,"card":{"title":"How was sign-up?","text":""}}]}"#
        let settings = Triggers.settings(from: Data(json.utf8))
        XCTAssertEqual(settings.studies.map(\.study), ["acme/after-signup"])
        XCTAssertEqual(settings.studies[0].repeats, .untilAnswered)
        XCTAssertEqual(settings.studies[0].title, "How was sign-up?")
        XCTAssertEqual(Triggers.matching(settings, event: "signup_done").count, 1)
        XCTAssertTrue(Triggers.settings(from: Data(#"{"on":false,"studies":[]}"#.utf8)).studies.isEmpty)
        XCTAssertTrue(Triggers.settings(from: nil).studies.isEmpty)
    }

    func testEventNames() {
        XCTAssertEqual(Triggers.eventName("  signup   done "), "signup done")
        XCTAssertNil(Triggers.eventName("<x>"))
        XCTAssertNil(Triggers.eventName(String(repeating: "a", count: 61)))
    }

    let ws = "1758e020-fe6d-4299-92fa-f67c00f97e8f"

    func testTheAudienceKeyIsTheSameAsOnTheWeb() {
        XCTAssertEqual(Triggers.audienceKey(ws, "pro"), "a3c45b2de4c5e701a832073405157b89f5af268ca6b0bce52782a39cec0f90fe")
        XCTAssertEqual(Triggers.audienceKey(ws.uppercased(), " Acme Inc "), "604d1050d488b60c3231b2774e05773918d9ca5f598eda6aec3788656d5215b8")
        XCTAssertEqual(Triggers.audienceKey(ws, "\u{FEFF}Acme \u{00A0}\t Inc\u{3000}"), "604d1050d488b60c3231b2774e05773918d9ca5f598eda6aec3788656d5215b8")
    }

    func testTheAudienceComparesHashedValuesAndAMissingDetailFails() {
        let rules = [Triggers.Rule(name: "plan", isNot: false, values: [Triggers.audienceKey(ws, "pro")])]
        XCTAssertTrue(Triggers.inAudience(rules, ["plan": "Pro"], workspace: ws))
        XCTAssertFalse(Triggers.inAudience(rules, ["plan": "free"], workspace: ws))
        XCTAssertFalse(Triggers.inAudience(rules, [:], workspace: ws))
        XCTAssertFalse(Triggers.inAudience([Triggers.Rule(name: "plan", isNot: true, values: [Triggers.audienceKey(ws, "free")])], [:], workspace: ws))
        let role = [Triggers.Rule(name: "role", isNot: false, values: [Triggers.audienceKey(ws, "member")])]
        XCTAssertTrue(Triggers.inAudience(role, ["traits": ["role": "member"]], workspace: ws))
        XCTAssertFalse(Triggers.inAudience([Triggers.Rule(name: "email", isNot: false, values: [Triggers.audienceKey(ws, "a@b.co")])], ["user": ["email": "a@b.co"]], workspace: ws))
    }

    func testMemoryRoundTripsAsJSON() {
        var memory = Triggers.Memory()
        memory.seen["p:u|acme/a"] = Triggers.Seen(shownAt: 5, answered: true)
        let back = Triggers.Memory(json: memory.json)
        XCTAssertEqual(back.seen["p:u|acme/a"], Triggers.Seen(shownAt: 5, answered: true))
    }
}

final class FakeCard: StudyCardView {
    var dismissed = false
    func dismiss() { dismissed = true }
}

@MainActor
final class CardPlatform: StudyPlatform {
    var cards: [(StudyCardInfo, FakeCard)] = []
    var sheets = 0
    func present(_ session: StudySession, core: StudyCore) -> StudySheet? {
        sheets += 1
        return FakeSheet()
    }
    func openURL(_ url: URL) {}
    func openSettings() {}
    var windowSize: (width: Int, height: Int)? { (393, 852) }
    var isDebugBuild: Bool { true }
    func presentCard(_ card: StudyCardInfo, core: StudyCore) -> StudyCardView? {
        let view = FakeCard()
        cards.append((card, view))
        return view
    }
}

final class FakeSettings: SettingsSource, @unchecked Sendable {
    var json = #"{"on":false,"studies":[]}"#
    var requests = 0
    func get(_ url: URL, done: @escaping @Sendable (Data?) -> Void) {
        requests += 1
        done(Data(json.utf8))
    }
}

@MainActor
final class TrackTests: XCTestCase {
    let workspace = "0b7c2a8e-2f7d-4b8e-9c55-3d1c1f0e6a11"
    var platform: CardPlatform!
    var storage: MemoryStorage!
    var transport: FakeTransport!
    var settings: FakeSettings!
    var core: StudyCore!

    override func setUp() async throws {
        platform = CardPlatform()
        storage = MemoryStorage()
        transport = FakeTransport()
        settings = FakeSettings()
        settings.json = #"{"on":true,"gapHours":24,"studies":[{"study":"acme/after-signup","when":"event","events":["signup_done"],"audience":[],"delay":0,"repeat":"once","waitDays":30,"sample":100,"card":{"title":"How was sign-up?","text":"Two quick questions."}}]}"#
        core = StudyCore(platform: platform, storage: storage, transport: transport, facts: { _ in
            AppFacts(name: "Acme", id: "com.acme.app", version: "2.1", build: "45", platform: "iOS", osVersion: "26.0", device: "iPhone17,1")
        }, settings: settings)
        core.configure(workspace: workspace, origin: "http://localhost:3117/", app: nil)
    }

    /// Lets the main queue run what track scheduled.
    private func settle() async throws {
        try await Task.sleep(nanoseconds: 80_000_000)
    }

    func testAnEventShowsTheCardAndStartOpensTheStudy() async throws {
        core.track("signup_done", properties: ["studies": 3])
        try await settle()
        XCTAssertEqual(platform.cards.map(\.0.title), ["How was sign-up?"])
        XCTAssertEqual(platform.cards.first?.0.text, "Two quick questions.")
        XCTAssertTrue(transport.bodies.contains { ($0["events"] as? [String]) == ["signup_done"] })

        core.startCard()
        XCTAssertEqual(platform.sheets, 1)
        XCTAssertEqual(core.session?.key, "acme/after-signup")
        XCTAssertEqual(core.session?.trigger, "signup_done")
        XCTAssertEqual(core.session?.extra["studies"] as? Int, 3)
        XCTAssertTrue(platform.cards[0].1.dismissed)
    }

    func testOnceMeansOnce() async throws {
        core.track("signup_done", properties: [:])
        try await settle()
        core.dismissCard()
        core.track("signup_done", properties: [:])
        try await settle()
        XCTAssertEqual(platform.cards.count, 1)
    }

    func testTestModeShowsItEachTime() async throws {
        core.configure(workspace: workspace, origin: "http://localhost:3117/", app: nil, test: true)
        core.track("signup_done", properties: [:])
        try await settle()
        core.dismissCard()
        core.track("signup_done", properties: [:])
        try await settle()
        XCTAssertEqual(platform.cards.count, 2)
    }

    func testAnotherEventOpensNothing() async throws {
        core.track("export_done", properties: [:])
        try await settle()
        XCTAssertTrue(platform.cards.isEmpty)
    }

    func testTheSettingsAreKeptForFiveMinutes() async throws {
        core.track("export_done", properties: [:])
        try await settle()
        core.track("export_done", properties: [:])
        try await settle()
        XCTAssertEqual(settings.requests, 1)
    }

    func testSigningOutTakesTheCardAway() async throws {
        core.track("signup_done", properties: [:])
        try await settle()
        core.reset()
        XCTAssertTrue(platform.cards[0].1.dismissed)
        XCTAssertNil(core.card)
    }
}

@MainActor
final class TrackTimingTests: XCTestCase {
    func testSigningOutDuringTheDelayShowsNoCard() async throws {
        let platform = CardPlatform()
        let settings = FakeSettings()
        settings.json = #"{"on":true,"gapHours":24,"studies":[{"study":"acme/pro","when":"event","events":["done"],"audience":[{"name":"plan","op":"is","values":["1b92636fb1bb9b01e3e049d9223ff1b5868cc50c2a6037ff202661f40c9b2c41"]}],"delay":0.2,"repeat":"once","waitDays":30,"sample":100,"card":{"title":"Pro only","text":""}}]}"#
        let core = StudyCore(platform: platform, storage: MemoryStorage(), transport: FakeTransport(), facts: { _ in
            AppFacts(name: "Acme", id: "com.acme.app", version: "2.1", build: "45", platform: "iOS", osVersion: "26.0", device: "iPhone17,1")
        }, settings: settings)
        core.configure(workspace: "0b7c2a8e-2f7d-4b8e-9c55-3d1c1f0e6a11", origin: "http://localhost:3117/", app: nil)
        core.identify(["id": "u_1", "plan": "pro"], isIdentify: true)
        core.track("done", properties: ["account": "A-private"])
        try await Task.sleep(nanoseconds: 50_000_000)
        core.reset()
        core.identify(["id": "u_2", "plan": "pro"], isIdentify: true)
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertTrue(platform.cards.isEmpty)
    }

    func testStayingInTheAudienceShowsTheCard() async throws {
        let platform = CardPlatform()
        let settings = FakeSettings()
        settings.json = #"{"on":true,"gapHours":24,"studies":[{"study":"acme/pro","when":"event","events":["done"],"audience":[{"name":"plan","op":"is","values":["1b92636fb1bb9b01e3e049d9223ff1b5868cc50c2a6037ff202661f40c9b2c41"]}],"delay":0.2,"repeat":"once","waitDays":30,"sample":100,"card":{"title":"Pro only","text":""}}]}"#
        let core = StudyCore(platform: platform, storage: MemoryStorage(), transport: FakeTransport(), facts: { _ in
            AppFacts(name: "Acme", id: "com.acme.app", version: "2.1", build: "45", platform: "iOS", osVersion: "26.0", device: "iPhone17,1")
        }, settings: settings)
        core.configure(workspace: "0b7c2a8e-2f7d-4b8e-9c55-3d1c1f0e6a11", origin: "http://localhost:3117/", app: nil)
        core.identify(["id": "u_1", "plan": "pro"], isIdentify: true)
        core.track("done", properties: [:])
        try await Task.sleep(nanoseconds: 450_000_000)
        XCTAssertEqual(platform.cards.map(\.0.title), ["Pro only"])
    }

    func testAnEventWaitsForIdentifyThatComesAfterIt() async throws {
        let platform = CardPlatform()
        let settings = FakeSettings()
        settings.json = ##"{"on":true,"gapHours":24,"studies":[{"study":"acme/pro","when":"event","events":["done"],"audience":[{"name":"plan","op":"is","values":["1b92636fb1bb9b01e3e049d9223ff1b5868cc50c2a6037ff202661f40c9b2c41"]}],"delay":0,"repeat":"once","waitDays":30,"sample":100,"card":{"title":"Pro only","text":""},"accent":"#2f6fed","accentInk":"#ffffff"}]}"##
        let core = StudyCore(platform: platform, storage: MemoryStorage(), transport: FakeTransport(), facts: { _ in
            AppFacts(name: "Acme", id: "com.acme.app", version: "2.1", build: "45", platform: "iOS", osVersion: "26.0", device: "iPhone17,1")
        }, settings: settings)
        core.configure(workspace: "0b7c2a8e-2f7d-4b8e-9c55-3d1c1f0e6a11", origin: "http://localhost:3117/", app: nil)
        core.track("done", properties: [:])
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(platform.cards.isEmpty)
        core.identify(["id": "u_1", "plan": "pro"], isIdentify: true)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(platform.cards.map(\.0.title), ["Pro only"])
        XCTAssertEqual(platform.cards.first?.0.accent, "#2f6fed")
    }

    func testLeavingTheAudienceDuringTheDelayShowsNoCard() async throws {
        let platform = CardPlatform()
        let settings = FakeSettings()
        settings.json = #"{"on":true,"gapHours":24,"studies":[{"study":"acme/pro","when":"event","events":["done"],"audience":[{"name":"plan","op":"is","values":["1b92636fb1bb9b01e3e049d9223ff1b5868cc50c2a6037ff202661f40c9b2c41"]}],"delay":0.2,"repeat":"once","waitDays":30,"sample":100,"card":{"title":"Pro only","text":""}}]}"#
        let core = StudyCore(platform: platform, storage: MemoryStorage(), transport: FakeTransport(), facts: { _ in
            AppFacts(name: "Acme", id: "com.acme.app", version: "2.1", build: "45", platform: "iOS", osVersion: "26.0", device: "iPhone17,1")
        }, settings: settings)
        core.configure(workspace: "0b7c2a8e-2f7d-4b8e-9c55-3d1c1f0e6a11", origin: "http://localhost:3117/", app: nil)
        core.identify(["id": "u_1", "plan": "pro"], isIdentify: true)
        core.track("done", properties: [:])
        try await Task.sleep(nanoseconds: 50_000_000)
        core.identify(["plan": "free"], isIdentify: true)
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertTrue(platform.cards.isEmpty)
    }
}
