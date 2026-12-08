// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "FastCatSupport", platforms: [.iOS(.v15), .macOS(.v13)],
  products: [.library(name: "FastCatSupport", targets: ["FastCatSupport"])],
  targets: [
    .target(name: "FastCatSupport"),
    .testTarget(name: "FastCatSupportTests", dependencies: ["FastCatSupport"]),
  ])
