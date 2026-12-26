// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Mescla",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "Mescla", targets: ["Mescla"])],
    targets: [
        .target(name: "MesclaCore"),
        .executableTarget(name: "Mescla", dependencies: ["MesclaCore"]),
        .testTarget(name: "MesclaCoreTests", dependencies: ["MesclaCore"]),
    ]
)
