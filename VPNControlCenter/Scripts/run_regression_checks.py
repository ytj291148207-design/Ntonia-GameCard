#!/usr/bin/env python3
"""Executable policy tests + wiring regressions. Not a device/UIKit runtime test."""
import json, os, pathlib, re, shutil, subprocess, sys, tempfile
ROOT = pathlib.Path(__file__).resolve().parents[1]
source = (ROOT/'Sources/BCVContentViewController.m').read_text()
header = (ROOT/'Sources/BCVContentViewController.h').read_text()
tile = (ROOT/'Sources/BCVTileView.m').read_text()
checks = []

def check(label, condition):
    if not condition:
        raise AssertionError(label)
    checks.append(label)

def method(name, text=source):
    start = re.search(r'^- \([^\n]+\)'+re.escape(name)+r'(?=[: {])', text, re.M)
    if not start:
        raise AssertionError('Missing method: '+name)
    rest = text[start.start():]
    end = re.search(r'\n(?:- |@end)', rest)
    return rest[:end.start()] if end else rest

compact, host = source.split('@implementation BCVContentViewController', 1)
check('Native controller isolated by UIKit child containment',
      '@interface BCVContentViewController : UIViewController' in header and
      '@interface BCVCompactButtonController : CCUIButtonModuleViewController' in source and
      all(x in host for x in ('addChildViewController:', 'didMoveToParentViewController:',
                              'addSubview:_compactController.view')))
check('Native root never replaced after superclass load',
      'self.view =' not in compact and 'self.view =' not in method('viewDidLoad',host))
check('Single explicit TouchUpInside route, no private tap-selector dependency',
      compact.count('@selector(bcv_primaryAction:forEvent:)') == 1 and
      'UIControlEventTouchUpInside | UIControlEventPrimaryActionTriggered' in compact and
      'forControlEvents:UIControlEventTouchUpInside];' in compact and
      'buttonTapped:' not in source and 'UITapGestureRecognizer' not in source)
check('Gesture-only press feedback cannot invoke VPN switch',
      'bcv_tileTapped' not in compact and
      'self.activationHandler()' not in method('bcv_touchDown',compact) and
      'self.activationHandler()' not in method('bcv_touchReleased',compact))
check('Glyph never intercepts touches or autoresizes to expanded bounds',
      '_tileView.userInteractionEnabled = YES' not in source and
      '_animatedGlyph.userInteractionEnabled = YES' not in source and
      '_tileView.autoresizingMask' not in source and
      '_tileView.frame = self.buttonView.bounds' not in source)
check('Tap gated by production presentation policy',
      'BCVCompactMayActivate' in method('bcv_tileTapped'))
check('Layout uses cached compact geometry and visibility gate',
      all(x in method('bcv_layoutCompactController') for x in
          ('BCVCompactSideForLayout', 'BCVCompactMayBeVisible', 'compact.hidden = !visible',
           'compact.userInteractionEnabled = visible')))
check('No compact reveal or timer fallback during will-collapse',
      '_tileView.alpha' not in method('willTransitionToExpandedContentMode') and
      'dispatch_after' not in method('willTransitionToExpandedContentMode') and
      'BCVPresentationCollapsing' in method('willTransitionToExpandedContentMode'))
check('Completion uses actual final mode, including cancelled transitions',
      '_bcvExpanded = didTransition;' in method('didTransitionToExpandedContentMode') and
      'BCVPresentationExpanded : BCVPresentationCompact' in method('didTransitionToExpandedContentMode'))
check('Transitional panel keeps safe expanded geometry, including initial construction',
      'BCVSafePanelLayout' in method('bcv_panelFrameForBounds') and
      'bcv_panelFrameForBounds:self.view.bounds' in method('viewDidLayoutSubviews',host) and
      'initWithFrame:[self bcv_panelFrameForBounds:self.view.bounds]' in method('bcv_buildPanel'))
completion = method('didTransitionToExpandedContentMode')
check('Dismissed, unsolicited and duplicate did callbacks cannot reopen panel',
      completion.index('BCVMayFinishTransition(_ccVisible, _awaitingTransitionCompletion)') <
      completion.index('_bcvExpanded = didTransition;') and
      '_awaitingTransitionCompletion = NO;' in completion and
      '_awaitingTransitionCompletion = NO;' in method('bcv_ccBecameHidden'))
check('Only a visible will registers a new pending completion',
      method('willTransitionToExpandedContentMode').index('if (!_ccVisible) return;') <
      method('willTransitionToExpandedContentMode').index('_awaitingTransitionCompletion = YES;'))
check('CC dismissal resets panel, mode, press and stale callbacks together',
      all(x in method('bcv_ccBecameHidden') for x in
          ('BCVPresentationCompact', '_panelView.hidden = YES', 'setPressed:NO',
           '_contentToken++', '_transitionToken++', 'bcv_layoutCompactController')))
check('No permanent dependency on ancestor gesture recognizers',
      'requireGestureRecognizerToFail:' not in source and
      'gesture.enabled && ![_blockedAncestorPans containsObject:gesture]' in source)
check('Real indicator gutter and explicit content width constraints',
      all(x in source for x in ('BCVListIndicatorGutter', 'constant:-BCVListIndicatorGutter',
          'automaticallyAdjustsScrollIndicatorInsets = NO',
          'contentLayoutGuide.widthAnchor constraintEqualToAnchor:_scrollView.frameLayoutGuide.widthAnchor')))
check('Native selection is driven by actual VPN state',
      '_compactController.selected = connected;' in method('bcv_updateHeaderWithConnected') and
      'MTMaterialView' not in tile)
check('All vector animation layers preserved',
      all(x in tile for x in ('_orbitTrack', '_pulseRing', '_cometLayer', '_globeFill', '_globe')))
check('Custom glyph instructions bundled and PNG opt-in only',
      (ROOT/'Resources/CustomGlyph-README.md').is_file() and
      not (ROOT/'Resources/CustomGlyph.png').exists())
check('Custom PNG alpha drives a mask, not an uncoloured original image',
      '_customGlobeLayer.mask = _customGlobeMask;' in method('bcv_commonInit',tile) and
      '_customGlobeMask.contentsGravity = kCAGravityResizeAspect;' in method('bcv_commonInit',tile) and
      '_customGlobeMask.contents = (__bridge id)image.CGImage;' in method('reloadCustomGlyphIfNeeded',tile) and
      '_customGlobeLayer.contents =' not in tile)
check('Mask geometry is local to the custom globe, not its parent',
      '_customGlobeMask.frame = _customGlobeLayer.bounds;' in method('bcv_rebuildPaths',tile) and
      '_customGlobeMask.frame = _customGlobeLayer.frame' not in tile)
palette = method('bcv_applyColorsAnimated',tile)
check('Vector and PNG use independent actual-state ON/OFF inks',
      'UIColor *vectorInk = on ? _vectorOnColor : _vectorOffColor;' in palette and
      'UIColor *pngInk = on ? _glyphOnColor : _glyphOffColor;' in palette and
      'BCVSetLayerValue(_globe, @"strokeColor", BCVCGColor(vectorInk.CGColor), animated, 0.32);' in palette and
      'BCVSetLayerValue(_customGlobeLayer, @"backgroundColor", BCVCGColor(pngInk.CGColor), animated, 0.32);' in palette)
check('Vector fill multiplies selected alpha and leaves disconnected fill transparent',
      'on ? BCVColorWithRelativeAlpha(vectorInk, 0.10) : [UIColor clearColor]' in palette)
check('Persistent orbit keeps original state ink independently of vector and PNG colors',
      'UIColor *stateInk = on' in palette and
      '[stateInk colorWithAlphaComponent:busy ? 0.85 : 0.52]' in palette and
      'BCVSetLayerValue(_orbitTrack, @"strokeColor", BCVCGColor(ringColor.CGColor), animated, 0.28);' in palette and
      '[vectorInk colorWithAlphaComponent:' not in palette and
      '[pngInk colorWithAlphaComponent:' not in palette)
check('Globe ink depends on actual connection, never on optimistic target',
      'BOOL on = _connected;' in palette and '_targetOn' not in palette and
      'colorWithRed:0.04 green:0.40 blue:0.98 alpha:1.0' in palette and
      'colorWithWhite:1.0 alpha:0.95' in palette)
check('Hot reload keeps current colour and fallback restores vector layers',
      '_customGlobeLayer.backgroundColor' not in method('reloadCustomGlyphIfNeeded',tile) and
      all(x in method('reloadCustomGlyphIfNeeded',tile) for x in
          ('_customGlobeLayer.hidden = (image == nil);', '_globe.hidden = (image != nil);',
           '_globeFill.hidden = (image != nil);')))
check('State recolouring and layout do not read or regenerate PNG bitmaps',
      all(x not in palette+method('layoutSubviews',tile)+method('bcv_rebuildPaths',tile) for x in
          ('BCVReadCustomPNG(', 'reloadCustomGlyphIfNeeded', 'CGImageSourceCreate', 'UIGraphics')))
appearance = (ROOT/'Sources/BCVAppearance.m').read_text()
settings = (ROOT/'Sources/BCVAppearanceSettingsController.m').read_text()
import plistlib
info = plistlib.loads((ROOT/'Resources/Info.plist').read_bytes())
check('CCSupport Settings detail controller wired without replacing module principal',
      info.get('CCSPreferencesRootListController') == 'BCVAppearanceSettingsController' and
      info.get('NSPrincipalClass') == 'BCVModule' and
      'Preferences' in (ROOT/'Makefile').read_text())
appearance_keys = ('BCVCometSizeKey','BCVCometColorKey','BCVRippleSizeKey','BCVRippleColorKey',
                   'BCVGlyphSizeKey','BCVGlyphOnColorKey','BCVGlyphOffColorKey',
                   'BCVVectorSizeKey','BCVVectorOnColorKey','BCVVectorOffColorKey')
check('All ten appearance keys used by Settings, backend and tile',
      all(key in settings and key in tile and key in appearance for key in appearance_keys))
legacy_values = {'BCVCometSizeKey':'cometSize', 'BCVCometColorKey':'cometColor',
                 'BCVRippleSizeKey':'rippleSize', 'BCVRippleColorKey':'rippleColor',
                 'BCVGlyphSizeKey':'glyphSize', 'BCVGlyphOnColorKey':'glyphOnColor',
                 'BCVGlyphOffColorKey':'glyphOffColor'}
check('Existing seven persisted keys and appearance domain stay compatible',
      all(f'String * const {key} = @"{value}";' in appearance for key,value in legacy_values.items()) and
      'BCVAppearanceDomain = @"com.brkr1.tweaks.betterccvpn.appearance";' in appearance)
defaults = re.search(r'values = @\{(.*?)\};', appearance, re.S).group(1)
default_pairs = dict(re.findall(r'(BCV\w+Key):(@1\.0|@"default")', defaults))
check('All ten default values exist with unchanged old values and safe new defaults',
      set(default_pairs) == set(appearance_keys) and
      all(value == ('@1.0' if key.endswith('SizeKey') else '@"default"') for key,value in default_pairs.items()))
mapping = method('bcv_keyForIndexPath', settings)
check('Four Settings sections map effect keys once and merge the icon body into one control',
      'numberOfSectionsInTableView:(UITableView *)tableView { return 4; }' in settings and
      '(section == 0 || section == 3) ? 3 : 2' in settings and
      all(mapping.count(key) == 1 for key in ('BCVCometSizeKey','BCVCometColorKey',
          'BCVRippleSizeKey','BCVRippleColorKey','BCVVectorSizeKey','BCVVectorOnColorKey','BCVVectorOffColorKey')) and
      all(token in settings for token in ('BCVVectorSizeKey, BCVGlyphSizeKey',
          'BCVVectorOnColorKey, BCVGlyphOnColorKey','BCVVectorOffColorKey, BCVGlyphOffColorKey')) and
      '全部 10 项' in settings)
check('Vector and PNG scales share 50-150 percent range while effects retain 50-200 percent',
      '([key isEqualToString:BCVGlyphSizeKey] || [key isEqualToString:BCVVectorSizeKey]) ? 1.5 : 2.0' in appearance and
      'cell.slider.maximumValue = path.section == 0 ? 1.50f : 2.00f;' in settings and
      'roundf(value * 20.0f) / 20.0f' in settings)
check('Icon body folder opens in Filza with a copy-path fallback',
      'filza://view' in settings and
      '/var/mobile/Library/Preferences/com.brkr1.tweaks.betterccvpn' in settings and
      'bcv_showFilzaMissing' in settings and
      'UIPasteboard.generalPasteboard.string = folder' in settings and
      'bundleForClass:[BCVAppearanceSettingsController class]' in settings)
check('Filza failure prompt only after explicit openURL failure',
      'applicationState == UIApplicationStateActive' not in settings and
      'openURL:viewURL options:@{} completionHandler:^(BOOL success)' in settings and
      'openURL:fallbackURL options:@{} completionHandler:^(BOOL fallbackSuccess)' in settings and
      'BOOL installed = [application canOpenURL:viewURL];' in settings and
      'if (success || installed) return;' in settings)
check('Section captions get explicit multiline height so descriptions cannot overlap',
      'heightForFooterInSection:(NSInteger)section' in settings and
      'boundingRectWithSize:CGSizeMake(maxWidth, CGFLOAT_MAX)' in settings and
      'preferredMaxLayoutWidth' in settings)
check('No data-source title strings beside custom header/footer views',
      'titleForHeaderInSection' not in settings and
      'titleForFooterInSection' not in settings and
      'section-header' in settings and 'section-footer' in settings)
check('Slider row is title, slider, percentage with narrower card background',
      'initWithArrangedSubviews:@[_heading, _slider, _percentage]' in settings and
      'background.backgroundInsets = NSDirectionalEdgeInsetsMake(0, 10, 0, 10);' in settings)
cell_theme = settings.split('@implementation BCVAppearanceCell',1)[1].split('@end',1)[0]
check('Cards explicitly own dynamic background, content and selected-state colors',
      all(token in cell_theme for token in ('UIBackgroundConfiguration listGroupedCellConfiguration',
          'UIColor.tertiarySystemGroupedBackgroundColor', 'UIColor.secondarySystemGroupedBackgroundColor',
          'self.backgroundConfiguration = background;', 'self.backgroundColor = fill;',
          'self.contentView.backgroundColor = fill;', 'setHighlighted:', 'setSelected:',
          'didMoveToWindow', 'prepareForReuse', 'traitCollectionDidChange:')) and
      'resolvedColorWithTraitCollection:' not in settings and 'overrideUserInterfaceStyle =' not in settings)
check('Settings table and label colors refresh together without forcing appearance',
      'label.highlightedTextColor = color;' in settings and
      '[self bcv_applyTableTheme];' in settings and
      'UIColor.systemGroupedBackgroundColor' in method('bcv_applyTableTheme',settings) and
      'UITableViewDataSource, UITableViewDelegate' in settings and
      '@interface BCVAppearanceTableAdapter : NSObject' in settings)
check('Settings keeps alpha selection, touch-cancel save, material help and honest failure text',
      'supportsAlpha = YES;' in settings and 'UIControlEventTouchCancel | UIControlEventEditingDidEnd' in settings and
      'PNG 安装与使用说明' in settings and '无法确认设置是否已写入磁盘' in settings)
check('Persistence reads precise scope and rejects inherited global defaults',
      appearance.count('CFPreferencesCopyValue(') == 2 and
      'CFPreferencesCopyAppValue(' not in appearance and
      'kCFPreferencesCurrentUser, kCFPreferencesAnyHost' in appearance)
check('Cross-process notifications and fallback on restored display are wired',
      'CFNotificationCenterGetDarwinNotifyCenter()' in appearance and
      'BCVAppearanceDidChangeNotification' in tile and
      'bcv_reloadAppearanceIfNeeded' in method('setMotionEnabled',tile) and
      'bcv_reloadAppearanceIfNeeded' in method('didMoveToWindow',tile))
check('No disk preferences reads from layout or path construction',
      all(x not in method('layoutSubviews',tile)+method('bcv_rebuildPaths',tile) for x in
          ('BCVAppearanceValues(', 'BCVAppearanceReload(', 'CFPreferences')))
cc = os.environ.get('CC') or shutil.which('clang') or shutil.which('cc')
if not cc:
    raise RuntimeError('A C compiler is required for executable regression tests')
with tempfile.TemporaryDirectory() as tmp:
    binary = pathlib.Path(tmp)/'presentation-test'
    subprocess.run([cc,'-std=c11','-Wall','-Wextra','-Werror','-ISources',
                    'Tests/presentation_policy_test.c','-lm','-o',str(binary)],cwd=ROOT,check=True)
    executed = subprocess.check_output([str(binary)],text=True).strip()
    appearance_binary = pathlib.Path(tmp)/'appearance-test'
    subprocess.run([cc,'-std=c11','-Wall','-Wextra','-Werror','-fsanitize=undefined','-ISources',
                    'Tests/appearance_validation_test.c','-lm','-o',str(appearance_binary)],cwd=ROOT,check=True)
    appearance_executed = subprocess.check_output([str(appearance_binary)],text=True).strip()
report = {'device_tested':False,'uikit_runtime_tested':False,
          'appearance_production_c_executed':True,'appearance_result':appearance_executed,
          'production_c_policy_executed':True,'policy_test_result':executed,
          'source_wiring_checks':checks}
if len(sys.argv)>1:
    out = pathlib.Path(sys.argv[1]); out.parent.mkdir(parents=True,exist_ok=True)
    out.write_text(json.dumps(report,ensure_ascii=False,indent=2)+'\n')
print(executed)
print(appearance_executed)
print(f'PASS: {len(checks)} source-wiring regression checks (not a device interaction test).')
