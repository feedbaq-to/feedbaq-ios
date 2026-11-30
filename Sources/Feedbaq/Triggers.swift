import CryptoKit
import Foundation

/// Opening a study by itself in an app (docs/plans/study-triggers.md in the Feedbaq repository).
/// The same rules as lib/embed/auto-open.ts on the web, for events: an app has no pages, so a
/// study set to open on a page never opens here.
enum Triggers {
    static let settingsTTL: TimeInterval = 5 * 60
    static let eventReportEvery: TimeInterval = 60 * 60
    static let forgetAfter: TimeInterval = 400 * 24 * 60 * 60
    /// An event whose study needs details the app has not sent yet waits this long for identify.
    static let identityWait: TimeInterval = 30

    enum Repeat: String { case once, untilAnswered = "until_answered", always }
    enum Skip: String { case audience, sample, repeated }

    struct Rule: Equatable {
        let name: String
        let isNot: Bool
        let values: [String]
    }

    struct Live: Equatable {
        let study: String
        let events: [String]
        let audience: [Rule]
        let delay: TimeInterval
        let repeats: Repeat
        let waitDays: Double
        let sample: Int
        let title: String
        let text: String
        /// The study's accent colour and the ink that reads on it, as #rrggbb, for the card's Start button.
        var accent = "#1b1b1b"
        var accentInk = "#ffffff"
    }

    static func hex(_ value: Any?) -> String? {
        guard let text = value as? String, text.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression) != nil else { return nil }
        return text
    }

    struct Settings: Equatable {
        var studies: [Live] = []
    }

    struct Seen: Equatable {
        var shownAt: Double?
        var answered = false
    }

    static func eventName(_ input: String) -> String? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        guard !name.isEmpty, name.count <= 60, name.range(of: "^[A-Za-z0-9][A-Za-z0-9 _.:/-]*$", options: .regularExpression) != nil else { return nil }
        return name
    }

    /// What GET /api/embed/studies answered, checked. Anything odd reads as nothing to open.
    static func settings(from data: Data?) -> Settings {
        guard let data, let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], object["on"] as? Bool == true else { return Settings() }
        var out = Settings()
        for item in object["studies"] as? [[String: Any]] ?? [] {
            guard let study = item["study"] as? String, item["when"] as? String == "event" else { continue }
            let card = item["card"] as? [String: Any] ?? [:]
            let rules = (item["audience"] as? [[String: Any]] ?? []).compactMap { rule -> Rule? in
                guard let name = rule["name"] as? String else { return nil }
                let values = (rule["values"] as? [Any] ?? []).map { "\($0)" }
                return Rule(name: name, isNot: rule["op"] as? String == "is_not", values: values)
            }
            let title = (card["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Got a minute?"
            out.studies.append(Live(
                study: study,
                events: item["events"] as? [String] ?? [],
                audience: rules,
                delay: max(0, (item["delay"] as? Double) ?? 0),
                repeats: Repeat(rawValue: item["repeat"] as? String ?? "") ?? .once,
                waitDays: max(0, (item["waitDays"] as? Double) ?? 30),
                sample: min(100, max(1, (item["sample"] as? Int) ?? 100)),
                title: title,
                text: card["text"] as? String ?? "",
                accent: hex(item["accent"]) ?? "#1b1b1b",
                accentInk: hex(item["accent"]) != nil ? (hex(item["accentInk"]) ?? "#ffffff") : "#ffffff"
            ))
        }
        return out
    }

    static func matching(_ settings: Settings, event: String) -> [Live] {
        let name = event.lowercased()
        return settings.studies.filter { $0.events.contains { $0.lowercased() == name } }
    }

    private static let documented: Set<String> = ["account", "plan", "release", "environment"]

    /// A detail's value as text, read as the web reads it: account, plan, release and environment at
    /// the top; anything else is a trait, from `traits` or the top (identify keeps only the newest).
    /// Conditions never use who the person is; the server refuses them.
    static func value(_ attributes: [String: Any], _ name: String) -> String? {
        if ["id", "email", "name"].contains(name) { return nil }
        let traits = attributes["traits"] as? [String: Any]
        let raw: Any? = documented.contains(name) ? attributes[name] : (traits?[name] ?? attributes[name])
        switch raw {
        case let text as String:
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case let flag as Bool:
            return flag ? "true" : "false"
        case let number as NSNumber:
            return number.stringValue
        default:
            return nil
        }
    }

    /// One form for a value, the same as on the web: white space runs become one space, the ends are
    /// trimmed, and case is dropped. The white space is JavaScript's, spelled out, since Swift's differs.
    static func canonicalValue(_ value: String) -> String {
        let spaced = value.replacingOccurrences(
            of: "[\\t\\n\\u000B\\f\\r \\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000\\uFEFF]+", with: " ", options: .regularExpression)
        var trimmed = Substring(spaced)
        if trimmed.hasPrefix(" ") { trimmed = trimmed.dropFirst() }
        if trimmed.hasSuffix(" ") { trimmed = trimmed.dropLast() }
        return trimmed.lowercased()
    }

    /// The same as audienceKey on the web: SHA-256 of the workspace and the value without case.
    static func audienceKey(_ workspace: String, _ value: String) -> String {
        let text = "feedbaq-audience|\(workspace.lowercased())|\(canonicalValue(value))"
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The public settings hold each condition's values as keys; the person's own value is keyed to
    /// compare. A rule on a detail the app has not sent fails, for "is not" too.
    static func inAudience(_ rules: [Rule], _ attributes: [String: Any], workspace: String) -> Bool {
        rules.allSatisfy { rule in
            guard !rule.values.isEmpty, let value = value(attributes, rule.name) else { return false }
            let hit = rule.values.contains(audienceKey(workspace, value))
            return rule.isNot ? !hit : hit
        }
    }

    /// 0 to 99, the same for one person and one study in every SDK (FNV-1a over UTF-16, as JavaScript reads text).
    static func bucket(_ person: String, _ study: String) -> Int {
        var hash: UInt32 = 0x811c9dc5
        for unit in "\(person)|\(study)".utf16 {
            hash ^= UInt32(unit)
            hash = hash &* 0x01000193
        }
        return Int(hash % 100)
    }

    static func repeatAllows(_ trigger: Live, _ seen: Seen, now: Double) -> Bool {
        if seen.answered && trigger.repeats != .always { return false }
        guard let shownAt = seen.shownAt else { return true }
        if trigger.repeats == .once { return false }
        return now - shownAt >= trigger.waitDays * 24 * 60 * 60 * 1000
    }

    /// Whether one study may show to this person now, or why not. Test mode skips how often and the sample.
    /// Times are milliseconds since 1970, as on the web.
    static func skip(_ trigger: Live, person: String, attributes: [String: Any], workspace: String, seen: Seen, now: Double, test: Bool) -> Skip? {
        if !inAudience(trigger.audience, attributes, workspace: workspace) { return .audience }
        if test { return nil }
        if trigger.sample < 100 && bucket(person, trigger.study) >= trigger.sample { return .sample }
        if !repeatAllows(trigger, seen, now: now) { return .repeated }
        return nil
    }

    static func reason(_ skip: Skip) -> String {
        switch skip {
        case .audience: return "this person is not in its audience, or the app has not sent the details it checks"
        case .sample: return "this person is outside its sample"
        case .repeated: return "this person saw it before"
        }
    }

    // MARK: - Memory, kept as JSON like the web's localStorage

    struct Memory {
        var seen: [String: Seen] = [:]

        init() {}

        init(json: String?) {
            guard let data = json?.data(using: .utf8), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
            for (key, value) in object["seen"] as? [String: [String: Any]] ?? [:] {
                seen[key] = Seen(shownAt: value["shownAt"] as? Double, answered: value["answered"] as? Bool ?? false)
            }
        }

        var json: String? {
            var seenObject: [String: Any] = [:]
            for (key, value) in seen {
                var entry: [String: Any] = [:]
                if let shownAt = value.shownAt { entry["shownAt"] = shownAt }
                if value.answered { entry["answered"] = true }
                seenObject[key] = entry
            }
            let object: [String: Any] = ["seen": seenObject]
            guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
            return String(data: data, encoding: .utf8)
        }
    }
}

/// The small card that asks first, as the core hands it to the screen.
struct StudyCardInfo: Equatable {
    let study: String
    let title: String
    let text: String
    var accent = "#1b1b1b"
    var accentInk = "#ffffff"
}

/// The card on screen, as the core sees it.
@MainActor
protocol StudyCardView: AnyObject {
    func dismiss()
}

/// Reads the settings. A stand-in in tests.
protocol SettingsSource: AnyObject {
    func get(_ url: URL, done: @escaping @Sendable (Data?) -> Void)
}

final class URLSessionSettings: SettingsSource {
    func get(_ url: URL, done: @escaping @Sendable (Data?) -> Void) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        URLSession.shared.dataTask(with: request) { data, response, _ in
            let ok = ((response as? HTTPURLResponse)?.statusCode ?? 0) == 200
            done(ok ? data : nil)
        }.resume()
    }
}

extension StudyPlatform {
    /// Where there is no screen, no card.
    func presentCard(_ card: StudyCardInfo, core: StudyCore) -> StudyCardView? { nil }
}
