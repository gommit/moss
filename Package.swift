// swift-tools-version:5.9
import PackageDescription

// The portable kits build and test on macOS and Linux.
// The app itself (SwiftUI, CoreMIDI, AVAudioEngine) is macOS only.
var products: [Product] = [
    .library(name: "SongKit", targets: ["SongKit"]),
    .library(name: "LoopKit", targets: ["LoopKit"]),
    .library(name: "ControlKit", targets: ["ControlKit"]),
    .library(name: "ExportKit", targets: ["ExportKit"]),
    .library(name: "StudioKit", targets: ["StudioKit"]),
]

var targets: [Target] = [
    .target(name: "SongKit"),
    .target(name: "LoopKit", dependencies: ["SongKit"]),
    .target(name: "ControlKit"),
    .target(name: "ExportKit", dependencies: ["SongKit"]),
    .target(name: "StudioKit", dependencies: ["SongKit", "LoopKit", "ControlKit", "ExportKit"]),
    .testTarget(name: "StudioKitTests", dependencies: ["StudioKit", "SongKit", "LoopKit", "ControlKit", "ExportKit"]),
    .testTarget(name: "SongKitTests", dependencies: ["SongKit"]),
    .testTarget(name: "LoopKitTests", dependencies: ["LoopKit", "SongKit"]),
    .testTarget(name: "ControlKitTests", dependencies: ["ControlKit"]),
    .testTarget(name: "ExportKitTests", dependencies: ["ExportKit", "SongKit"]),
]

#if os(macOS)
products.append(.executable(name: "Moss", targets: ["MossApp"]))
targets.append(
    .executableTarget(
        name: "MossApp",
        dependencies: ["SongKit", "LoopKit", "ControlKit", "ExportKit", "StudioKit"],
        exclude: ["IO/README.md"]
    )
)
#endif

let package = Package(
    name: "Moss",
    platforms: [.macOS(.v14)],
    products: products,
    targets: targets
)
