// swift-tools-version: 6.2
import PackageDescription

// The Rust core (core/) for Swift: the static libraries core/ffi/build-apple.sh builds, and the Swift UniFFI
// generates to call them. Run that script (or scripts/fetch-prebuilt-core.sh) before the first build.
let package = Package(
  name: "PinnaceCore",
  platforms: [.iOS(.v26), .macOS(.v15)],
  products: [
    .library(name: "PinnaceCore", targets: ["PinnaceCore"]),
  ],
  targets: [
    .binaryTarget(name: "pinnace_ffiFFI", path: "pinnace_ffiFFI.xcframework"),
    .target(name: "PinnaceCore", dependencies: ["pinnace_ffiFFI"]),
    .testTarget(name: "PinnaceCoreTests", dependencies: ["PinnaceCore"]),
  ]
)
