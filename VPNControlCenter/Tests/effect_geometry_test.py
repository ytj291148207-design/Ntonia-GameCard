#!/usr/bin/env python3
"""Source-wired arithmetic regression; NOT UIKit/Core Animation rendering."""
import json
import math
import pathlib
import re

source = (pathlib.Path(__file__).resolve().parents[1] / 'Sources/BCVTileView.m').read_text()

def constant(name):
    match = re.search(r'static const CGFloat ' + name + r' = ([0-9.]+);', source)
    assert match, name
    return float(match.group(1))

def section(start, end):
    return source.split(start, 1)[1].split(end, 1)[0]

def wired(text, fragment):
    assert ' '.join(fragment.split()) in ' '.join(text.split()), fragment

scale = constant('kBCVEffectSizeScale')
ratio = constant('kBCVOrbitRadiusRatio')
minimum = constant('kBCVOrbitMinLineWidth')
line_ratio = constant('kBCVOrbitLineWidthRatio')
increase = constant('kBCVVisibleOrbitDiameterIncrease')
assert scale == 1.40 and increase == 4.0
paths = section('- (void)bcv_rebuildPaths {', '#pragma mark - 状态')
layout = section('- (void)layoutSubviews {', '- (void)bcv_rebuildPaths {')
cache = section('- (void)bcv_updateCachedAppearance {', '- (void)bcv_reloadAppearanceIfNeeded {')
notify = section('- (void)bcv_appearanceDidChange:', '#pragma mark - 可选地球素材')
colors = section('- (void)bcv_applyColorsAnimated:', '- (void)bcv_applyCometColorsAnimated:')
comet = section('- (void)bcv_applyCometColorsAnimated:', '- (void)bcv_animateCometOpacity:')
pulse = section('- (void)bcv_playSuccessPulse {', '#pragma mark - 持续动画开关')
wired(layout, '|| !CGSizeEqualToSize(_lastTileSize, bounds.size)')
wired(layout, '_lastTileSize = bounds.size;')
for formula in [
    'round(tileSide * 0.72)',
    '(MIN(tileBounds.size.width, tileBounds.size.height) * 0.5 - 5.0) / 1.05',
]:
    wired(source, formula)
for formula in [
    'CGFloat globeRadius = side * 0.209;',
    'CGFloat orbitRadius = side * kBCVOrbitRadiusRatio;',
    'CGFloat globeLineWidth = MAX(1.4, side * 0.028);',
    'CGFloat vectorLimit = MIN(MAX(0.0, orbitRadius - _orbitTrack.lineWidth - 0.5), safeRadius);',
    'CGFloat vectorScale = MIN(_vectorSize, vectorLimit / (globeRadius + globeLineWidth * 0.5));',
    'CGFloat vectorRadius = globeRadius * vectorScale;',
    '_globe.lineWidth = globeLineWidth * vectorScale;',
    '_orbitTrack.lineWidth = MAX(kBCVOrbitMinLineWidth, side * kBCVOrbitLineWidthRatio);',
    'CGFloat safeRadius = BCVEffectSafeRadius(self.bounds);',
    'CGFloat cometRoom = MAX(0.0, safeRadius - orbitRadius);',
    'CGFloat cometScale = kBCVEffectSizeScale * _cometSize;',
    'CGFloat rippleRadius = MIN(globeRadius + globeLineWidth * 0.75, safeRadius);',
    '_pulseRing.lineWidth = MIN(MAX(0.7, side * 0.017) * kBCVEffectSizeScale * _rippleSize, 2.0 * MAX(0.0, safeRadius - rippleRadius));',
    'CGFloat tailThickness = MIN(MAX(1.3, side * 0.038) * cometScale, 2.0 * cometRoom);',
    'CGFloat dotDiameter = MIN(MAX(2.3, side * 0.049) * cometScale, 2.0 * cometRoom);',
    'CGFloat coreDiameter = dotDiameter * 0.44;',
    'CGFloat haloSize = MIN(side * 0.154 * cometScale, cometRoom * M_SQRT2 / 1.28);',
    'CGFloat pngLimit = MIN(MAX(0.0, orbitRadius - _orbitTrack.lineWidth - 0.5), safeRadius * M_SQRT1_2);',
    'CGFloat pngHalfSide = MIN((globeRadius + globeLineWidth * 0.5) * _glyphSize, pngLimit);',
    '_customGlobeLayer.frame = CGRectMake(center.x - pngHalfSide, center.y - pngHalfSide, 2.0 * pngHalfSide, 2.0 * pngHalfSide);',
    '_customGlobeMask.frame = _customGlobeLayer.bounds;',
    'CGFloat rippleExtent = rippleRadius + _pulseRing.lineWidth * 0.5;',
    '_rippleScale = rippleExtent > 0.0 ? MAX(1.0, MIN(1.72 * kBCVEffectSizeScale * _rippleSize, safeRadius / rippleExtent)) : 1.0;',
    '((CABasicAnimation *)child).toValue = @(_rippleScale);',
]:
    wired(paths, formula)
for cached, key in [('_cometSize', 'BCVCometSizeKey'), ('_rippleSize', 'BCVRippleSizeKey'),
                    ('_glyphSize', 'BCVGlyphSizeKey'), ('_vectorSize', 'BCVVectorSizeKey')]:
    wired(cache, f'{cached} = [_appearanceValues[{key}] doubleValue];')
for key in ['BCVCometColorKey', 'BCVRippleColorKey', 'BCVGlyphOnColorKey', 'BCVGlyphOffColorKey',
            'BCVVectorOnColorKey', 'BCVVectorOffColorKey']:
    assert key in cache
for cached, key, fallback in [
    ('_vectorOnColor', 'BCVVectorOnColorKey', '[UIColor colorWithRed:0.04 green:0.40 blue:0.98 alpha:1.0]'),
    ('_vectorOffColor', 'BCVVectorOffColorKey', '[UIColor colorWithWhite:1.0 alpha:0.95]'),
]:
    wired(cache, f'{cached} = BCVAppearanceColor(_appearanceValues[{key}], {fallback});')
assert 'BCVAppearanceValues()' in cache and '[values copy]' in cache
assert '[self bcv_applyColorsAnimated:NO]' in cache and 'setDisableActions:YES' in cache
assert '[self bcv_updateCachedAppearance]' in section('- (void)bcv_commonInit {', '- (void)dealloc {')
for forbidden in ['_connected =', '_busy =', '_targetOn =', '_animationToken',
                  '_failureFeedbackActive', 'bcv_startSpin', 'bcv_startIdleOrbit',
                  'bcv_stop', 'bcv_applyPalette', 'reloadCustomGlyph', 'bcv_animateCometOpacity']:
    assert forbidden not in cache + notify, forbidden
assert 'isMainThread' in notify and 'dispatch_get_main_queue()' in notify
for region in [paths, layout, colors, comet, pulse]:
    assert 'BCVAppearanceValues()' not in region and 'BCVAppearanceReload()' not in region
    assert 'CFPreferences' not in region
wired(colors, 'BOOL on = _connected;')
wired(colors, 'UIColor *pngInk = on ? _glyphOnColor : _glyphOffColor;')
wired(colors, 'UIColor *vectorInk = on ? _vectorOnColor : _vectorOffColor;')
wired(colors, 'BCVSetLayerValue(_globe, @"strokeColor", BCVCGColor(vectorInk.CGColor), animated, 0.32);')
wired(colors, 'BCVSetLayerValue(_globeFill, @"fillColor", BCVCGColor((on ? BCVColorWithRelativeAlpha(vectorInk, 0.10) : [UIColor clearColor]).CGColor), animated, 0.32);')
wired(colors, 'UIColor *stateInk = on ? [UIColor colorWithRed:0.04 green:0.40 blue:0.98 alpha:1.0] : [UIColor colorWithWhite:1.0 alpha:0.95];')
wired(colors, 'UIColor *ringColor = on ? [stateInk colorWithAlphaComponent:busy ? 0.85 : 0.52] : [[UIColor whiteColor] colorWithAlphaComponent:busy ? 0.62 : 0.36];')
wired(colors, 'BCVSetLayerValue(_orbitTrack, @"strokeColor", BCVCGColor(ringColor.CGColor), animated, 0.28);')
ring_palette = colors.split('UIColor *ringColor', 1)[1]
assert 'vectorInk' not in ring_palette and 'pngInk' not in ring_palette
assert '_targetOn' not in colors
wired(pulse, 'scale.toValue = @(_rippleScale);')
for region in [colors, pulse]:
    wired(region, 'BCVCGColor(_rippleColor.CGColor)')
assert 'BCVAccentBrightColor()' not in pulse
assert '!BCVAnimationsAllowed() || !self.motionEnabled' in pulse
assert 'pulse.beginTime = [_pulseRing convertTime:CACurrentMediaTime() fromLayer:nil];' in pulse
for component in ['_tailGradient', '_headHalo', '_headDot', '_headCore']:
    assert 'BCVSetLayerValue(' + component in comet
assert '_failureFeedbackActive' in comet and 'BCVDangerColor()' in comet
assert 'CGColorGetAlpha(color.CGColor) * alpha' in source
assert 'if (!shouldAnimate) [layer removeAnimationForKey:keyPath];' in source
assert 'self.layer.masksToBounds = YES;' in source
assert '_customGlobeLayer.mask = _customGlobeMask;' in source
assert '_customGlobeMask.contentsGravity = kCAGravityResizeAspect;' in source
for start, end in [('- (void)setMotionEnabled:', '- (void)traitCollectionDidChange:'), ('- (void)didMoveToWindow {', '#pragma mark - 按压反馈')]:
    assert '[self bcv_reloadAppearanceIfNeeded]' in section(start, end)

# Assert the rendered paths, not merely a parallel arithmetic model, consume vectorRadius.
for formula in [
    'CGRect globeRect = CGRectMake(center.x - vectorRadius, center.y - vectorRadius, vectorRadius * 2.0, vectorRadius * 2.0);',
    'CGRect meridianRect = CGRectMake(center.x - vectorRadius * 0.43, center.y - vectorRadius, vectorRadius * 0.86, vectorRadius * 2.0);',
    'CGRect equatorRect = CGRectMake(center.x - vectorRadius, center.y - vectorRadius * 0.38, vectorRadius * 2.0, vectorRadius * 0.76);',
    '[globePath appendPath:[UIBezierPath bezierPathWithOvalInRect:meridianRect]];',
    '[globePath appendPath:[UIBezierPath bezierPathWithOvalInRect:equatorRect]];',
    '_globe.path = globePath.CGPath;',
    '_globeFill.path = [UIBezierPath bezierPathWithOvalInRect:globeRect].CGPath;',
]:
    wired(paths, formula)
assert paths.count('_vectorSize') == 1 and paths.count('_globe.lineWidth') == 1
assert paths.count('globeRadius') == 5  # declaration, limiter, vector body, ripple, PNG only
assert paths.count('globeLineWidth') == 5  # no scaled stroke leaks into PNG/ripple
assert 'vector' not in paths.split('CGFloat pngLimit', 1)[1]
for forbidden in ['BCVAppearance', 'reloadCustomGlyph', 'FileManager', 'bcv_start',
                  'bcv_stop', 'bcv_setCometAngle', '_connected =', '_busy =',
                  '_targetOn =', 'removeAllAnimations', 'transform =']:
    assert forbidden not in paths + layout, forbidden
assert 'BCVVector' not in comet + pulse and '_vector' not in comet + pulse
assert '_animationToken' not in paths + layout
for fragment in ['_globe.transform', '_globeFill.transform', '_glyphView.transform']:
    assert fragment not in source

def geometry(tile, comet_size=1.0, ripple_size=1.0, glyph_size=1.0, vector_size=1.0):
    original = math.floor(tile * .72 + .5)
    diameter = 2 * ratio * original + max(minimum, line_ratio * original) + increase
    side = (diameter - minimum) / (2 * ratio)
    if side * line_ratio > minimum:
        side = diameter / (2 * ratio + line_ratio)
    orbit = side * ratio
    safe = max(0, (tile / 2 - 5) / 1.05)
    room = max(0, safe - orbit)
    globe = side * .209
    line = max(1.4, side * .028)
    orbit_line = max(minimum, side * line_ratio)
    vector_limit = min(max(0, orbit - orbit_line - .5), safe)
    vector_scale = min(vector_size, vector_limit / (globe + line * .5))
    vector_radius = globe * vector_scale
    vector_line = line * vector_scale
    vector_extent = vector_radius + vector_line * .5
    tail = min(max(1.3, side * .038) * scale * comet_size, 2 * room)
    dot = min(max(2.3, side * .049) * scale * comet_size, 2 * room)
    halo = min(side * .154 * scale * comet_size, room * math.sqrt(2) / 1.28)
    radius = min(globe + line * .75, safe)
    stroke = min(max(.7, side * .017) * scale * ripple_size, 2 * max(0, safe - radius))
    extent = radius + stroke / 2
    pulse_scale = max(1, min(1.72 * scale * ripple_size, safe / extent)) if extent > 0 else 1
    png_limit = min(max(0, orbit - orbit_line - .5), safe / math.sqrt(2))
    png = min((globe + line / 2) * glyph_size, png_limit)
    assert math.isclose(2 * ratio * side + orbit_line - (diameter - increase), 4, abs_tol=1e-9)
    return locals()

EPS = 1e-9
comet_clamps = 0
png_clamps = 0
vector_clamps = 0
isolation_keys = ['side', 'orbit', 'orbit_line', 'safe', 'room', 'globe', 'line',
                  'png_limit', 'png', 'radius', 'stroke', 'extent', 'pulse_scale',
                  'tail', 'dot', 'halo']
for quarter in range(128, 513):  # 32...128pt, 0.25pt steps; NOT device coverage.
    tile = quarter / 4
    default = geometry(tile)
    side = default['side']
    safe = default['safe']
    # Default 3.0.1 formulas remain exactly unchanged, including 1.40 and +4pt.
    assert math.isclose(default['dot'], max(2.3, side * .049) * scale)
    assert math.isclose(default['tail'], max(1.3, side * .038) * scale)
    assert math.isclose(default['halo'], min(side * .154 * scale,
                       max(0, safe - default['orbit']) * math.sqrt(2) / 1.28))
    assert math.isclose(default['stroke'], max(.7, side * .017) * scale)
    assert math.isclose(default['png'], default['globe'] + default['line'] / 2)
    assert default['vector_scale'] == 1.0
    assert default['vector_radius'] == default['globe']
    assert default['vector_line'] == default['line']
    old_extent = side * .209 + max(1.4, side * .028) * .75 + default['stroke'] / 2
    assert math.isclose(default['pulse_scale'], max(1, min(1.72 * scale, safe / old_extent)))
    previous = None
    for index in range(61):  # Whole comet/ripple range, including endpoints/default.
        size = .5 + index * .025
        g = geometry(tile, comet_size=size, ripple_size=size)
        comet_clamps += g['dot'] < max(2.3, side * .049) * scale * size - EPS
        for extent in [g['orbit'] + g['dot'] / 2, g['orbit'] + g['tail'] / 2,
                       g['orbit'] + g['halo'] / math.sqrt(2) * 1.28,
                       g['extent'] * g['pulse_scale']]:
            assert 0 <= extent <= safe + EPS
            # Conservative combined maximum: 1.05 press rebound + 4pt failure shake.
            assert extent * 1.05 + 4 <= tile / 2 - 1 + EPS
        assert g['pulse_scale'] >= 1 and g['stroke'] >= 0
        if previous:
            for key in ['dot', 'tail', 'halo', 'stroke']:
                assert g[key] >= previous[key] - EPS
            assert g['extent'] * g['pulse_scale'] >= previous['extent'] * previous['pulse_scale'] - EPS
        previous = g
    previous_png = 0
    for index in range(41):  # PNG independent 0.5...1.5.
        size = .5 + index * .025
        g = geometry(tile, glyph_size=size)
        png = g['png']
        png_clamps += png < (g['globe'] + g['line'] / 2) * size - EPS
        assert previous_png <= png + EPS
        previous_png = png
        # Full opaque-square PNG: inset orbit box plus corner-safe tile envelope.
        assert png <= g['orbit'] - g['orbit_line'] - .5 + EPS
        assert png * math.sqrt(2) <= safe + EPS
        assert png * math.sqrt(2) * 1.05 + 4 <= tile / 2 - 1 + EPS
        assert g['orbit'] == default['orbit'] and g['globe'] == default['globe']
    previous_vector = 0
    for index in range(41):  # Vector independent 0.5...1.5, including endpoints/default.
        size = .5 + index * .025
        g = geometry(tile, vector_size=size)
        vector_clamps += g['vector_scale'] < size - EPS
        assert previous_vector <= g['vector_extent'] + EPS
        previous_vector = g['vector_extent']
        assert 0 < g['vector_scale'] <= size
        # Full outline includes half the scaled stroke, not merely the oval centerline.
        assert g['vector_extent'] <= g['orbit'] - g['orbit_line'] - .5 + EPS
        assert g['vector_extent'] <= safe + EPS
        assert g['vector_extent'] * 1.05 + 4 <= tile / 2 - 1 + EPS
        assert math.isclose(g['vector_line'] / g['line'],
                            g['vector_radius'] / g['globe'])
        # Meridian/equator ellipses and un-stroked fill share the same capped body.
        for x_factor, y_factor in [(1, 1), (.43, 1), (1, .38)]:
            assert max(x_factor, y_factor) * g['vector_radius'] + g['vector_line'] / 2 <= g['vector_extent'] + EPS
        for key in isolation_keys:
            assert g[key] == default[key], (tile, size, key)
        # Isolation also holds with the other three controls simultaneously at extremes.
        for comet_size, ripple_size, glyph_size in [(.5, 2, 1.5), (2, .5, .5)]:
            base = geometry(tile, comet_size, ripple_size, glyph_size)
            adjusted = geometry(tile, comet_size, ripple_size, glyph_size, size)
            for key in isolation_keys:
                assert adjusted[key] == base[key], (tile, size, key)
            for key in ['vector_radius', 'vector_line', 'vector_extent', 'vector_scale']:
                assert adjusted[key] == g[key], (tile, size, key)
    # Arbitrary rectangular tiles use min(width,height); both axes inherit bounds.
    for width, height in [(tile, 128), (128, tile)]:
        assert safe * 1.05 + 4 <= min(width, height) / 2 - 1 + EPS

assert comet_clamps > 0 and png_clamps > 0 and vector_clamps > 0  # Limiters actually exercised.
# Relative fill alpha is source-wired above: default ON remains .10, OFF remains clear.
for selected_alpha in [0, .001, .1, .5, 1]:
    on_alpha = selected_alpha * .10
    off_alpha = 0
    assert 0 <= on_alpha <= selected_alpha and off_alpha == 0
    if selected_alpha == 0:
        assert on_alpha == 0
    if selected_alpha == 1:
        assert on_alpha == .10
print(json.dumps({
    'arithmetic_only': True, 'device_tested': False, 'core_animation_rendered': False,
    'source_formulas_verified': True, 'source_cache_and_palette_wiring_verified': True,
    'tile_sizes_checked': 385, 'range_pt': [32, 128], 'tile_step_pt': .25,
    'effect_scale': scale, 'visible_orbit_diameter_delta_pt': increase,
    'default_3_0_1_geometry_preserved': True,
    'comet_ripple_slider_range': [.5, 2.0], 'glyph_slider_range': [.5, 1.5],
    'vector_slider_range': [.5, 1.5], 'vector_default_3_1_geometry_preserved': True,
    'slider_step': .025, 'comet_ripple_cases': 385 * 61, 'png_cases': 385 * 41,
    'vector_cases': 385 * 41, 'vector_mixed_isolation_cases': 385 * 41 * 2,
    'vector_clamped_cases': vector_clamps,
    'vector_stroke_orbit_and_tile_containment': True,
    'vector_png_ripple_comet_orbit_geometry_isolation': True,
    'vector_real_state_palette_and_orbit_ink_isolation': True,
    'vector_transparent_alpha_preserved': True,
    'dot_clamped_cases': comet_clamps, 'png_clamped_cases': png_clamps,
    'halo_bounce': 1.28, 'press_rebound_bound': 1.05, 'shake_bound_pt': 4,
    'png_orbit_box_and_square_corner_containment': True,
    'reduce_motion_ripple': 'disabled (unchanged)',
}, indent=2))
