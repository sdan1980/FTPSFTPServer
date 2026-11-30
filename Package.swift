// swift-tools-version:5.3
import PackageDescription

let package = Package(
    name: "FTPSFTPServer",
    platforms: [
        .macOS(.v11)
    ],
    products: [
        .library(name: "ServerCore", targets: ["ServerCore"]),
        .executable(name: "FTPSFTPServer", targets: ["FTPSFTPServerApp"]),
        .executable(name: "PortBinder", targets: ["PortBinder"]),
        .executable(name: "ServerSelfTest", targets: ["ServerSelfTest"])
    ],
    dependencies: [],
    targets: [
        .target(
            name: "ServerCore",
            dependencies: [],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("Network"),
                .linkedFramework("CryptoKit")
            ]
        ),
        .target(
            name: "PortBinder",
            dependencies: []
        ),
        .target(
            name: "FTPSFTPServerApp",
            dependencies: ["ServerCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("CoreImage")
            ]
        ),
        .target(
            name: "ServerSelfTest",
            dependencies: ["ServerCore"]
        )
    ]
)
