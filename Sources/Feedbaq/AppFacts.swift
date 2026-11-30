import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// What the app says about itself, where the SDK reads it wrong. Every field is optional: the SDK
/// reads the app's name, bundle ID, version and build from its Info.plist.
public struct AppInfo: Sendable, Equatable {
    public var name: String?
    /// The bundle ID, such as "com.acme.app".
    public var id: String?
    public var version: String?
    public var build: String?

    public init(name: String? = nil, id: String? = nil, version: String? = nil, build: String? = nil) {
        self.name = name
        self.id = id
        self.version = version
        self.build = build
    }
}

/// The app and the device, as the study page stores them with each response.
struct AppFacts: Equatable {
    var name: String?
    var id: String?
    var version: String?
    var build: String?
    var platform: String?
    var osVersion: String?
    var device: String?
    var sdk = "ios \(Feedbaq.sdkVersion)"

    var json: [String: Any] {
        func value(_ text: String?) -> Any { text ?? NSNull() }
        return [
            "name": value(name), "id": value(id), "version": value(version), "build": value(build),
            "platform": value(platform), "osVersion": value(osVersion), "device": value(device), "sdk": sdk,
        ]
    }

    private static func text(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    @MainActor
    static func read(_ override: AppInfo, bundle: Bundle = .main) -> AppFacts {
        let info = bundle.infoDictionary ?? [:]
        var facts = AppFacts()
        facts.name = text(override.name) ?? text(bundle.localizedInfoDictionary?["CFBundleDisplayName"]) ?? text(info["CFBundleDisplayName"]) ?? text(info["CFBundleName"])
        facts.id = text(override.id) ?? text(bundle.bundleIdentifier)
        facts.version = text(override.version) ?? text(info["CFBundleShortVersionString"])
        facts.build = text(override.build) ?? text(info["CFBundleVersion"])
        #if canImport(UIKit) && !os(watchOS)
        facts.platform = "iOS"
        facts.osVersion = UIDevice.current.systemVersion
        facts.device = modelIdentifier() ?? UIDevice.current.model
        #endif
        return facts
    }

    /// The model, such as "iPhone17,1": the name Apple gives each model, which never goes stale.
    static func modelIdentifier() -> String? {
        #if targetEnvironment(simulator)
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"], !simulated.isEmpty { return simulated }
        #endif
        var system = utsname()
        uname(&system)
        let machine = withUnsafeBytes(of: &system.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return machine.isEmpty ? nil : machine
    }
}
