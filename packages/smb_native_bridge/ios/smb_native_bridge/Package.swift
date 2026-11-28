// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "smb_native_bridge",
    platforms: [
        .iOS("15.0")
    ],
    products: [
        .library(
            name: "smb_native_bridge",
            targets: ["smb_native_bridge"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/amosavian/AMSMB2.git", from: "4.0.0")
    ],
    targets: [
        .target(
            name: "smb_native_bridge",
            dependencies: [
                .product(name: "AMSMB2", package: "AMSMB2")
            ]
        )
    ]
)
