// swift-tools-version: 6.0
import PackageDescription

// xtool builds an automatic library product into an iOS application. The Xcode
// application, its generated resources and its extension targets are separate.
let package = Package(
    name: "XCrossMobile",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "XCrossMobile", targets: ["XCrossMobile"])
    ],
    dependencies: [
        .package(path: "Dependencies/SideSign"),
        .package(path: "Dependencies/minimuxer"),
        .package(path: "Dependencies/minimuxer/Common"),
        .package(path: "Dependencies/minimuxer/DeviceGateway"),
        // The local preparer freezes this branch and every transitive dependency
        // to the upstream.lock.json revisions before xtool resolves the graph.
        .package(url: "https://github.com/mahee96/CodeSignKit.git", branch: "main")
    ],
    targets: [
        .target(
            name: "XCrossMobile",
            dependencies: [
                .product(name: "SideSign", package: "sidesign"),
                .product(name: "Minimuxer", package: "minimuxer"),
                .product(name: "MinimuxerCommon", package: "common"),
                .product(name: "DeviceGatewayAPI", package: "devicegateway"),
                .product(name: "CodeSignKit", package: "codesignkit")
            ],
            path: "Mobile/Sources",
            linkerSettings: [
                .linkedFramework("Security"),
                .linkedFramework("Network")
            ]
        )
    ],
    swiftLanguageModes: [.v5]
)
