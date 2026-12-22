// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "Harmony",
    platforms: [.iOS("27.0")],
    products: [
        .library(name: "Harmony", targets: ["Harmony"]),
        .library(name: "HarmonyWidgets", targets: ["HarmonyWidgets"]),
    ],
    dependencies: [.package(path: "Core")],
    targets: [
        .target(
            name: "Harmony", dependencies: [.product(name: "HarmonyCore", package: "Core")],
            path: "Harmony", exclude: ["Info.plist", "PrivacyInfo.xcprivacy", "Assets.xcassets"]),
        .target(
            name: "HarmonyWidgets", dependencies: [.product(name: "HarmonyCore", package: "Core")],
            path: "HarmonyWidgets", exclude: ["Info.plist", "HarmonyWidgets.entitlements"],
            // Extensions start in Foundation, which then runs the @main code in `_main`. Nothing else
            // refers to it, so the linker would drop the widgets without this.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-u", "-Xlinker", "_main"])]),
    ],
    swiftLanguageModes: [.v5]
)
