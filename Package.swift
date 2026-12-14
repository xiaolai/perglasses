// swift-tools-version: 6.2
import PackageDescription

// Perglasses is a native Apple Silicon macOS application:
//   - PerglassesCore:          indexing, extraction, SQLite/FTS5/vector storage, search engine
//   - PerglassesControl:       OS-Control policy, denylist, XPC protocol, metadata-only audit log
//   - PerglassesLauncher:      sub-15ms app catalog, frecency, calculator, conceal-safe clipboard, snippets
//   - PerglassesRuntime:       static llama.cpp (Metal) EmbeddingGemma 2 runtime
//   - PerglassesCLI:           `perglasses` CLI, indexing/search helper, and unified 7-tool Swift MCP server
//   - PerglassesControlBroker: `perglasses-control` least-privilege XPC Accessibility broker (depends ONLY on PerglassesControl)
//   - PerglassesApp:           macOS menubar + hotkey + main search window UI (bundled as Contents/MacOS/Perglasses)
let vendor = "\(Context.packageDirectory)/Vendor"

let package = Package(
    name: "Perglasses",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "PerglassesCore", targets: ["PerglassesCore"]),
        .library(name: "PerglassesLauncher", targets: ["PerglassesLauncher"]),
        .library(name: "PerglassesControl", targets: ["PerglassesControl"]),
        .executable(name: "perglasses", targets: ["PerglassesCLI"]),
        .executable(name: "perglasses-control", targets: ["PerglassesControlBroker"]),
        .executable(name: "PerglassesApp", targets: ["PerglassesApp"]),
    ],
    dependencies: [
        // In-app updates (PerglassesApp only). scripts/build.sh embeds Sparkle.framework in Contents/Frameworks and signs it.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.0"),
    ],
    targets: [
        // Level 0 — Leaves (zero internal dependencies)
        .systemLibrary(name: "CLlama", path: "Sources/CLlama"),
        .target(name: "PerglassesCore"),
        .target(name: "PerglassesControl"),

        // Level 1 — Domain Libraries
        .target(
            name: "PerglassesRuntime",
            dependencies: ["CLlama", "PerglassesCore"],
            linkerSettings: [.unsafeFlags(["-L\(vendor)/llama/lib"])]
        ),
        .target(
            name: "PerglassesLauncher",
            dependencies: ["PerglassesCore"]
        ),

        // Level 2 — Executables
        .executableTarget(
            name: "PerglassesCLI",
            dependencies: ["PerglassesCore", "PerglassesRuntime", "PerglassesControl"]
        ),
        .executableTarget(
            name: "PerglassesControlBroker",
            dependencies: ["PerglassesControl"]
        ),
        // Bundled by scripts/build.sh as build.noindex/Perglasses.app/Contents/MacOS/Perglasses.
        // Product is named PerglassesApp so it never collides with the `perglasses` CLI on case-insensitive APFS.
        .executableTarget(
            name: "PerglassesApp",
            dependencies: [
                "PerglassesCore",
                "PerglassesLauncher",
                "PerglassesControl",
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            resources: [.process("Resources")],
            swiftSettings: [.defaultIsolation(MainActor.self)],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),

        // Modular Test Targets
        .testTarget(
            name: "PerglassesCoreTests",
            dependencies: ["PerglassesCore"],
            exclude: ["Pictures", "Videos"]
        ),
        .testTarget(
            name: "PerglassesLauncherTests",
            dependencies: ["PerglassesLauncher", "PerglassesCore"]
        ),
        .testTarget(
            name: "PerglassesControlTests",
            dependencies: ["PerglassesControl"]
        ),
        .testTarget(
            name: "PerglassesRuntimeTests",
            dependencies: ["PerglassesRuntime", "PerglassesCore"],
            exclude: ["Reference"]
        ),
        .testTarget(
            name: "PerglassesCLITests",
            dependencies: ["PerglassesCLI", "PerglassesCore", "PerglassesControl"]
        ),
    ]
)
