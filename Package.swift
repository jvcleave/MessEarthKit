// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "MessEarthKit",
    platforms: [.macOS("15.6")],
    products: [
        .library(name: "MessEarthKit", targets: ["MessEarthKit"]),
        .executable(name: "MessEarthKitIntegrationProbe", targets: ["MessEarthKitIntegrationProbe"]),
    ],
    dependencies: [
        .package(url: "https://github.com/jvcleave/MessEarthAssetKit.git", exact: "1.0.0"),
        .package(url: "https://github.com/jvcleave/MessGLBKit.git", exact: "0.2.0"),
        .package(url: "https://github.com/jvcleave/MessUSDZArchiveKit.git", exact: "0.1.0"),
    ],
    targets: [
        .target(name: "EarthMeshOptimizer", exclude: ["vendor/LICENSE.md"], publicHeadersPath: "include"),
        .target(
            name: "MessEarthKit",
            dependencies: [
                .product(name: "MessGLBKit", package: "MessGLBKit"),
                .product(name: "MessUSDZArchiveKit", package: "MessUSDZArchiveKit"),
                "EarthMeshOptimizer",
                .product(name: "MessEarthAssetKit", package: "MessEarthAssetKit"),
            ],
            resources: [.copy("Resources/ThirdPartyNotices")],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "MessEarthKitTests",
            dependencies: [
                "MessEarthKit",
                .product(name: "MessEarthAssetKit", package: "MessEarthAssetKit"),
                .product(name: "MessUSDZArchiveKit", package: "MessUSDZArchiveKit"),
            ],
            resources: [.copy("Fixtures")]
        ),
        // Compile actual app storage/workflow/renderer sources for headless verification,
        // without exposing app types from the public SDK or launching its UI.
        .testTarget(
            name: "MessEarthKitAppFilesTests",
            dependencies: ["MessEarthKit"],
            path: "MessEarthKit/MessEarthKit",
            exclude: ["Assets.xcassets", "Presentation", "Rendering/EarthPreviewView.swift", "Services", "MessEarthKitApp.swift"],
            sources: ["Storage", "Workflow", "Rendering/EarthPreviewResources.swift", "Rendering/EarthPreviewSceneBuilder.swift", "Rendering/EarthRegionPreviewLoader.swift", "Rendering/EarthPreviewRenderer.swift", "Rendering/EarthGLBThumbnailRenderer.swift"],
            resources: [.copy("Rendering/EarthPreviewShaders.metal")]
        ),
        .executableTarget(
            name: "MessEarthKitIntegrationProbe",
            dependencies: ["MessEarthKit"],
            path: "Tools/IntegrationProbe",
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6],
    cxxLanguageStandard: .cxx17
)
