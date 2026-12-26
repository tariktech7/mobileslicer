// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PrinterKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "PrinterKit", targets: ["PrinterKit"])],
    targets: [
        .target(name: "PrinterKit"),
        .testTarget(name: "PrinterKitTests", dependencies: ["PrinterKit"]),
    ]
)
