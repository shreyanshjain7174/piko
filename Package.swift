// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Piko",
    platforms: [.iOS("27.0"), .macOS(.v15)],
    products: [
        .library(name: "PikoKit", targets: ["PikoKit"]),
        .library(name: "PikoBridge", targets: ["PikoBridge"]),
        .library(name: "PikoAudio", targets: ["PikoAudio"]),
        .library(name: "PikoTranscribe", targets: ["PikoTranscribe"]),
        .library(name: "PikoBrain", targets: ["PikoBrain"]),
        .library(name: "PikoMemory", targets: ["PikoMemory"]),
        .library(name: "PikoMind", targets: ["PikoMind"]),
        .library(name: "PikoPhotos", targets: ["PikoPhotos"]),
        .library(name: "PikoVoice", targets: ["PikoVoice"]),
        .library(name: "PikoUI", targets: ["PikoUI"]),
        // Everything the keyboard extension is allowed to link. Keep this list short —
        // it is the build-time expression of the ~60 MB ceiling (see docs/CONSTRAINTS.md C4).
        .library(name: "PikoKeyboardKit", targets: ["PikoKit", "PikoBridge", "PikoUI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", exact: "1.1.1"),
    ],
    targets: [
        .target(name: "PikoKit"),
        .target(name: "PikoBridge", dependencies: ["PikoKit"]),
        .target(name: "PikoAudio", dependencies: ["PikoKit"]),
        .target(name: "PikoTranscribe", dependencies: [
            "PikoKit",
            .product(name: "WhisperKit", package: "argmax-oss-swift", condition: .when(platforms: [.iOS, .macCatalyst])),
        ]),
        .target(name: "PikoMind", dependencies: ["PikoKit"]),
        .target(name: "PikoMemory", dependencies: ["PikoKit", "PikoMind"]),
        .target(name: "PikoBrain", dependencies: ["PikoKit", "PikoMemory"]),
        .target(name: "PikoPhotos", dependencies: ["PikoKit"]),
        .target(name: "PikoVoice"),
        .target(name: "PikoUI", dependencies: ["PikoKit"], resources: [.process("Resources")]),
        // Stand-ins shared by the tests. PikoAppTests compiles the same folder (App/project.yml).
        .target(name: "PikoTestSupport", dependencies: ["PikoKit", "PikoBrain"], path: "Tests/Support"),
        .testTarget(name: "PikoKitTests", dependencies: ["PikoKit", "PikoBrain", "PikoMemory"]),
        .testTarget(name: "PikoMemoryTests", dependencies: ["PikoMemory", "PikoMind", "PikoKit", "PikoTestSupport"], resources: [.copy("Fixtures")]),
        .testTarget(name: "PikoMindTests", dependencies: ["PikoMind", "PikoMemory", "PikoKit"]),
        .testTarget(name: "PikoPhotosTests", dependencies: ["PikoPhotos", "PikoKit"]),
        .testTarget(name: "PikoVoiceTests", dependencies: ["PikoVoice"]),
        .testTarget(name: "PikoUITests", dependencies: ["PikoUI", "PikoKit"], exclude: ["ContextLoopUITests.swift"]),
        .testTarget(name: "PikoBridgeTests", dependencies: ["PikoBridge", "PikoKit"]),
        .testTarget(name: "PikoAudioTests", dependencies: ["PikoAudio", "PikoKit", "PikoTestSupport"]),
        .testTarget(name: "PikoTranscribeTests", dependencies: ["PikoTranscribe", "PikoKit", "PikoAudio", "PikoCaptureCore", "PikoBrain", "PikoMemory", "PikoTestSupport"]),
        // CaptureCoordinator lives in App/Piko; expose it to PikoTranscribeTests
        // the same way PikoKeyboardCore exposes insertion without the UIKit app shell.
        .target(
            name: "PikoCaptureCore",
            dependencies: ["PikoKit", "PikoAudio", "PikoTranscribe", "PikoBridge", "PikoBrain"],
            path: "App/Piko",
            exclude: [
                "AppComposition.swift",
                "PikoApp.swift",
                "RootView.swift",
                "PersonalMemoryView.swift",
                "PublishingMemory.swift",
                "ContextProposalCard.swift",
                "ArmView.swift",
                "OnboardingView.swift",
                "HistoryView.swift",
                "PikoShortcuts.swift",
                "PikoAppIntents.swift",
                "ArmSessionIntent.swift",
                "ReminderWriter.swift",
                "AssistantTools.swift",
                "PhoneActionTools.swift",
                "PlanProbe.swift",
                "Voice.swift",
                "FiledView.swift",
                "LopLab.swift",
                "CompanionFace.swift",
                "PhotoRecall.swift",
                "MomentCard.swift",
                "PhotoPeopleView.swift",
                "PictureLook.swift",
                "AlwaysListening.swift",
                "Info.plist",
                "Piko.entitlements",
            ]
        ),
        // Insertion algorithm only — so PikoKeyboardTests can exercise App/PikoKeyboard
        // TextInsertionController without compiling the UIKit keyboard shell on macOS.
        .target(
            name: "PikoKeyboardCore",
            dependencies: ["PikoKit"],
            path: "App/PikoKeyboard",
            exclude: [
                "KeyboardViewController.swift",
                "KeyboardView.swift",
                "MicButton.swift",
                "Info.plist",
                "PikoKeyboard.entitlements",
            ]
        ),
        .testTarget(name: "PikoKeyboardTests", dependencies: ["PikoKit", "PikoKeyboardCore"]),
        // Empty everywhere but in the Mac build that `make measure` makes.
        .testTarget(name: "PikoMeasureTests", dependencies: ["PikoAudio", "PikoTranscribe", "PikoBrain", "PikoKit", "PikoVoice"]),
        .testTarget(name: "PikoBrainTests", dependencies: ["PikoBrain", "PikoKit", "PikoMemory", "PikoTestSupport"]),
    ]
)
