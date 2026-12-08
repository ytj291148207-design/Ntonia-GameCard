#ifndef BCV_PRESENTATION_POLICY_H
#define BCV_PRESENTATION_POLICY_H

// Pure-C policy shared by the UIKit implementation and executable regression tests.
// The fixed 1x1 module must never derive its glyph size from expanded platter bounds.
#include <stdbool.h>
#include <math.h>

typedef enum {
    BCVPresentationCompact,
    BCVPresentationExpanding,
    BCVPresentationExpanded,
    BCVPresentationCollapsing
} BCVPresentationPhase;

static const double BCVCompactFallbackSide = 64.0;
static const double BCVCompactMinimumSide = 24.0;
static const double BCVCompactMaximumSide = 128.0;
static const double BCVListSideInset = 16.0;
static const double BCVListIndicatorGutter = 12.0;

static inline bool BCVBoundsAreCompact(double width, double height) {
    return isfinite(width) && isfinite(height) &&
        width >= BCVCompactMinimumSide && height >= BCVCompactMinimumSide &&
        width <= BCVCompactMaximumSide && height <= BCVCompactMaximumSide &&
        fabs(width - height) <= 1.0;
}

static inline double BCVCompactSideForLayout(BCVPresentationPhase phase,
                                             double width, double height,
                                             double cachedSide) {
    if (phase == BCVPresentationCompact && BCVBoundsAreCompact(width, height))
        return fmin(width, height);
    return BCVBoundsAreCompact(cachedSide, cachedSide) ? cachedSide : BCVCompactFallbackSide;
}

static inline bool BCVCompactMayBeVisible(BCVPresentationPhase phase,
                                          double width, double height) {
    // A completion callback alone is insufficient: some hosts finish before
    // restoring compact bounds. Stay hidden until both conditions are true.
    return phase == BCVPresentationCompact && BCVBoundsAreCompact(width, height);
}

static inline bool BCVCompactMayActivate(BCVPresentationPhase phase,
                                         double width, double height) {
    return BCVCompactMayBeVisible(phase, width, height);
}

typedef struct { double width, height; } BCVPanelLayoutSize;

static inline BCVPanelLayoutSize BCVSafePanelLayout(BCVPresentationPhase phase,
                                                    double width, double height,
                                                    double preferredWidth, double preferredHeight) {
    // Fixed header/footer chrome needs >122pt. During expansion/collapse the host
    // can already be 64pt tall: clip a normally-sized panel, never give it negative constraints.
    if (phase != BCVPresentationCompact && isfinite(width) && isfinite(height) &&
        width >= 196.0 && height >= 160.0)
        return (BCVPanelLayoutSize){width, height};
    return (BCVPanelLayoutSize){
        isfinite(preferredWidth) ? fmax(196.0, preferredWidth) : 314.0,
        isfinite(preferredHeight) ? fmax(196.0, preferredHeight) : 300.0
    };
}

static inline bool BCVMayFinishTransition(bool ccVisible, bool awaitingCompletion) {
    // Dismissal invalidates outstanding system callbacks, not just our delayed blocks.
    return ccVisible && awaitingCompletion;
}

#endif
