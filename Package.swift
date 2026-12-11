// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "NFD2NFC",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "NFCCore", targets: ["NFCCore"]),
        .executable(name: "nfd2nfc", targets: ["NFCCLI"]),
        .executable(name: "NFCApp", targets: ["NFCApp"])
    ],
    targets: [
        .target(name: "NFCCore"),
        .executableTarget(name: "NFCCLI", dependencies: ["NFCCore"]),
        .executableTarget(name: "NFCApp", dependencies: ["NFCCore"]),
        .testTarget(name: "NFCCoreTests", dependencies: ["NFCCore"])
    ]
)
