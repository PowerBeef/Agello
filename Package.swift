// swift-tools-version: 6.0
// The Mac command line for Agello's engine (docs/CLI.md): a development tool, never shipped.
// It compiles the app's own non-UI files in place, with macOS versions of the platform types in
// AgelloCLI/. Xcode never reads this file: the iPhone app is built from Agello.xcodeproj.
//
//   swift build -c release --scratch-path build/cli/release
//   LITERTLM_PACKAGE=/abs/path/to/a/checkout/named/LiteRT-LM swift build -c release --scratch-path build/cli/<arm>
import PackageDescription

// The runtime (the "arm"): what the app ships, or another checkout of our LiteRT-LM whose
// folder is named LiteRT-LM (SwiftPM names a path package after its folder).
let litertlm = Context.environment["LITERTLM_PACKAGE"] ?? "Vendor/LiteRT-LM"

let package = Package(
  name: "agello-cli",
  platforms: [.macOS("27.0")],
  products: [.executable(name: "agello", targets: ["Agello"])],
  dependencies: [.package(path: litertlm)],
  targets: [
    // The module is named Agello, like the app's, so tests can `@testable import Agello`.
    .executableTarget(
      name: "Agello",
      dependencies: [
        .product(name: "LiteRTLM", package: "LiteRT-LM"),
        .product(name: "LiteRTLMTools", package: "LiteRT-LM"),
      ],
      path: ".",
      exclude: [
        "Agello.xcodeproj", "AgelloDeviceTests", "AgelloShare", "AgelloSim", "AgelloTests", "AgelloWidgets",
        // The UI tests, but for the bench's cases (below).
        "AgelloUITests/AccessibilityAuditUITests.swift", "AgelloUITests/BenchUITests.swift",
        "AgelloUITests/ChatFlowUITests.swift", "AgelloUITests/DeviceFloorUITests.swift",
        "AgelloUITests/ScreenshotTourUITests.swift", "AgelloUITests/Wave4UICoverageUITests.swift",
        "AgelloiOS", "Vendor", "build", "docs", "scripts", "AGENTS.md", "LICENSE", "NOTICE",
        "README.md", "buildServer.json",
        // The app's interface, and what only it uses.
        "Agello/App", "Agello/Assets.xcassets", "Agello/PrivacyInfo.xcprivacy", "Agello/Resources",
        "Agello/Views", "Agello/Markdown", "Agello/Support/Theme",
        "Agello/Support/Announcements.swift",
        "Agello/System/AgelloAlarmMetadata.swift",
        "Agello/System/AppEntities.swift",
        "Agello/System/AppIntents.swift", "Agello/System/SharedIntents.swift",
        "Agello/Voice/CameraFeed.swift", "Agello/Voice/LiveSpeechTranscriber.swift",
        "Agello/Voice/VoiceAudio.swift", "Agello/Voice/VoiceSession.swift",
      ],
      // Whole folders where every file is engine code, so a new file there joins by itself; a
      // new file elsewhere that the engine needs breaks this build, which is the signal.
      sources: [
        "Agello/AppState.swift", "Agello/AppState+Benchmark.swift", "Agello/AppState+Chats.swift",
        "Agello/AppState+Reply.swift", "Agello/AppState+Tools.swift", "Agello/AppState+Web.swift",
        "Agello/Inference", "Agello/Knowledge", "Agello/ModelHub", "Agello/Persistence",
        "Agello/Support/Diagnostics.swift", "Agello/Support/ImagePreparer.swift",
        "Agello/Support/ImageTextRecognizer.swift", "Agello/Support/LockedBox.swift",
        "Agello/Support/ReplyTrace.swift", "Agello/Support/ThermalPolicy.swift",
        "Agello/System/ShareInbox.swift", "Agello/System/SharedItems.swift",
        "Agello/System/SpotlightIndex.swift",
        // Logic the engine doesn't call, kept in so its unit tests run here too (`swift test`).
        "Agello/System/AppReset.swift", "Agello/System/AppRouter.swift",
        "Agello/System/AutomationRegistry.swift", "Agello/System/FolderBookmarks.swift",
        "Agello/System/NativeActionURLs.swift", "Agello/System/ShortcutCallbackBroker.swift",
        "Agello/Support/MetricsReporter.swift",
        "Agello/Voice/VoiceText.swift",
        // One list of bench cases for the iPhone's driver and for `agello bench`.
        "AgelloUITests/BenchCases.swift",
        "AgelloCLI/Sources",
      ],
      // A development tool: it keeps the hooks Release builds of the app leave out (Bench's).
      swiftSettings: [.define("BENCH")]
    ),
    // The app's unit tests that need no interface, on the scripted engine (scripts/cli-test.sh).
    .testTarget(
      name: "AgelloTests",
      dependencies: ["Agello"],
      path: "AgelloTests",
      exclude: [
        ".swiftlint.yml",
        // These test the interface, or what only the iPhone has.
        "AboutTests.swift", "AppRouterTests.swift", "BackgroundWorkTests.swift", "MarkdownTests.swift",
        "MessageActionsTests.swift", "ShellModelTests.swift", "ThreadGroupingTests.swift",
        "VoiceTests.swift",
      ],
      resources: [.copy("Fixtures")]
    ),
    // The real-model scenarios and probes, on this Mac's GPU (scripts/cli-test.sh).
    .testTarget(
      name: "AgelloDeviceTests",
      dependencies: ["Agello"],
      path: "AgelloDeviceTests",
      // The memory envelopes simulate the iPhone's limit with ballast: they stay on the iPhone.
      exclude: [".swiftlint.yml", "MemoryEnvelopeScenarioTests.swift"]
    ),
  ]
)
