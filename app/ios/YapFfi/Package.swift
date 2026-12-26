// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "YapFfi",
    platforms: [
        .iOS(.v15)
    ],
    products: [
        .library(
            name: "YapFfi",
            targets: ["YapFfi"]
        )
    ],
    targets: [
        .binaryTarget(
            name: "YapFfi",
            path: "YapFfi.xcframework"
        )
    ]
)
