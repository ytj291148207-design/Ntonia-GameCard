from pathlib import Path
import plistlib,subprocess,sys

def check(root):
    lib = Path(root)/'Library'
    tweak = lib/'MobileSubstrate/DynamicLibraries/ScreenshotTools.dylib'
    prefs = lib/'PreferenceBundles/ScreenshotToolsSettings.bundle'
    cc = lib/'ControlCenter/Bundles/ScreenshotToolsCC.bundle'
    def plist(p): return plistlib.loads(p.read_bytes())
    targets = plist(tweak.with_suffix('.plist'))['Filter']['Bundles']
    assert set(targets) == {'com.apple.springboard','com.apple.ScreenshotServicesService'}, targets
    entry = plist(lib/'PreferenceLoader/Preferences/ScreenshotTools.plist')['entry']
    info = plist(prefs/'Info.plist')
    assert entry['bundle'] == info['CFBundleExecutable'] == 'ScreenshotToolsSettings'
    assert entry['detail'] == info['NSPrincipalClass'] == 'ScreenshotToolsSettingsController'
    assert plist(cc/'Info.plist')['NSPrincipalClass'] == 'STScreenshotToolsCCModule'
    assert (lib/'Application Support/ScreenshotTools').is_dir()
    for file, tokens in [(tweak,['STDeviceFrameEnabled','STSideBySideEnabled','STSquarePreviewEnabled','currentScreenshotView','prepareForFullscreenExperience','_updateScreenshotsViewTransform','action.deviceframe.v2','action.sidebyside','deviceFrame:','STActiveFrame','applyOnce:','active.stf','result.customsaved','result.builtinsaved','CIPerspectiveTransform','left_top','template_width','template_height','PHAssetChangeRequest','SSSScreenshotsViewController','SSScreenshotsWindowRootViewController','套壳','左右拼图']),
                         (prefs/'ScreenshotToolsSettings',['ScreenshotToolsSettingsController','STDeviceFrameEnabled','STSideBySideEnabled','toggleChanged:','正方形截图预览','STSquarePreviewEnabled','套壳选择','STFrameLibraryController','STFrameEditor','导入 ZIP 素材包','importArchive:','archive_read_open_filename','STZipListFile','STZipExtractFile','active.stf','template_width','right_bottom','JSON 单屏（single）','CIPerspectiveTransform','exportCFG','STActiveFrame','frame.cfg', '显示套壳按键','显示左右拼图按键']),
                         (cc/'ScreenshotToolsCC',['STScreenshotToolsCCModule','STSideBySideEnabled'])]:
        data = file.read_bytes()
        for token in tokens:
            assert token.encode() in data or token.encode('utf-16le') in data, (file,token)
        if sys.platform == 'darwin': subprocess.run(['lipo',str(file),'-verify_arch','arm64','arm64e'],check=True)
    print(root, 'verified: JSON CFG and ZIP, both actions, switches, preference controller, photo writer, host filters and CC')

if __name__ == '__main__':
    for package in sys.argv[1:]: check(package)
