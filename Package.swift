// swift-tools-version: 6.2
import PackageDescription

let dev: [SwiftSetting] = Context.environment["DEV"] == nil ? [] : [.define("DEV")]

// Üç ayrı süreç, bilerek:
//   Shitsuji  — kayıt + arayüz. Hiçbir ML kütüphanesine bağlanmaz.
//   Ear       — yankı temizleme, konuşma tanıma, konuşmacı ayırma.
//   Mind      — yerel dil modeli (bağlam düzeltme, özet, soru-cevap).
// Ear ya da Mind çökerse uygulama ve süren kayıt bundan etkilenmez.
let rpath: [LinkerSetting] = [
    .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
]
let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "Shitsuji",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.8", traits: ["Diarizer"])
    ],
    targets: [
        .target(name: "Kit", swiftSettings: v5),
        .executableTarget(name: "Shitsuji", dependencies: ["Kit"], swiftSettings: v5 + dev),
        .executableTarget(
            name: "Ear",
            dependencies: ["Kit", "whisper", .product(name: "FluidAudio", package: "FluidAudio")],
            swiftSettings: v5, linkerSettings: rpath),
        .executableTarget(name: "Mind", dependencies: ["Kit", "llama"], swiftSettings: v5 + dev, linkerSettings: rpath),
        .binaryTarget(name: "whisper", url: "https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-b5907-xcframework.zip",
                      checksum: "2482ad38f3c8f25a0521d284c9ad3e5838aaa812f57c936f32624b9b7b1bc36c"),
        .binaryTarget(name: "llama", url: "https://github.com/ggml-org/llama.cpp/releases/download/b13689/llama-b13689-xcframework.zip",
                      checksum: "ddc3190ca900663c23c5aa72ad33ca93d9354a3bbeece1f9680182790df1f759"),
        .testTarget(name: "KitTests", dependencies: ["Kit"], swiftSettings: v5),
    ]
)
