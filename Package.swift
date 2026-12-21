// swift-tools-version: 5.10
import PackageDescription

let sherpaLibDir = "\(Context.packageDirectory)/Vendor/sherpa-onnx/lib"
let cltFrameworksDir = "/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
let cltUsrLibDir = "/Library/Developer/CommandLineTools/Library/Developer/usr/lib"

let package = Package(
    name: "interPilot",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "InterPilotCore", targets: ["InterPilotCore"]),
        .executable(name: "interPilot", targets: ["interPilot"])
    ],
    targets: [
        .binaryTarget(
            name: "whisper",
            path: "Vendor/whisper.xcframework"
        ),
        .target(
            name: "CSherpaOnnx",
            path: "Sources/CSherpaOnnx",
            publicHeadersPath: "include"
        ),
        .target(
            name: "InterPilotCore",
            dependencies: ["CSherpaOnnx", "whisper"],
            path: "Sources/InterPilotCore",
            linkerSettings: [
                .linkedFramework("Accelerate"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreML"),
                .linkedFramework("Metal"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Vision"),
                .unsafeFlags([
                    "-L\(sherpaLibDir)",
                    "-lsherpa-onnx-c-api",
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                    "-Xlinker", "-rpath", "-Xlinker", "@loader_path/../Frameworks",
                    "-Xlinker", "-rpath", "-Xlinker", sherpaLibDir
                ])
            ]
        ),
        .executableTarget(
            name: "interPilot",
            dependencies: ["InterPilotCore"],
            path: "Sources/interPilot",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon")
            ]
        ),
        .testTarget(
            name: "InterPilotTests",
            dependencies: ["InterPilotCore"],
            path: "Tests/InterPilotTests",
            swiftSettings: [
                .unsafeFlags(["-F", cltFrameworksDir])
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-F", cltFrameworksDir,
                    "-Xlinker", "-rpath", "-Xlinker", cltFrameworksDir,
                    "-Xlinker", "-rpath", "-Xlinker", cltUsrLibDir
                ])
            ]
        )
    ]
)
