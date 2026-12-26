// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "IDKConnect",
  platforms: [.macOS(.v15)],
  products: [
    .library(name: "KDEConnectKit", targets: ["KDEConnectKit"]),
    .executable(name: "simphone", targets: ["simphone"]),
    .executable(name: "IDKConnect", targets: ["IDKConnect"]),
  ],
  dependencies: [
    .package(url: "https://github.com/apple/swift-nio.git", from: "2.106.1"),
    .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.39.1"),
    .package(url: "https://github.com/apple/swift-certificates.git", from: "1.23.1"),
    .package(url: "https://github.com/apple/swift-crypto.git", "4.0.0"..<"6.0.0"),
    .package(url: "https://github.com/sparkle-project/Sparkle.git", from: "2.11.1"),
    // Only plays the device in tests. The app uses macOS's own ssh.
    .package(url: "https://github.com/apple/swift-nio-ssh.git", from: "0.15.5"),
  ],
  targets: [
    .target(
      name: "KDEConnectKit",
      dependencies: [
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "NIOTLS", package: "swift-nio"),
        .product(name: "NIOSSL", package: "swift-nio-ssl"),
        .product(name: "X509", package: "swift-certificates"),
        .product(name: "Crypto", package: "swift-crypto"),
      ]),
    .target(
      name: "SimulatedPhone",
      dependencies: [
        "KDEConnectKit",
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "NIOTLS", package: "swift-nio"),
        .product(name: "NIOSSL", package: "swift-nio-ssl"),
      ]),
    .executableTarget(name: "simphone", dependencies: ["KDEConnectKit", "SimulatedPhone"]),
    .testTarget(
      name: "KDEConnectKitTests",
      dependencies: [
        "KDEConnectKit", "SimulatedPhone",
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOEmbedded", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "NIOSSH", package: "swift-nio-ssh"),
        .product(name: "X509", package: "swift-certificates"),
        .product(name: "Crypto", package: "swift-crypto"),
      ]),
    .executableTarget(name: "IDKConnect", dependencies: ["KDEConnectKit", .product(name: "Sparkle", package: "Sparkle")]),
    .testTarget(name: "IDKConnectTests", dependencies: ["IDKConnect", "KDEConnectKit", "SimulatedPhone"]),
    .testTarget(name: "SimulatedPhoneTests", dependencies: ["KDEConnectKit", "SimulatedPhone"]),
  ])
