// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Momentism",
    platforms: [.macOS(.v14)],
    targets: [
        // 通信の中身。OS の Bluetooth には触れないので、単体でテストできる。
        .target(name: "MomentismCore"),
        .executableTarget(
            name: "Momentism",
            dependencies: ["MomentismCore"],
            linkerSettings: [.linkedFramework("IOBluetooth")]
        ),
        .testTarget(name: "MomentismCoreTests", dependencies: ["MomentismCore"]),
        .testTarget(name: "MomentismTests", dependencies: ["Momentism", "MomentismCore"]),
    ]
)
