// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TranslatorEngines",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "GemmaEngine", targets: ["GemmaEngine"]),
        .library(name: "KokoroEngine", targets: ["KokoroEngine"]),
        .library(name: "SupertonicEngine", targets: ["SupertonicEngine"]),
        .library(name: "FixtureEval", targets: ["FixtureEval"]),
        .library(name: "ModelStore", targets: ["ModelStore"]),
        .executable(name: "engine-eval", targets: ["EngineEval"]),
    ],
    dependencies: [
        .package(path: "../TranslatorCore"),
        .package(url: "https://github.com/google-ai-edge/LiteRT-LM", exact: "0.18.0"),
        .package(url: "https://github.com/k2-fsa/sherpa-onnx", exact: "1.13.8"),
        // The ONNX Runtime sherpa-onnx links, pinned to the same version so there's one copy.
        .package(url: "https://github.com/csukuangfj/onnxruntime-libs", exact: "1.28.2"),
    ],
    targets: [
        .target(name: "GemmaEngine", dependencies: [
            "TranslatorCore",
            .product(name: "LiteRTLM", package: "LiteRT-LM"),
        ]),
        .target(name: "KokoroEngine", dependencies: [
            "TranslatorCore",
            "ModelStore",
            .product(name: "sherpa-onnx", package: "sherpa-onnx"),
        ]),
        .target(name: "SupertonicEngine", dependencies: [
            "TranslatorCore",
            "ModelStore",
            .product(name: "OnnxRuntimeKit", package: "onnxruntime-libs"),
        ]),
        .target(name: "FixtureEval", dependencies: ["TranslatorCore"]),
        .target(name: "ModelStore"),
        .executableTarget(name: "EngineEval", dependencies: ["FixtureEval", "GemmaEngine", "KokoroEngine", "TranslatorCore"]),
        .testTarget(name: "GemmaEngineTests", dependencies: [
            "GemmaEngine",
            "TranslatorCore",
            .product(name: "LiteRTLM", package: "LiteRT-LM"),
        ]),
        .testTarget(name: "FixtureEvalTests", dependencies: ["FixtureEval", "TranslatorCore"]),
        .testTarget(name: "EngineEvalTests", dependencies: ["EngineEval", "FixtureEval"]),
        .testTarget(name: "ModelStoreTests", dependencies: ["ModelStore"]),
        .testTarget(name: "KokoroEngineTests", dependencies: ["KokoroEngine", "ModelStore", "TranslatorCore"]),
        .testTarget(name: "EngineIntegrationTests", dependencies: ["GemmaEngine", "KokoroEngine", "TranslatorCore"]),
    ]
)
