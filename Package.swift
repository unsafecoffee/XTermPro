// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "XTermPro",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "XTermPro", targets: ["XTermPro"]),
        .executable(name: "XTPPrompt", targets: ["XTPPrompt"]),
    ],
    targets: [
        .binaryTarget(name: "Sparkle", path: "Vendor/Sparkle-2.11.0.zip"),
        .target(
            name: "SwiftTerm", path: "Vendor/Sources/SwiftTerm",
            exclude: ["Documentation.docc", "Mac/README.md", "iOS", "Apple/Metal/Shaders.metal"]),
        .target(
            name: "Bridge", path: "Sources/Bridge", publicHeadersPath: "include",
            linkerSettings: [.linkedLibrary("curl")]),
        .executableTarget(name: "XTPPrompt", dependencies: ["Bridge"], path: "Sources/Prompt"),
        .executableTarget(
            name: "XTermPro", dependencies: ["SwiftTerm", "Bridge", "Sparkle"],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        .testTarget(name: "XTermProTests", dependencies: ["XTermPro"], path: "Tests", exclude: ["Lab"]),
    ],
    swiftLanguageModes: [.v5]
)
