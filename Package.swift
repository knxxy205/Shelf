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
    dependencies: [
        // Auto-update resmi Sparkle 2 (MIT, tanpa biaya): UI update native,
        // EdDSA appcast signing. Diembed sebagai framework binary di app bundle.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")
    ],
    targets: [
        .target(name: "ShelfCore"),
        .target(
            name: "ShelfNative",
            dependencies: ["ShelfCore", .product(name: "Sparkle", package: "Sparkle")],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .executableTarget(name: "Shelf", dependencies: ["ShelfNative"]),
        .executableTarget(name: "ShelfCoreChecks", dependencies: ["ShelfCore"]),
        .executableTarget(name: "ShelfNativeChecks", dependencies: ["ShelfNative"])
    ],
    swiftLanguageModes: [.v6]
)
