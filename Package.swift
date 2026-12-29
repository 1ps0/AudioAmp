// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AudioAmp",
    platforms: [.macOS("14.4")],
    targets: [
        .systemLibrary(name: "CAudioAmpCore", path: "core/include"),
        .target(name: "VolumeLogic", path: "app/Sources/VolumeLogic"),
        .executableTarget(
            name: "AudioAmp",
            dependencies: ["CAudioAmpCore", "VolumeLogic"],
            path: "app/Sources/AudioAmp",
            linkerSettings: [.unsafeFlags(["-L\(Context.packageDirectory)/target/release"])]
        ),
        .testTarget(
            name: "VolumeLogicTests",
            dependencies: ["VolumeLogic"],
            path: "app/Tests/VolumeLogicTests"
        ),
    ],
    swiftLanguageModes: [.v5]
)
