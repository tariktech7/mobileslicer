// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MobileSlicer",
    platforms: [.iOS(.v17)],
    products: [.library(name: "EngineClient", targets: ["EngineClient"])],
    dependencies: [.package(path: "../PrinterKit")],
    targets: [
        .target(name: "EngineClient", resources: [.process("Resources")]),
        .target(name: "MobileSlicerApp", dependencies: [
            "EngineClient",
            .product(name: "PrinterKit", package: "PrinterKit", condition: .when(platforms: [.iOS]))
        ]),
        .testTarget(name: "EngineClientTests", dependencies: ["EngineClient"], resources: [.process("Resources")])
    ]
)
