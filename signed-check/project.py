"""Generate a standalone XCTest UI target, with no build target for the app."""
from pathlib import Path
import plistlib,sys,os
root=Path(os.environ['CHECK_ROOT'])
project=root/'SignedUI.xcodeproj'
target='SignedUI'
def uid(n): return '%024X'%n
def config(settings):
    return dict(isa='XCBuildConfiguration',name='Debug',buildSettings=settings)
def configs(n):
    return dict(isa='XCConfigurationList',buildConfigurations=[uid(n)],defaultConfigurationIsVisible='0',defaultConfigurationName='Debug')
def phase(name,files):
    return dict(isa='PBX'+name+'BuildPhase',buildActionMask='2147483647',files=[uid(n) for n in files],runOnlyForDeploymentPostprocessing='0')
def generate():
    data={
      1:dict(isa='PBXProject',attributes={'LastUpgradeCheck':'2600'},buildConfigurationList=uid(2),compatibilityVersion='Xcode 14.0',developmentRegion='en',knownRegions=['en','Base'],mainGroup=uid(4),productRefGroup=uid(5),projectDirPath='',projectRoot='',targets=[uid(6)]),
      2:configs(3),
      3:config(dict(SDKROOT='macosx',SUPPORTED_PLATFORMS='macosx',MACOSX_DEPLOYMENT_TARGET='14.0',SWIFT_VERSION='5.0',SWIFT_OPTIMIZATION_LEVEL='-Onone',CLANG_ENABLE_MODULES='YES')),
      4:dict(isa='PBXGroup',children=[uid(12),uid(5)],sourceTree='<group>'),
      5:dict(isa='PBXGroup',children=[uid(10)],name='Products',sourceTree='<group>'),
      6:dict(isa='PBXNativeTarget',buildConfigurationList=uid(7),buildPhases=[uid(9),uid(11),uid(14)],buildRules=[],dependencies=[],name=target,productName=target,productReference=uid(10),productType='com.apple.product-type.bundle.ui-testing'),
      7:configs(8),
      8:config(dict(GENERATE_INFOPLIST_FILE='YES',PRODUCT_NAME=target,PRODUCT_BUNDLE_IDENTIFIER='com.irspeedy.signedchecks',CODE_SIGN_IDENTITY='-',CURRENT_PROJECT_VERSION='1',MARKETING_VERSION='1.0',SWIFT_VERSION='5.0')),
      9:phase('Sources',[13]),
      10:dict(isa='PBXFileReference',explicitFileType='wrapper.cfbundle',includeInIndex='0',path=target+'.xctest',sourceTree='BUILT_PRODUCTS_DIR'),
      11:phase('Frameworks',[]),
      12:dict(isa='PBXFileReference',lastKnownFileType='sourcecode.swift',path='Test.swift',sourceTree='<group>'),
      13:dict(isa='PBXBuildFile',fileRef=uid(12)),
      14:phase('Resources',[])
    }
    folder=project/'xcshareddata/xcschemes'
    folder.mkdir(parents=True)
    (project/'project.pbxproj').write_bytes(plistlib.dumps({'archiveVersion':'1','classes':{},'objectVersion':'56','rootObject':uid(1),'objects':{uid(k):v for k,v in data.items()}}))
    ref=f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{uid(6)}" BuildableName="SignedUI.xctest" BlueprintName="SignedUI" ReferencedContainer="container:SignedUI.xcodeproj"/>'
    (folder/'SignedUI.xcscheme').write_text(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2600" version="1.7">
<BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries>
<BuildActionEntry buildForTesting="YES" buildForRunning="NO" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="NO">{ref}</BuildActionEntry>
</BuildActionEntries></BuildAction>
<TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.PosixSpawn" shouldUseLaunchSchemeArgsEnv="NO">
<Testables><TestableReference skipped="NO" parallelizable="NO">{ref}</TestableReference></Testables>
</TestAction></Scheme>''')
    source=Path('signed-check/Driver.swift').read_text()
    (root/'Test.swift').write_text(source.replace('CHECK_ROOT_PATH',str(root)).replace('INSTALLED_APP_PATH',os.environ['APP_PATH']))
def setup():
    files=list((root/'Build/Build/Products').glob('*.xctestrun'))
    assert len(files)==1
    data=plistlib.loads(files[0].read_bytes())
    if 'TestConfigurations' in data:
        tests=data['TestConfigurations'][0]['TestTargets']
    else:
        tests=[v for k,v in data.items() if not k.startswith('__')]
    assert len(tests)==1
    t=tests[0]
    t['UITargetAppPath']=os.environ['APP_PATH']
    t['UITargetAppBundleIdentifier']='com.irspeedy.client.mac'
    t['SystemAttachmentLifetime']='deleteOnSuccess'
    t['UserAttachmentLifetime']='deleteOnSuccess'
    t['ScreenCaptureFormat']='none'
    files[0].write_bytes(plistlib.dumps(data))
if __name__=='__main__':
    if len(sys.argv)>1: setup()
    else: generate()
