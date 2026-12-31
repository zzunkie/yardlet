// swift-tools-version: 6.2

import PackageDescription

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

let engineOnly = Context.environment["YARDLET_ENGINE_ONLY"] == "1"
#if os(Windows)
let windowsApp = !engineOnly
#else
let windowsApp = false
#endif
let windowsTests = windowsApp && Context.environment["YARDLET_WINDOWS_TESTS"] == "1"
#if os(Linux)
let linuxHost = !engineOnly
#else
let linuxHost = false
#endif
#if os(macOS)
let simulatorHost = true
#else
let simulatorHost = false
#endif
let macOSLayers = ["Views", "Browser", "Development", "Platform/macOS", "NativeHarnessClientApp.swift"]
let appOnlyResources = ["Resources/Mermaid", "Creatures"]
let windowsLayers = ["WinUI", "Platform/Windows", "Resources/Fonts"]
let linuxLayers = ["Platform/Linux"]
let terminalLayers = ["Platform/Terminal"]
let posixLayers = ["Platform/POSIX"]
let otherPlatformLayers = ["Platform/Portable"]
let portableFilesWindowsReplaces = ["Platform/Portable/PortableProcesses.swift", "Platform/Portable/PortableRemoteHost.swift",
                                    "Platform/Portable/PortableNotifications.swift", "Platform/Portable/PortableAccounts.swift",
                                    "Platform/Portable/PortableScopedFiles.swift", "Platform/Portable/PortableFileLinks.swift",
                                    "Platform/Portable/PortableProcessTable.swift",
                                    "Platform/Portable/PortableTrash.swift", "Platform/Portable/PortableSearchPath.swift",
                                    "Platform/Portable/PortableWorkspaceFileReplacement.swift",
                                    "Platform/Portable/PortableSendShortcut.swift", "Platform/Portable/PortableLaunchAtLogin.swift",
                                    "Platform/Portable/PortableMissingTaskDirectory.swift",
                                    "Platform/Portable/PortableAppearanceSettings.swift",
                                    "Platform/Portable/PortableClaudeRunningSessions.swift",
                                    "Platform/Portable/PortableShell.swift", "Platform/Portable/PortableTerminalSession.swift",
                                    "Platform/Portable/PortableMailSocket.swift",
                                    "Platform/Portable/PortableTaskShell.swift",
                                    "Platform/Portable/RemoteTerminalBridge.swift"]
let portableFilesLinuxReplaces = ["Platform/Portable/PortableProcesses.swift", "Platform/Portable/PortableRemoteHost.swift",
                                  "Platform/Portable/PortableScopedFiles.swift", "Platform/Portable/PortableFileLinks.swift",
                                  "Platform/Portable/PortableWorkspaceFileReplacement.swift",
                                  "Platform/Portable/PortableBotEgressProxy.swift",
                                  "Platform/Portable/PortableBotProcessFence.swift"]

let mobileCore = !(linuxHost || windowsApp)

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
            .product(name: "SwiftTerm", package: "SwiftTerm"),
            qrCode
        ],
        exclude: macOSLayers + linuxLayers + posixLayers + portableFilesWindowsReplaces,
        resources: [
            .process("Resources"),
            .copy("Creatures")
        ],
        swiftSettings: [
            .unsafeFlags(["-static"], .when(platforms: [.windows]))
        ],
        linkerSettings: windowsTests ? [] : [
            .unsafeFlags(["-Xlinker", "/STACK:8388608"], .when(platforms: [.windows])),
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
        exclude: macOSLayers + windowsLayers + terminalLayers + portableFilesLinuxReplaces + appOnlyResources,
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
        exclude: macOSLayers + windowsLayers + linuxLayers + posixLayers + terminalLayers + appOnlyResources,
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
            .process("Resources"),
            .copy("Creatures")
        ],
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
        .iOS(.v17)
    ],
    products: (engineOnly ? [] : [
        .executable(name: linuxHost ? "yardlet" : "NativeHarnessClient", targets: ["NativeHarnessClient"])
    ]) + [
        .executable(name: "yardlet-mcp", targets: ["YardletMCP"]),
    ] + (linuxHost || windowsApp ? [] : [
        .executable(name: "yardlet-lid-helper", targets: ["YardletLidHelper"])
    ]) + [
        .executable(name: "yardlet-remote-fixture", targets: ["YardletRemoteFixture"]),
        .library(name: "YardletRemote", targets: ["YardletRemote", "YardletRemoteFixtureSupport"]
                    + (mobileCore ? ["YardletMobileCore"] : []))
    ] + (simulatorHost ? [
        .executable(name: "YardletSimulatorHost", targets: ["YardletSimulatorHost"]),
        .executable(name: "YardletAgentHost", targets: ["YardletAgentHost"]),
        .executable(name: "YardletComputerUse", targets: ["YardletComputerUse"])
    ] : []) + (cefDirectory == nil ? [] : [
        .executable(name: "YardletCEFHelper", targets: ["YardletCEFHelper"]),
        .executable(name: "YardletBrowserHost", targets: ["YardletBrowserHost"])
    ]),
    dependencies: [
        .package(
            url: "https://github.com/swiftlang/swift-markdown.git",
            exact: "0.8.0"
        ),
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
    ] : []) + (engineOnly || linuxHost ? [] : [
        .package(
            url: "https://github.com/migueldeicaza/SwiftTerm.git",
            exact: "1.18.0"
        )
    ]) + (engineOnly || windowsApp || linuxHost ? [] : [
        .package(
            url: "https://github.com/sparkle-project/Sparkle",
            exact: "2.10.1"
        )
    ]),
    targets: [
        sqliteTarget,
    ] + (linuxHost || windowsApp ? [] : [
        .target(
            name: "YardletSurfacePort",
            linkerSettings: [
                .linkedFramework("IOSurface", .when(platforms: [.macOS])),
                .linkedLibrary("bsm", .when(platforms: [.macOS]))
            ]
        ),
        .target(name: "YardletCEFAccessibility")
    ]) + (simulatorHost ? [
        .target(name: "YardletSimulatorHostProtocol"),
        .executableTarget(
            name: "YardletSimulatorHost",
            dependencies: ["YardletSimulatorHostProtocol", "YardletSurfacePort"],
            linkerSettings: [.linkedFramework("Metal"), .linkedFramework("MetalPerformanceShaders")]
        ),
        .executableTarget(
            name: "YardletAgentHost",
            linkerSettings: [.linkedFramework("Security")]
        ),
        .executableTarget(
            name: "YardletComputerUse",
            dependencies: ["YardletAgentTools"],
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("ApplicationServices"),
                             .linkedFramework("ScreenCaptureKit"), .linkedFramework("Security")]
        )
    ] : []) + [
        .target(name: "YardletAgentTools"),
        .executableTarget(
            name: "YardletMCP",
            dependencies: ["YardletAgentTools"]
        ),
    ] + (linuxHost || windowsApp ? [] : [
        .target(
            name: "YardletLidSleep",
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("Security")]
        ),
        .executableTarget(
            name: "YardletLidHelper",
            dependencies: ["YardletLidSleep"]
        )
    ]) + [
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
        .target(name: "YardletMobileCore", dependencies: ["YardletRemote", .product(name: "Crypto", package: "swift-crypto")])
    ] : []) + (linuxHost ? [
        .testTarget(
            name: "YardletHostTests",
            dependencies: ["NativeHarnessClient", "YardletRemote", "YardletAgentTools"]
        )
    ] : []) + (windowsTests ? [
        .testTarget(
            name: "YardletWindowsTests",
            dependencies: ["NativeHarnessClient", "YardletRemote", "YardletAgentTools", "CSQLite", qrCode,
                           .product(name: "Crypto", package: "swift-crypto"),
                           .product(name: "SwiftTerm", package: "SwiftTerm")]
        )
    ] : []) + (engineOnly || windowsApp || linuxHost ? [] : [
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
                "YardletAgentHost",
                .product(name: "SwiftTerm", package: "SwiftTerm")
            ],
            exclude: ["Fixtures"]
        ),
        .testTarget(
            name: "YardletMobileCoreTests",
            dependencies: ["YardletMobileCore", "YardletRemote"]
        )
    ]) + cefTargets
)
