import SwiftUI
import Feedbaq

/// A small app to try the SDK in the simulator. run.sh builds it and passes the settings below.
enum Settings {
    static let env = ProcessInfo.processInfo.environment.filter { !$0.value.isEmpty }
    static let workspace = env["FEEDBAQ_WORKSPACE"] ?? "11111111-2222-4333-8444-555555555555"
    static let origin = env["FEEDBAQ_ORIGIN"] ?? "http://localhost:3117"
    static let study = env["FEEDBAQ_STUDY"] ?? "\(origin)/northbeam/onb4k2rx"
}

@MainActor
final class EventLog: ObservableObject {
    @Published var lines: [String] = []
    private var subscriptions: [Feedbaq.Subscription] = []

    init() {
        for event in Feedbaq.Event.allCases {
            subscriptions.append(Feedbaq.on(event) { [weak self] info in
                let line = "\(event.rawValue) \(info.study)\(info.responseId.map { " \($0.prefix(8))" } ?? "")"
                print("[example] \(line)")
                self?.lines.insert(line, at: 0)
            })
        }
    }
}

@main
struct ExampleApp: App {
    @StateObject private var log: EventLog

    init() {
        // Test mode: a study that opens after an event shows its card every time, and the log says why.
        Feedbaq.configure(workspace: Settings.workspace, origin: Settings.origin, test: true)
        Feedbaq.identify(["id": "u_ana", "email": "ana@northbeam.io", "name": "Ana Silva", "plan": "pro", "company": "Northbeam"])
        Feedbaq.setScreen("Settings")
        _log = StateObject(wrappedValue: EventLog())
    }

    var body: some Scene {
        WindowGroup {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Northbeam").font(.largeTitle.bold())
                    Button("Give feedback") { Feedbaq.open(Settings.study, trigger: "settings") }
                        .buttonStyle(.borderedProminent)
                    Button("Give feedback once") { Feedbaq.open(Settings.study, trigger: "settings", once: true) }
                    Button("Track: signup_done") { Feedbaq.track("signup_done", properties: ["step": "example"]) }
                    Button("Open a study that does not exist") { Feedbaq.open("northbeam/does-not-exist") }
                    Button("Screen: Checkout") { Feedbaq.setScreen("Checkout") }
                    Button("Sign out") { Feedbaq.reset() }
                    Divider()
                    ForEach(Array(log.lines.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.system(.footnote, design: .monospaced))
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .task {
                if Settings.env["AUTO_TRACK"] == "1" {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    Feedbaq.track("signup_done")
                }
                if Settings.env["AUTO_OPEN"] == "1" {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    Feedbaq.open(Settings.study, trigger: "settings")
                }
            }
        }
    }
}
