// swift-tools-version: 6.0

// KaruiLinkKit: the part of the Mac app that the iPhone app shares, so both
// identify a notification the same way and agree on what the Mac sends.
// KaruiSorting: how Karui sorts a notification, shared so the Mac sorts exactly as
// the iPhone does. KaruiPrivateCloud: Karui Cloud's private route, the one part that
// needs Tinfoil's SDK to verify an enclave and seal a request to it; the others
// stay free of dependencies. KaruiPicks: Daily Picks' feeds, questions and list, for both
// apps. The Mac app itself is the XcodeGen project described by
// project.yml.

import PackageDescription

let package = Package(
    name: "KaruiLinkKit",
    platforms: [
        .macOS(.v15),
        .iOS(.v18)
    ],
    products: [
        .library(name: "KaruiLinkKit", targets: ["KaruiLinkKit"]),
        .library(name: "KaruiSorting", targets: ["KaruiSorting"]),
        .library(name: "KaruiPrivateCloud", targets: ["KaruiPrivateCloud"]),
        .library(name: "KaruiPicks", targets: ["KaruiPicks"])
    ],
    dependencies: [
        // Pinned exactly: its own dependencies are pinned and its
        // Go framework is checksummed, so nothing here moves until this line does.
        .package(url: "https://github.com/tinfoilsh/tinfoil-swift.git", exact: "0.9.0")
    ],
    targets: [
        .target(name: "KaruiLinkKit"),
        .target(name: "KaruiSorting", dependencies: ["KaruiLinkKit"]),
        .target(name: "KaruiPrivateCloud", dependencies: ["KaruiSorting", .product(name: "Tinfoil", package: "tinfoil-swift")]),
        .target(name: "KaruiPicks"),
        .testTarget(name: "KaruiPicksTests", dependencies: ["KaruiPicks"]),
        .testTarget(name: "KaruiLinkKitTests", dependencies: ["KaruiLinkKit"]),
        .testTarget(name: "KaruiSortingTests", dependencies: ["KaruiSorting"])
    ]
)
