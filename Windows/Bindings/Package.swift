// swift-tools-version: 6.2

import Foundation
import PackageDescription

let generated = Context.packageDirectory + "/Generated"
guard FileManager.default.fileExists(atPath: "\(generated)/CWinRT") else {
    fatalError("The WinUI bindings have not been generated: run Windows/scripts/generate-bindings.ps1")
}
let modules = ["WindowsFoundation", "UWP", "WinAppSDK", "WinUI", "WebView2Core"].filter {
    FileManager.default.fileExists(atPath: "\(generated)/\($0)")
}

let generatedSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v5),
    .unsafeFlags(["-Osize", "-Xfrontend", "-disable-reflection-metadata"], .when(configuration: .release))
]

let moduleTargets: [Target] = modules.enumerated().map { index, name in
    .target(
        name: name,
        dependencies: ["CWinRT"] + modules.prefix(index).map { .target(name: $0) },
        path: "Generated/\(name)",
        swiftSettings: generatedSettings
    )
}

let package = Package(
    name: "WinUIBindings",
    products: [
        .library(name: "WinUIBindings", targets: modules + ["WinUIApplication"])
    ],
    targets: moduleTargets + [
        .target(name: "CWinRT", path: "Generated/CWinRT"),
        .target(
            name: "CWindowsAppSDK",
            path: "Generated/CWindowsAppSDK",
            exclude: ["bin", "lib", "runtime"],
            linkerSettings: [
                .linkedLibrary("Microsoft.WindowsAppRuntime.Bootstrap"),
                .unsafeFlags(["-L", "\(generated)/CWindowsAppSDK/lib"])
            ]
        ),
        .target(name: "CMainQueue", linkerSettings: [.linkedLibrary("dispatch")]),
        .target(
            name: "WinUIApplication",
            dependencies: ["CMainQueue", "CWindowsAppSDK"] + modules.map { .target(name: $0) },
            swiftSettings: generatedSettings
        )
    ]
)
