// swift-tools-version: 6.2
import PackageDescription

// FluidAudio for Settings' downloadable speech models, with none of its traits: speech-to-text only. Its default
// traits add text-to-speech, whose LuxTTS lexicon is generated from GPL-3.0 eSpeak NG data and would ship in the
// app, plus a 31 MB text-normalisation library that dictation doesn't use. xcodegen can't set package traits,
// so the app depends on this package, which declares them.
let package = Package(
    name: "VoiceMuxSpeechModels",
    platforms: [.iOS(.v18)],
    products: [
        .library(name: "VoiceMuxSpeechModels", targets: ["VoiceMuxSpeechModels"])
    ],
    dependencies: [
        .package(
            url: "https://github.com/FluidInference/FluidAudio.git",
            revision: "a4a2679591e9c9c2fa73c417f60c5cdc1930bdfb",
            traits: []
        )
    ],
    targets: [
        .target(
            name: "VoiceMuxSpeechModels",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")]
        )
    ]
)
