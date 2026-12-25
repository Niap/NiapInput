// swift-tools-version: 5.9
import Foundation
import PackageDescription

let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let librimeIncludePath = "vendor/librime/dist/include"
let librimeLibPath = "vendor/librime/dist/lib"
let absoluteLibrimeLibPath = "\(packageDir)/\(librimeLibPath)"

let package = Package(
    name: "NiapInput",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "NiapCore", targets: ["NiapCore"]),
        .executable(name: "NiapInput", targets: ["NiapInputApp"]),
    ],
    targets: [
        .target(
            name: "CRime",
            dependencies: [],
            cSettings: [
                .headerSearchPath("../../\(librimeIncludePath)")
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-L\(librimeLibPath)",
                    "-lrime",
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                    "-Xlinker", "-rpath", "-Xlinker", absoluteLibrimeLibPath
                ])
            ]
        ),
        .target(
            name: "NiapCore",
            dependencies: ["CRime"]
        ),
        .executableTarget(
            name: "NiapInputApp",
            dependencies: ["NiapCore"],
            linkerSettings: [
                .linkedFramework("Cocoa"),
                .linkedFramework("InputMethodKit"),
                .linkedFramework("Carbon")
            ]
        ),
        .testTarget(
            name: "NiapCoreTests",
            dependencies: ["NiapCore"]
        )
    ]
)
