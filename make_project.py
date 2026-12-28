from pathlib import Path
p=Path('TrailMap.xcodeproj'); p.mkdir(exist_ok=True)
files=['TrailMapApp.swift','Geo.swift','Library.swift','MapCanvas.swift','Assets.xcassets','Samples','OfflinePacks.swift']
def uid(n): return f'{n:024X}'
objects=[]
def obj(n,s): objects.append(f'{uid(n)} = {{ {s} }};')
for i,f in enumerate(files):
 typ='sourcecode.swift' if f.endswith('.swift') else ('folder' if f == 'Samples' else 'folder.assetcatalog')
 refpath = 'TrailMap/' + f if f == 'Samples' else f
 tree = 'SOURCE_ROOT' if f == 'Samples' else '<group>'
 obj(10+i,f'isa = PBXFileReference; lastKnownFileType = {typ}; path = "{refpath}"; sourceTree = "{tree}";')
 obj(20+i,f'isa = PBXBuildFile; fileRef = {uid(10+i)};')
obj(30,'isa = PBXFileReference; explicitFileType = wrapper.application; path = TrailMap.app; sourceTree = BUILT_PRODUCTS_DIR;')
obj(31,f'isa = PBXGroup; children = ({uid(32)}, {uid(33)}); sourceTree = "<group>";')
objs_in_app_group = [10, 11, 12, 13, 14, 16]
obj(32,'isa = PBXGroup; children = ('+', '.join(uid(i) for i in objs_in_app_group)+'); path = TrailMap; sourceTree = "<group>";')
obj(33,f'isa = PBXGroup; children = ({uid(30)}); name = Products; sourceTree = "<group>";')
source_build_files = [20, 21, 22, 23, 26]
obj(34,'isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ('+', '.join(uid(i) for i in source_build_files)+'); runOnlyForDeploymentPostprocessing = 0;')
obj(35,f'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ({uid(24)}, {uid(25)}); runOnlyForDeploymentPostprocessing = 0;')
obj(36,'isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;')
obj(37,f'isa = PBXNativeTarget; buildConfigurationList = {uid(40)}; buildPhases = ({uid(34)}, {uid(36)}, {uid(35)}); buildRules = (); dependencies = (); name = TrailMap; productName = TrailMap; productReference = {uid(30)}; productType = "com.apple.product-type.application";')
obj(38,f'isa = PBXProject; attributes = {{ LastUpgradeCheck = 2600; }}; buildConfigurationList = {uid(41)}; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; hasScannedForEncodings = 0; knownRegions = (en, Base); mainGroup = {uid(31)}; productRefGroup = {uid(33)}; projectDirPath = ""; projectRoot = ""; targets = ({uid(37)});')
for n in [40,41]:
 obj(n,f'isa = XCConfigurationList; buildConfigurations = ({uid(n+10)}, {uid(n+20)}); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;')
settings='''PRODUCT_BUNDLE_IDENTIFIER = com.jlampertius.TrailMap; PRODUCT_NAME = TrailMap; CURRENT_PROJECT_VERSION = 5; MARKETING_VERSION = 0.5; SWIFT_VERSION = 5.0; SWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG; ENABLE_TESTABILITY = YES; IPHONEOS_DEPLOYMENT_TARGET = 26.0; SDKROOT = iphoneos; TARGETED_DEVICE_FAMILY = 1; GENERATE_INFOPLIST_FILE = YES; INFOPLIST_KEY_CFBundleDisplayName = TrailMap; INFOPLIST_KEY_NSLocationWhenInUseUsageDescription = "TrailMap uses your location to show your position on offline maps."; INFOPLIST_KEY_UIFileSharingEnabled = YES; INFOPLIST_KEY_LSSupportsOpeningDocumentsInPlace = YES; ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon; CODE_SIGN_STYLE = Automatic; DEVELOPMENT_TEAM = UHU3Y7536W; INFOPLIST_FILE = TrailMap/Info.plist; ALWAYS_SEARCH_USER_PATHS = NO;'''
for n,name in [(50,'Debug'),(60,'Release')]:
 effective = settings if name == 'Debug' else settings.replace('SWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG;', '').replace('ENABLE_TESTABILITY = YES;', '')
 obj(n,f'isa = XCBuildConfiguration; buildSettings = {{ {effective} }}; name = {name};')
for n,name in [(51,'Debug'),(61,'Release')]:
 obj(n,f'isa = XCBuildConfiguration; buildSettings = {{ IPHONEOS_DEPLOYMENT_TARGET = 26.0; SDKROOT = iphoneos; }}; name = {name};')
# configuration lists use 50/60 for target, 51/61 for project
objects=[x.replace(uid(51)+', '+uid(61),uid(51)+', '+uid(61)) for x in objects]
objects=[x.replace(f'{uid(50)}, {uid(60)}',f'{uid(51)}, {uid(61)}') if x.startswith(uid(41)+' =') else x for x in objects]
# UI tests run against the actual application in the simulator.
obj(100, 'isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Tests/TrailMapUITests.swift; sourceTree = SOURCE_ROOT;')
obj(101, 'isa = PBXBuildFile; fileRef = ' + uid(100) + ';')
obj(102, 'isa = PBXFileReference; explicitFileType = wrapper.cfbundle; path = TrailMapUITests.xctest; sourceTree = BUILT_PRODUCTS_DIR;')
obj(103, 'isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (' + uid(101) + '); runOnlyForDeploymentPostprocessing = 0;')
obj(104, 'isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;')
obj(105, 'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;')
obj(106, f'isa = PBXNativeTarget; buildConfigurationList = {uid(107)}; buildPhases = ({uid(103)}, {uid(104)}, {uid(105)}); buildRules = (); dependencies = ({uid(108)}); name = TrailMapUITests; productName = TrailMapUITests; productReference = {uid(102)}; productType = "com.apple.product-type.bundle.ui-testing";')
obj(107, f'isa = XCConfigurationList; buildConfigurations = ({uid(110)}, {uid(111)}); defaultConfigurationIsVisible = 0; defaultConfigurationName = Debug;')
obj(108, f'isa = PBXTargetDependency; target = {uid(37)}; targetProxy = {uid(109)};')
obj(109, f'isa = PBXContainerItemProxy; containerPortal = {uid(38)}; proxyType = 1; remoteGlobalIDString = {uid(37)}; remoteInfo = TrailMap;')
for n, name in [(110,'Debug'),(111,'Release')]:
 obj(n, f'isa = XCBuildConfiguration; buildSettings = {{ PRODUCT_BUNDLE_IDENTIFIER = com.jlampertius.TrailMapUITests; PRODUCT_NAME = TrailMapUITests; SWIFT_VERSION = 5.0; GENERATE_INFOPLIST_FILE = YES; TEST_TARGET_NAME = TrailMap; DEVELOPMENT_TEAM = UHU3Y7536W; CODE_SIGN_STYLE = Automatic; IPHONEOS_DEPLOYMENT_TARGET = 26.0; }}; name = {name};')
objects = [x.replace(f'targets = ({uid(37)});', f'targets = ({uid(37)}, {uid(106)});') for x in objects]
objects = [x.replace(f'children = ({uid(30)});', f'children = ({uid(30)}, {uid(102)});') for x in objects]
(p/'project.pbxproj').write_text('// !$*UTF8*$!\n{ archiveVersion = 1; classes = {}; objectVersion = 56; objects = {\n'+'\n'.join(objects)+'\n}; rootObject = '+uid(38)+'; }\n')
