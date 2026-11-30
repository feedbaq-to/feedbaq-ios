import Foundation

/// The messages between the app and the study page. They are the messages embed.js and the study
/// frame send each other on the web (lib/embed/protocol.ts in the Feedbaq app); only the channel
/// differs. The study page keeps reading every version an app still ships with.
enum StudyProtocol {
    static let version = 1
    static let maxMessageCharacters = 32_000
    /// The home workspace's studies have one-part links, such as feedbaq.to/feedback.
    static let homeWorkspace = "fastfeedback"

    enum Status: String {
        case notfound, notopen, closed, paused

        func help(_ study: String) -> String {
            switch self {
            case .notfound: return "No live study at \(study). Publish it, or check the link."
            case .notopen: return "\(study) is not open. Publish it to take responses."
            case .closed: return "\(study) is closed, or it reached its response limit."
            case .paused: return "\(study) is not taking responses. Check the workspace's plan and monthly limit."
            }
        }
    }

    enum FrameMessage: Equatable {
        case ready, shown, resumed, close, settings
        case layout(bar: Bool)
        case started(responseId: String)
        case completed(responseId: String)
        case status(Status)
    }

    /// A message from the study page, checked. Nil for anything that is not one of ours.
    static func read(_ body: Any, id: String) -> FrameMessage? {
        guard let text = body as? String, text.count <= maxMessageCharacters,
              let data = text.data(using: .utf8),
              let m = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (m["feedbaq"] as? Int) == version, (m["id"] as? String) == id,
              let type = m["type"] as? String
        else { return nil }
        switch type {
        case "ready": return .ready
        case "shown": return .shown
        case "resumed": return .resumed
        case "close": return .close
        case "settings": return .settings
        case "layout":
            guard let mode = m["mode"] as? String, mode == "bar" || mode == "panel" else { return nil }
            return .layout(bar: mode == "bar")
        case "started", "completed":
            guard let responseId = m["responseId"] as? String, isResponseId(responseId) else { return nil }
            return type == "started" ? .started(responseId: responseId) : .completed(responseId: responseId)
        case "status":
            guard let kind = (m["kind"] as? String).flatMap(Status.init(rawValue:)) else { return nil }
            return .status(kind)
        default:
            return nil
        }
    }

    private static func isResponseId(_ value: String) -> Bool {
        value.count == 36 && value.allSatisfy { $0.isHexDigit || $0 == "-" }
    }

    /// A message for the study page, as the JSON text it reads.
    static func envelope(id: String, _ message: [String: Any]) -> String? {
        var full = message
        full["feedbaq"] = version
        full["id"] = id
        guard JSONSerialization.isValidJSONObject(full),
              let data = try? JSONSerialization.data(withJSONObject: full),
              let text = String(data: data, encoding: .utf8)
        else { return nil }
        return text
    }

    struct StudyRef: Equatable {
        let workspace: String
        let study: String
        /// The query and hash of the link, for the details a study keeps from its link.
        var link: String?

        var key: String { "\(workspace)/\(study)" }
    }

    private static func isSlug(_ value: Substring) -> Bool {
        guard let first = value.first, value.count <= 63, first.isLetter || first.isNumber else { return false }
        return value.allSatisfy { ($0.isASCII && ($0.isLowercase || $0.isNumber)) || $0 == "-" }
    }

    /// A study as the app names it: its link from the Share dialog (the panel link too), or "workspace/study".
    static func parseStudy(_ input: String) -> StudyRef? {
        var path = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var link: String?
        if path.lowercased().hasPrefix("http://") || path.lowercased().hasPrefix("https://") {
            guard let components = URLComponents(string: path) else { return nil }
            path = components.percentEncodedPath
            let hash = (components.percentEncodedFragment ?? "")
                .split(separator: "&")
                .filter { $0 != "panel" && !$0.hasPrefix("panel=") }
                .joined(separator: "&")
            let query = components.percentEncodedQuery.map { "?\($0)" } ?? ""
            let rest = query + (hash.isEmpty ? "" : "#\(hash)")
            if !rest.isEmpty { link = String(rest.prefix(2000)) }
        }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        if parts.count == 1, isSlug(parts[0]) { return StudyRef(workspace: homeWorkspace, study: String(parts[0]), link: link) }
        if parts.count == 2, isSlug(parts[0]), isSlug(parts[1]) { return StudyRef(workspace: String(parts[0]), study: String(parts[1]), link: link) }
        return nil
    }

    private static let unreserved: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }

    /// The address the SDK opens. The instance ID and the person travel after #, so no server log keeps them.
    static func embedURL(origin: String, ref: StudyRef, id: String, appName: String?, person: String?, fresh: Bool) -> URL? {
        var pairs = [("i", id), ("t", "app"), ("v", String(version))]
        if let appName, !appName.isEmpty { pairs.append(("a", String(appName.prefix(60)))) }
        if let person, !person.isEmpty { pairs.append(("u", String(person.prefix(200)))) }
        if fresh { pairs.append(("n", "1")) }
        let hash = pairs.map { "\($0.0)=\(encode($0.1))" }.joined(separator: "&")
        return URL(string: "\(origin)/embed/\(encode(ref.workspace))/\(encode(ref.study))#\(hash)")
    }

    /// The study's own page, for when it opens in the browser instead.
    static func studyPageURL(origin: String, ref: StudyRef, handover: [String: Any]) -> URL? {
        let path = ref.workspace == homeWorkspace ? "/\(ref.study)" : "/\(ref.workspace)/\(ref.study)"
        var address = origin + path
        if let data = try? JSONSerialization.data(withJSONObject: handover), let json = String(data: data, encoding: .utf8) {
            let pair = "fq=\(encode(json))"
            if pair.count <= 8000 { address += "#\(pair)" }
        }
        return URL(string: address)
    }

    /// A replay link gets a tool's name on that tool's own domain; the study page checks again.
    static func replay(_ url: String) -> [String: String]? {
        guard let parsed = URL(string: url), let scheme = parsed.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = parsed.host?.lowercased()
        else { return nil }
        let tools = ["sentry": "sentry.io", "posthog": "posthog.com", "logrocket": "logrocket.com", "fullstory": "fullstory.com"]
        let tool = tools.first { host == $0.value || host.hasSuffix(".\($0.value)") }?.key ?? "custom"
        return ["tool": tool, "url": String(url.prefix(1000))]
    }

    static func randomId() -> String {
        (0..<12).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }
}

/// Attributes as the study page reads them: strings, numbers and booleans, and one level of
/// objects for user, flags and traits. Everything else, nil included, is left out.
enum Attributes {
    static let identity = ["id", "email", "name"]
    static let documented = ["account", "plan", "release", "environment"]
    static let nested = ["user", "flags", "traits"]

    static func clean(_ input: [String: Any?]) -> [String: Any] {
        var out: [String: Any] = [:]
        for (key, raw) in input {
            guard let value = unwrap(raw) else { continue }
            if nested.contains(key), let object = value as? [String: Any?] {
                out[key] = clean(object)
            } else if let plain = plainValue(value) {
                out[key] = plain
            }
        }
        return out
    }

    private static func unwrap(_ value: Any?) -> Any? {
        guard let value else { return nil }
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional {
            guard let child = mirror.children.first else { return nil }
            return unwrap(child.value)
        }
        return value
    }

    private static func plainValue(_ value: Any) -> Any? {
        switch value {
        case let v as String: return v
        case let v as Bool: return v
        case let v as Int: return v
        case let v as Double: return v.isFinite ? v : nil
        case let v as Float: return v.isFinite ? Double(v) : nil
        case let v as NSNumber: return v
        case let v as UUID: return v.uuidString
        case let v as URL: return v.absoluteString
        default: return nil
        }
    }

    /// Later calls win key by key, as with repeated identify calls in analytics tools.
    static func merge(_ base: [String: Any], _ next: [String: Any]) -> [String: Any] {
        var out = base.merging(next) { _, new in new }
        for key in nested {
            let a = base[key] as? [String: Any]
            let b = next[key] as? [String: Any]
            if a != nil || b != nil { out[key] = (a ?? [:]).merging(b ?? [:]) { _, new in new } }
        }
        out["replayUrl"] = nil
        return out
    }

    /// The names of the details a call passes, whether or not each has a value: what Connect product lists.
    static func names(_ input: [String: Any?]) -> Set<String> {
        var names = Set<String>()
        let user = (input["user"] ?? nil) as? [String: Any?]
        let identitySource = user ?? input
        for key in identity where identitySource.keys.contains(key) { names.insert(key) }
        for key in documented where input.keys.contains(key) { names.insert(key) }
        let skip = Set(identity + documented + nested + ["trigger", "replayUrl"])
        let traits = ((input["traits"] ?? nil) as? [String: Any?])?.keys.map { $0 } ?? []
        for key in input.keys.filter({ !skip.contains($0) }) + traits where usableKey(key) { names.insert(key) }
        if (input["flags"] ?? nil) is [String: Any?] { names.insert("flags") }
        return names
    }

    static func usableKey(_ key: String) -> Bool {
        guard let first = key.first, first.isASCII, first.isLetter, key.count <= 40 else { return false }
        return key.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || "_.-".contains($0) }
    }
}
