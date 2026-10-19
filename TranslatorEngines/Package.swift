// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TranslatorEngines",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "GemmaEngine", targets: ["GemmaEngine"]),
    ],
    dependencies: [
        .package(path: "../TranslatorCore"),
        .package(url: "https://github.com/google-ai-edge/LiteRT-LM", exact: "0.18.0"),
    ],
    targets: [
        .target(name: "GemmaEngine", dependencies: [
            "TranslatorCore",
            .product(name: "LiteRTLM", package: "LiteRT-LM"),
        ]),
        .testTarget(name: "GemmaEngineTests", dependencies: [
            "GemmaEngine",
            "TranslatorCore",
            .product(name: "LiteRTLM", package: "LiteRT-LM"),
        ]),
    ]
)
