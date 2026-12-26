import Foundation

let fm = FileManager.default
let infoData = try Data(contentsOf: URL(fileURLWithPath: "Harmony/Info.plist"))
let info = try PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any]
guard let appVersion = info?["CFBundleShortVersionString"] as? String,
    let buildNumber = info?["CFBundleVersion"] as? String
else {
    fatalError("Harmony/Info.plist must specify the app version and build number.")
}
let widgetInfoData = try Data(contentsOf: URL(fileURLWithPath: "HarmonyWidgets/Info.plist"))
let widgetInfo = try PropertyListSerialization.propertyList(from: widgetInfoData, format: nil) as? [String: Any]
// The App Store refuses an extension whose version differs from its app's.
guard widgetInfo?["CFBundleShortVersionString"] as? String == appVersion,
    widgetInfo?["CFBundleVersion"] as? String == buildNumber
else {
    fatalError("HarmonyWidgets/Info.plist must have the same version and build number as Harmony/Info.plist.")
}
func swiftFiles(in folder: String) -> [String] {
    (fm.enumerator(atPath: folder)?.allObjects as? [String] ?? [])
        .filter { $0.hasSuffix(".swift") }.sorted().map { folder + "/" + $0 }
}
let sources = swiftFiles(in: "Harmony")
let widgetSources = swiftFiles(in: "HarmonyWidgets")
func id(_ value: Int) -> String { String(format: "%024X", value) }
var objects: [String] = []
func addSources(_ paths: [String], refs firstRef: Int, builds firstBuild: Int) -> (refs: [String], builds: [String]) {
    var refs: [String] = [], builds: [String] = []
    for (index, path) in paths.enumerated() {
        let ref = id(firstRef + index), build = id(firstBuild + index)
        objects.append(
            "\(ref) = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = \"\(path)\"; sourceTree = SOURCE_ROOT; };"
        )
        objects.append("\(build) = {isa = PBXBuildFile; fileRef = \(ref); };")
        refs.append(ref)
        builds.append(build)
    }
    return (refs, builds)
}
let (sourceRefs, sourceBuilds) = addSources(sources, refs: 100, builds: 200)
let (widgetRefs, widgetBuilds) = addSources(widgetSources, refs: 600, builds: 700)
objects += [
    "\(id(300)) = {isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = Harmony/Assets.xcassets; sourceTree = SOURCE_ROOT; };",
    "\(id(301)) = {isa = PBXBuildFile; fileRef = \(id(300)); };",
    "\(id(302)) = {isa = PBXFileReference; lastKnownFileType = text.xml; path = Harmony/PrivacyInfo.xcprivacy; sourceTree = SOURCE_ROOT; };",
    "\(id(303)) = {isa = PBXBuildFile; fileRef = \(id(302)); };",
    "\(id(304)) = {isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = Harmony/Info.plist; sourceTree = SOURCE_ROOT; };",
    "\(id(305)) = {isa = PBXFileReference; explicitFileType = wrapper.application; path = Harmony.app; sourceTree = BUILT_PRODUCTS_DIR; };",
    "\(id(306)) = {isa = PBXBuildFile; productRef = \(id(401)); };",
    "\(id(309)) = {isa = PBXFileReference; lastKnownFileType = folder.iconcomposer.icon; path = HarmonyIcon.icon; sourceTree = SOURCE_ROOT; };",
    "\(id(310)) = {isa = PBXBuildFile; fileRef = \(id(309)); };",
    "\(id(400)) = {isa = XCLocalSwiftPackageReference; relativePath = Core; };",
    "\(id(401)) = {isa = XCSwiftPackageProductDependency; package = \(id(400)); productName = HarmonyCore; };",
    "\(id(1)) = {isa = PBXProject; attributes = {BuildIndependentTargetsInParallel = YES; LastUpgradeCheck = 2700; }; buildConfigurationList = \(id(10)); compatibilityVersion = \"Xcode 14.0\"; developmentRegion = en; hasScannedForEncodings = 0; knownRegions = (en, Base); mainGroup = \(id(2)); productRefGroup = \(id(3)); projectDirPath = \"\"; projectRoot = \"\"; packageReferences = (\(id(400))); targets = (\(id(4)), \(id(511))); };",
    "\(id(2)) = {isa = PBXGroup; children = (\((sourceRefs + [id(300), id(302), id(304), id(309), id(510), id(3)]).joined(separator: ","))); sourceTree = \"<group>\"; };",
    "\(id(3)) = {isa = PBXGroup; children = (\(id(305)), \(id(505))); name = Products; sourceTree = \"<group>\"; };",
    "\(id(4)) = {isa = PBXNativeTarget; buildConfigurationList = \(id(11)); buildPhases = (\(id(5)), \(id(6)), \(id(7)), \(id(8))); buildRules = (); dependencies = (\(id(513))); name = Harmony; packageProductDependencies = (\(id(401))); productName = Harmony; productReference = \(id(305)); productType = \"com.apple.product-type.application\"; };",
    "\(id(5)) = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (\(sourceBuilds.joined(separator: ","))); runOnlyForDeploymentPostprocessing = 0; };",
    "\(id(6)) = {isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (\(id(306))); runOnlyForDeploymentPostprocessing = 0; };",
    "\(id(7)) = {isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = (\(id(301)), \(id(303)), \(id(310))); runOnlyForDeploymentPostprocessing = 0; };",
    "\(id(8)) = {isa = PBXCopyFilesBuildPhase; buildActionMask = 2147483647; dstPath = \"\"; dstSubfolderSpec = 13; files = (\(id(506))); name = \"Embed Foundation Extensions\"; runOnlyForDeploymentPostprocessing = 0; };",
    "\(id(501)) = {isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = HarmonyWidgets/Info.plist; sourceTree = SOURCE_ROOT; };",
    "\(id(502)) = {isa = PBXFileReference; lastKnownFileType = text.plist.entitlements; path = HarmonyWidgets/HarmonyWidgets.entitlements; sourceTree = SOURCE_ROOT; };",
    "\(id(505)) = {isa = PBXFileReference; explicitFileType = \"wrapper.app-extension\"; path = HarmonyWidgets.appex; sourceTree = BUILT_PRODUCTS_DIR; };",
    "\(id(506)) = {isa = PBXBuildFile; fileRef = \(id(505)); settings = {ATTRIBUTES = (RemoveHeadersOnCopy, ); }; };",
    "\(id(507)) = {isa = XCSwiftPackageProductDependency; package = \(id(400)); productName = HarmonyCore; };",
    "\(id(508)) = {isa = PBXBuildFile; productRef = \(id(507)); };",
    "\(id(510)) = {isa = PBXGroup; children = (\((widgetRefs + [id(501), id(502)]).joined(separator: ","))); name = HarmonyWidgets; sourceTree = \"<group>\"; };",
    "\(id(511)) = {isa = PBXNativeTarget; buildConfigurationList = \(id(520)); buildPhases = (\(id(514)), \(id(515))); buildRules = (); dependencies = (); name = HarmonyWidgets; packageProductDependencies = (\(id(507))); productName = HarmonyWidgets; productReference = \(id(505)); productType = \"com.apple.product-type.app-extension\"; };",
    "\(id(512)) = {isa = PBXContainerItemProxy; containerPortal = \(id(1)); proxyType = 1; remoteGlobalIDString = \(id(511)); remoteInfo = HarmonyWidgets; };",
    "\(id(513)) = {isa = PBXTargetDependency; target = \(id(511)); targetProxy = \(id(512)); };",
    "\(id(514)) = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (\(widgetBuilds.joined(separator: ","))); runOnlyForDeploymentPostprocessing = 0; };",
    "\(id(515)) = {isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (\(id(508))); runOnlyForDeploymentPostprocessing = 0; };",
    "\(id(520)) = {isa = XCConfigurationList; buildConfigurations = (\(id(521)), \(id(522))); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; };",
    "\(id(10)) = {isa = XCConfigurationList; buildConfigurations = (\(id(12)), \(id(13))); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; };",
    "\(id(11)) = {isa = XCConfigurationList; buildConfigurations = (\(id(14)), \(id(15))); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; };",
]
for (index, name) in ["Debug", "Release"].enumerated() {
    let projectSettings =
        "CLANG_ENABLE_MODULES = YES; SDKROOT = iphoneos; IPHONEOS_DEPLOYMENT_TARGET = 27.0; SWIFT_VERSION = 5.0; SWIFT_OPTIMIZATION_LEVEL = \"\(index == 0 ? "-Onone" : "-O")\"; DEBUG_INFORMATION_FORMAT = \"\(index == 0 ? "dwarf" : "dwarf-with-dsym")\"; \(index == 0 ? "SWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG;" : "")"
    // SIRI is what only works with the Siri entitlement, or needs Xcode to build. Without the entitlement,
    // asking for permission to use Siri stops the app.
    let appSettings =
        "ASSETCATALOG_COMPILER_APPICON_NAME = HarmonyIcon; ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME = AccentColor; SWIFT_ACTIVE_COMPILATION_CONDITIONS = \"$(inherited) SIRI\"; CODE_SIGN_ENTITLEMENTS = Harmony.entitlements; CODE_SIGN_STYLE = Automatic; CURRENT_PROJECT_VERSION = \(buildNumber); GENERATE_INFOPLIST_FILE = YES; INFOPLIST_FILE = Harmony/Info.plist; MARKETING_VERSION = \(appVersion); PRODUCT_BUNDLE_IDENTIFIER = app.harmony.music; PRODUCT_NAME = \"$(TARGET_NAME)\"; TARGETED_DEVICE_FAMILY = \"1,2\"; LD_RUNPATH_SEARCH_PATHS = \"$(inherited) @executable_path/Frameworks\"; INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad = \"UIInterfaceOrientationPortrait UIInterfaceOrientationPortraitUpsideDown UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight\"; INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone = \"UIInterfaceOrientationPortrait UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight\";"
    objects.append(
        "\(id(12 + index)) = {isa = XCBuildConfiguration; buildSettings = {\(projectSettings)}; name = \(name); };")
    objects.append(
        "\(id(14 + index)) = {isa = XCBuildConfiguration; buildSettings = {\(appSettings)}; name = \(name); };")
    let widgetSettings =
        "APPLICATION_EXTENSION_API_ONLY = YES; CODE_SIGN_ENTITLEMENTS = HarmonyWidgets/HarmonyWidgets.entitlements; CODE_SIGN_STYLE = Automatic; CURRENT_PROJECT_VERSION = \(buildNumber); GENERATE_INFOPLIST_FILE = YES; INFOPLIST_FILE = HarmonyWidgets/Info.plist; MARKETING_VERSION = \(appVersion); PRODUCT_BUNDLE_IDENTIFIER = app.harmony.music.HarmonyWidgets; PRODUCT_NAME = \"$(TARGET_NAME)\"; SKIP_INSTALL = YES; TARGETED_DEVICE_FAMILY = \"1,2\"; LD_RUNPATH_SEARCH_PATHS = \"$(inherited) @executable_path/Frameworks @executable_path/../../Frameworks\";"
    objects.append(
        "\(id(521 + index)) = {isa = XCBuildConfiguration; buildSettings = {\(widgetSettings)}; name = \(name); };")
}
try fm.createDirectory(atPath: "Harmony.xcodeproj", withIntermediateDirectories: true)
let project =
    "// !$*UTF8*$!\n{archiveVersion = 1; classes = {}; objectVersion = 56; objects = {\n"
    + objects.joined(separator: "\n") + "\n}; rootObject = \(id(1)); }\n"
try project.write(toFile: "Harmony.xcodeproj/project.pbxproj", atomically: true, encoding: .utf8)
let schemeDir = "Harmony.xcodeproj/xcshareddata/xcschemes"
try fm.createDirectory(atPath: schemeDir, withIntermediateDirectories: true)
let reference =
    "<BuildableReference BuildableIdentifier=\"primary\" BlueprintIdentifier=\"\(id(4))\" BuildableName=\"Harmony.app\" BlueprintName=\"Harmony\" ReferencedContainer=\"container:Harmony.xcodeproj\"/>"
let scheme = """
    <?xml version="1.0" encoding="UTF-8"?>
    <Scheme LastUpgradeVersion="2700" version="1.3">
    <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">\(reference)</BuildActionEntry></BuildActionEntries></BuildAction>
    <TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES"><Testables/></TestAction>
    <LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0">\(reference)</BuildableProductRunnable></LaunchAction>
    <ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES"><BuildableProductRunnable runnableDebuggingMode="0">\(reference)</BuildableProductRunnable></ProfileAction>
    <AnalyzeAction buildConfiguration="Debug"/>
    <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
    </Scheme>
    """
try scheme.write(toFile: schemeDir + "/Harmony.xcscheme", atomically: true, encoding: .utf8)
print("Generated Harmony.xcodeproj with \(sources.count) app and \(widgetSources.count) widget Swift files.")
