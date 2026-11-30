// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Shelf",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ShelfCore", targets: ["ShelfCore"]),
        .library(name: "ShelfNative", targets: ["ShelfNative"]),
        .executable(name: "Shelf", targets: ["Shelf"])
    ],
    targets: [
        .target(name: "ShelfCore"),
        .target(name: "ShelfNative", dependencies: ["ShelfCore"]),
        .executableTarget(name: "Shelf", dependencies: ["ShelfNative"]),
        .executableTarget(name: "ShelfCoreChecks", dependencies: ["ShelfCore"]),
        .executableTarget(name: "ShelfNativeChecks", dependencies: ["ShelfNative"])
    ],
    swiftLanguageModes: [.v6]
)
