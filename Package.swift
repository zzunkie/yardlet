// swift-tools-version: 6.2

import PackageDescription

// The in-window browser runs Chromium (CEF) in a separate browser host process; Yardlet itself
// never loads CEF (docs/BROWSER_HOST.md). The host and CEF helper compile only when YARDLET_CEF_DIR
// names an unpacked CEF distribution, which scripts/build-app.sh verifies and sets. The framework is
// loaded at run time, so nothing links against CEF and a checkout without it builds and tests as
// before, with the WebKit preview in the browser panel.
let cefDirectory = Context.environment["YARDLET_CEF_DIR"].flatMap { $0.isEmpty ? nil : $0 }
let cefCSettings: [CSetting] = cefDirectory.map {
    [.unsafeFlags(["-I", $0]), .define("CEF_API_VERSION", to: "15400")]
} ?? []
let cefTargets: [Target] = cefDirectory == nil ? [] : [
    .target(
        name: "YardletCEFBridge",
        path: "Sources/YardletCEFBridge",
        cSettings: cefCSettings,
        linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("IOSurface")]
    ),
    .executableTarget(
        name: "YardletCEFHelper",
        path: "Sources/YardletCEFHelper",
        cSettings: cefCSettings
    ),
    .executableTarget(
        name: "YardletBrowserHost",
        dependencies: ["YardletCEFBridge", "YardletSurfacePort", "YardletCEFAccessibility"],
        path: "Sources/YardletBrowserHost",
        linkerSettings: [.linkedFramework("Metal")]
    )
]

// The engine is every folder of the app target outside the screen and platform layers
// (docs/PLATFORM_PORTABILITY.md). With YARDLET_ENGINE_ONLY=1 the app target compiles the engine alone,
// as a library without the screens, the platform layers and their dependencies: the check that the
// engine still stands on its own, on any platform. On Windows the app target is the Windows app: the
// engine, Platform/Portable, Platform/Windows and the WinUI screens, on the WinUI bindings that
// Windows/scripts/generate-bindings.ps1 generates into Windows/Bindings.
let engineOnly = Context.environment["YARDLET_ENGINE_ONLY"] == "1"
#if os(Windows)
let windowsApp = !engineOnly
#else
let windowsApp = false
#endif
// The Windows layer's tests (Tests/YardletWindowsTests) link the app's code into a test library, built with
// YARDLET_WINDOWS_TESTS=1. SwiftPM 6.4 hands an executable's linker settings to the targets that depend on it in every
// configuration, so that build leaves out the release's windowed entry point, which would make the library start as an
// application.
let windowsTests = windowsApp && Context.environment["YARDLET_WINDOWS_TESTS"] == "1"
// On Linux the app target is the headless host, `yardlet` (docs/LINUX_HOST.md): the engine, Platform/Portable and
// Platform/Linux, with no screens. It serves the computer's tasks to the Mac, Windows and phone apps over the remote.
#if os(Linux)
let linuxHost = !engineOnly
#else
let linuxHost = false
#endif
// The simulator host: the Mac's helper that shows and drives iOS simulators through Xcode's
// SimulatorKit, which it opens at run time, and the typed protocol Yardlet speaks to it.
#if os(macOS)
let simulatorHost = true
#else
let simulatorHost = false
#endif
// The Mermaid script only the Mac's conversation runs (docs/CONVERSATION_MEDIA.md, "Mermaid diagrams") goes with the
// Mac's screens.
let macOSLayers = ["Views", "Browser", "Development", "Platform/macOS", "NativeHarnessClientApp.swift", "Resources/Mermaid"]
let windowsLayers = ["WinUI", "Platform/Windows"]
let linuxLayers = ["Platform/Linux"]
// The parts the Mac app and the Linux host build from the same POSIX calls: file access that follows no link
// (`ScopedFiles`, `WorkspaceFileReplacement`).
let posixLayers = ["Platform/POSIX"]
// Platform/Portable holds Foundation versions of what each platform layer provides under the same
// names, for the engine-only build and for what the Windows layer does not provide yet; the Mac app
// has its own in Platform/macOS and Platform/POSIX.
let otherPlatformLayers = ["Platform/Portable"]
// The Platform/Portable files whose parts the Windows layer provides, which the Windows app leaves out.
let portableFilesWindowsReplaces = ["Platform/Portable/PortableProcesses.swift", "Platform/Portable/PortableRemoteHost.swift",
                                    "Platform/Portable/PortableNotifications.swift", "Platform/Portable/PortableAccounts.swift",
                                    "Platform/Portable/PortableScopedFiles.swift",
                                    "Platform/Portable/PortableWorkspaceFileReplacement.swift"]
// The Platform/Portable files whose parts the Linux layer and Platform/POSIX provide, which the Linux host leaves out.
let portableFilesLinuxReplaces = ["Platform/Portable/PortableProcesses.swift", "Platform/Portable/PortableRemoteHost.swift",
                                  "Platform/Portable/PortableScopedFiles.swift",
                                  "Platform/Portable/PortableWorkspaceFileReplacement.swift"]

// The phone apps' shared logic (mobile-contract/README.md), which the iPhone app links through the YardletRemote
// product and the Mac checks against the contract's fixtures. The Linux host and the Windows app have no phone screens.
let mobileCore = !(linuxHost || windowsApp)

// The phone remote's direct-path listener on the Mac uses Network.framework, which a build on another platform
// leaves out. Windows has its own on Winsock (RemoteWinsockListener.swift, which builds only there); elsewhere the
// remote serves the relay alone.
#if os(macOS)
let remoteMacOnlySources: [String] = []
#else
let remoteMacOnlySources = ["RemoteSecureListener.swift"]
#endif

#if os(Windows)
let sqliteTarget: Target = .target(
    name: "CSQLite",
    path: "Sources/CSQLiteWindows",
    linkerSettings: [.linkedLibrary("winsqlite3")]
)
#else
let sqliteTarget: Target = .systemLibrary(name: "CSQLite")
#endif

// The QR code the Windows app's Settings › Remote shows and the Linux host prints for pairing, drawn from Swift QR Code
// Generator (THIRD_PARTY_NOTICES.md). Every build declares the package and names it for Windows and Linux alone, so the
// Mac's build neither links it nor drops its pin from Package.resolved, which the Windows builds read as it is.
let qrCode: Target.Dependency = .product(name: "QRCodeGenerator", package: "swift-qrcode-generator",
                                          condition: .when(platforms: [.windows, .linux]))

let appTarget: Target = windowsApp
    ? .executableTarget(
        name: "NativeHarnessClient",
        dependencies: [
            "CSQLite",
            "YardletAgentTools",
            "YardletRemote",
            .product(name: "Crypto", package: "swift-crypto"),
            .product(name: "Markdown", package: "swift-markdown"),
            .product(name: "WinUIBindings", package: "Bindings"),
            qrCode
        ],
        exclude: macOSLayers + linuxLayers + posixLayers + portableFilesWindowsReplaces,
        resources: [
            .process("Resources")
        ],
        // Swift's build system compiles a library's module for static linking but not an executable's own, and
        // Swift on Windows exports such a module's public declarations from the executable, every internal one too
        // in a debug build, whose testability makes them visible to tests. A PE file holds at most 65,535 exports,
        // which the debug app reached. Nothing uses the app's, so its module compiles as its libraries do (as SwiftPM's
        // native build system compiles every module on Windows). The tests link the app's testable variant, a library.
        swiftSettings: [
            .unsafeFlags(["-static"], .when(platforms: [.windows]))
        ],
        // A release build is a windowed application with no console; a debug build keeps one for
        // print.
        linkerSettings: windowsTests ? [] : [
            .unsafeFlags(["-Xlinker", "/SUBSYSTEM:WINDOWS", "-Xlinker", "/ENTRY:mainCRTStartup"],
                         .when(platforms: [.windows], configuration: .release))
        ]
    )
    : linuxHost
    ? .executableTarget(
        name: "NativeHarnessClient",
        dependencies: [
            "CSQLite",
            "YardletAgentTools",
            "YardletRemote",
            .product(name: "Crypto", package: "swift-crypto"),
            .product(name: "Markdown", package: "swift-markdown"),
            qrCode
        ],
        exclude: macOSLayers + windowsLayers + portableFilesLinuxReplaces,
        resources: [
            .process("Resources")
        ]
    )
    : engineOnly
    ? .target(
        name: "NativeHarnessClient",
        dependencies: [
            "CSQLite",
            "YardletAgentTools",
            "YardletRemote",
            .product(name: "Crypto", package: "swift-crypto"),
            .product(name: "Markdown", package: "swift-markdown"),
            qrCode
        ],
        exclude: macOSLayers + windowsLayers + linuxLayers + posixLayers,
        resources: [
            .process("Resources")
        ]
    )
    : .executableTarget(
        name: "NativeHarnessClient",
        dependencies: [
            "CSQLite",
            "YardletAgentTools",
            "YardletLidSleep",
            "YardletRemote",
            .target(name: "YardletSurfacePort", condition: .when(platforms: [.macOS])),
            .target(name: "YardletSimulatorHostProtocol", condition: .when(platforms: [.macOS])),
            .product(name: "Crypto", package: "swift-crypto"),
            .product(name: "Markdown", package: "swift-markdown"),
            .product(name: "SwiftTerm", package: "SwiftTerm"),
            .product(name: "Sparkle", package: "Sparkle", condition: .when(platforms: [.macOS])),
            qrCode
        ],
        exclude: otherPlatformLayers + windowsLayers + linuxLayers,
        resources: [
            .process("Resources")
        ],
        // build-app.sh puts the frameworks SwiftPM links beside the executable (Sparkle) in the
        // bundle's Contents/Frameworks.
        linkerSettings: [
            .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"],
                         .when(platforms: [.macOS]))
        ]
    )

let package = Package(
    name: "NativeHarnessClient",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v15),
        // The phone app (Apps/iOS) builds YardletRemote alone, for iOS.
        .iOS(.v17)
    ],
    products: (engineOnly ? [] : [
        // The Linux host's executable is `yardlet`, the command its install puts on the PATH.
        .executable(name: linuxHost ? "yardlet" : "NativeHarnessClient", targets: ["NativeHarnessClient"])
    ]) + [
        // The Yardlet MCP server a harness starts over stdio; build-app.sh places it in
        // Contents/Helpers. It forwards tool calls to the running app (docs/AGENT_BROWSER_TOOLS.md).
        .executable(name: "yardlet-mcp", targets: ["YardletMCP"]),
    ] + (linuxHost || windowsApp ? [] : [
        // The launch daemon behind Settings › General › "Keep tasks working with the lid closed";
        // build-app.sh places it in Contents/Helpers beside its launchd property list
        // (docs/SLEEP_PREVENTION.md). The Linux host and the Windows app leave it out: it is the Mac's alone.
        .executable(name: "yardlet-lid-helper", targets: ["YardletLidHelper"])
    ]) + [
        // The phone remote's fixture server: the remote protocol on loopback with fixture tasks, for
        // building the Android client without real tasks (docs/REMOTE_PROTOCOL.md §9).
        .executable(name: "yardlet-remote-fixture", targets: ["YardletRemoteFixture"]),
        // The remote protocol and its client, for the phone app (Apps/iOS), which also runs the fixture Mac
        // in its demo.
        .library(name: "YardletRemote", targets: ["YardletRemote", "YardletRemoteFixtureSupport"]
                    + (mobileCore ? ["YardletMobileCore"] : []))
    ] + (simulatorHost ? [
        // build-app.sh places it in Contents/Helpers as Yardlet Simulator Host.app.
        .executable(name: "YardletSimulatorHost", targets: ["YardletSimulatorHost"]),
        // build-app.sh places it in Contents/Helpers as Yardlet Agents.app.
        .executable(name: "YardletAgentHost", targets: ["YardletAgentHost"])
    ] : []) + (cefDirectory == nil ? [] : [
        .executable(name: "YardletCEFHelper", targets: ["YardletCEFHelper"]),
        .executable(name: "YardletBrowserHost", targets: ["YardletBrowserHost"])
    ]),
    dependencies: [
        .package(
            url: "https://github.com/swiftlang/swift-markdown.git",
            exact: "0.8.0"
        ),
        // CryptoKit's API on every platform: on macOS it re-exports CryptoKit, elsewhere it builds
        // BoringSSL (docs/PLATFORM_PORTABILITY.md).
        .package(
            url: "https://github.com/apple/swift-crypto.git",
            exact: "5.0.3"
        ),
        .package(
            url: "https://github.com/fwcd/swift-qrcode-generator.git",
            exact: "2.0.2"
        )
    ] + (windowsApp ? [
        .package(path: "Windows/Bindings")
    ] : []) + (engineOnly || windowsApp || linuxHost ? [] : [
        .package(
            url: "https://github.com/migueldeicaza/SwiftTerm.git",
            exact: "1.18.0"
        ),
        // Updates for public builds (README "Updates"). A binary target whose checksum Sparkle's
        // own manifest pins; build-app.sh places the framework in Contents/Frameworks, and only a
        // bundle built with a feed URL and key turns it on.
        .package(
            url: "https://github.com/sparkle-project/Sparkle",
            exact: "2.10.1"
        )
    ]),
    targets: [
        // macOS supplies SQLite in the SDK and at /usr/lib/libsqlite3.dylib. pkg-config can
        // instead select a local Homebrew copy, which is absent on other Macs and rejected by
        // Developer ID library validation. Use the SDK header and system library in every build.
        // Windows supplies its own SQLite (winsqlite3), with the header in the Windows SDK.
        sqliteTarget,
    ] + (linuxHost || windowsApp ? [] : [
        // The browser host's parts, which the Linux host and the Windows app have no use for.
        // Mach hand-off of IOSurfaces between the browser host and Yardlet (macOS platform layer).
        .target(
            name: "YardletSurfacePort",
            linkerSettings: [
                .linkedFramework("IOSurface", .when(platforms: [.macOS])),
                .linkedLibrary("bsm", .when(platforms: [.macOS]))
            ]
        ),
        // CEF accessibility output → the browser host contract's smaller shape. Foundation only, so
        // the browser host uses it and the tests check it against recorded CEF output without CEF.
        .target(name: "YardletCEFAccessibility")
    ]) + (simulatorHost ? [
        // The commands and events Yardlet and the simulator host exchange. Foundation only.
        .target(name: "YardletSimulatorHostProtocol"),
        .executableTarget(
            name: "YardletSimulatorHost",
            dependencies: ["YardletSimulatorHostProtocol", "YardletSurfacePort"],
            linkerSettings: [.linkedFramework("Metal"), .linkedFramework("MetalPerformanceShaders")]
        ),
        // The helper that starts the agents Yardlet runs, so macOS asks for their privacy permissions in their own
        // name rather than giving them Yardlet's (README "Permissions"). Foundation and Security only.
        .executableTarget(
            name: "YardletAgentHost",
            linkerSettings: [.linkedFramework("Security")]
        )
    ] : []) + [
        // The MCP protocol, the tool catalog, and the local connection shared by the app and
        // yardlet-mcp. Foundation only outside Platform/, like the app's engine.
        .target(name: "YardletAgentTools"),
        .executableTarget(
            name: "YardletMCP",
            dependencies: ["YardletAgentTools"]
        ),
    ] + (linuxHost || windowsApp ? [] : [
        // The lid helper's state, its XPC interface and the power readings it shares with the app.
        .target(
            name: "YardletLidSleep",
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("Security")]
        ),
        .executableTarget(
            name: "YardletLidHelper",
            dependencies: ["YardletLidSleep"]
        )
    ]) + [
        // The phone remote (docs/REMOTE_PROTOCOL.md): the protocol, pairing and the server, with no
        // UI, and the WebSocket listeners (Network.framework on the Mac; Winsock, IP Helper and DNS-SD on
        // Windows). The app adds the bridge to its model.
        .target(
            name: "YardletRemote",
            dependencies: [.product(name: "Crypto", package: "swift-crypto")],
            exclude: remoteMacOnlySources,
            linkerSettings: [
                .linkedFramework("Network", .when(platforms: [.macOS])),
                .linkedLibrary("ws2_32", .when(platforms: [.windows])),
                .linkedLibrary("Iphlpapi", .when(platforms: [.windows])),
                .linkedLibrary("dnsapi", .when(platforms: [.windows]))
            ]
        ),
        // The fixture Mac behind the remote protocol, for the phone client and the remote tests;
        // the app does not link it.
        .target(
            name: "YardletRemoteFixtureSupport",
            dependencies: ["YardletRemote"]
        ),
        .executableTarget(
            name: "YardletRemoteFixture",
            dependencies: [
                "YardletRemote",
                "YardletRemoteFixtureSupport",
                .product(name: "Crypto", package: "swift-crypto")
            ]
        ),
        appTarget
    ] + (mobileCore ? [
        // Foundation only, so `swift test` checks it on a Mac without a simulator.
        .target(name: "YardletMobileCore", dependencies: ["YardletRemote"])
    ] : []) + (linuxHost ? [
        // The Linux layer's own tests, which build against the Linux host.
        .testTarget(
            name: "YardletHostTests",
            dependencies: ["NativeHarnessClient", "YardletRemote", "YardletAgentTools"]
        )
    ] : []) + (windowsTests ? [
        // The Windows layer's own tests, which build against the Windows app.
        .testTarget(
            name: "YardletWindowsTests",
            dependencies: ["NativeHarnessClient"]
        )
    ] : []) + (engineOnly || windowsApp || linuxHost ? [] : [
        // The tests build against the Mac app, SwiftTerm included.
        .testTarget(
            name: "NativeHarnessClientTests",
            dependencies: [
                "NativeHarnessClient",
                "YardletAgentTools",
                "YardletMCP",
                "YardletLidSleep",
                "YardletRemote",
                "YardletRemoteFixture",
                "YardletRemoteFixtureSupport",
                "CSQLite",
                "YardletCEFAccessibility",
                "YardletSimulatorHostProtocol",
                // Built for the process tree test, which starts agents through it.
                "YardletAgentHost",
                .product(name: "SwiftTerm", package: "SwiftTerm")
            ],
            // Recorded fixtures are read from the source tree, so the target keeps no resource
            // bundle of its own (tests use the app module's `Bundle.module`).
            exclude: ["Fixtures"]
        ),
        // The phone apps' contract (mobile-contract/) against YardletMobileCore and the iPhone app's sources.
        .testTarget(
            name: "YardletMobileCoreTests",
            dependencies: ["YardletMobileCore", "YardletRemote"]
        )
    ]) + cefTargets
)
