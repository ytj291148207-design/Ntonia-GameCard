#include "BCVPresentationPolicy.h"
#include <assert.h>
#include <stdio.h>

static unsigned long checks;
#define CHECK(condition) do { checks++; assert(condition); } while (0)

static void layout_cycle(double compact, double expandedWidth, double expandedHeight) {
    double cached = BCVCompactSideForLayout(BCVPresentationCompact, compact, compact, 64);
    CHECK(cached == compact);
    CHECK(BCVCompactMayActivate(BCVPresentationCompact, compact, compact));
    // Long press begins. A late touch-up must not toggle a connection.
    CHECK(!BCVCompactMayActivate(BCVPresentationExpanding, compact, compact));
    CHECK(!BCVCompactMayBeVisible(BCVPresentationExpanding, expandedWidth, expandedHeight));
    cached = BCVCompactSideForLayout(BCVPresentationExpanding, expandedWidth, expandedHeight, cached);
    CHECK(cached == compact);
    CHECK(!BCVCompactMayBeVisible(BCVPresentationExpanded, expandedWidth, expandedHeight));
    CHECK(!BCVCompactMayActivate(BCVPresentationExpanded, expandedWidth, expandedHeight));
    // will-collapse: old code unhid the glyph here using expanded bounds.
    cached = BCVCompactSideForLayout(BCVPresentationCollapsing, expandedWidth, expandedHeight, cached);
    CHECK(cached == compact);
    CHECK(!BCVCompactMayBeVisible(BCVPresentationCollapsing, expandedWidth, expandedHeight));
    CHECK(!BCVCompactMayBeVisible(BCVPresentationCollapsing, compact, compact));
    // did-collapse can arrive BEFORE UIKit restores the frame. Still hidden.
    cached = BCVCompactSideForLayout(BCVPresentationCompact, expandedWidth, expandedHeight, cached);
    CHECK(cached == compact);
    CHECK(!BCVCompactMayBeVisible(BCVPresentationCompact, expandedWidth, expandedHeight));
    CHECK(!BCVCompactMayActivate(BCVPresentationCompact, expandedWidth, expandedHeight));
    // Only real compact geometry can restore the button and its click route.
    cached = BCVCompactSideForLayout(BCVPresentationCompact, compact, compact, cached);
    CHECK(cached == compact);
    CHECK(BCVCompactMayBeVisible(BCVPresentationCompact, compact, compact));
    CHECK(BCVCompactMayActivate(BCVPresentationCompact, compact, compact));
}

static void panel_layout_regressions(void) {
    const double hosts[][2] = {
        {64,64}, {76,76}, {128,128}, {314,196}, {394,468}, {932,430},
        {196,160}, {195,160}, {196,159}, {0,0}, {-1,64}, {NAN,468}, {314,INFINITY}
    };
    const double preferred[][2] = {{314,196}, {394,468}, {64,64}, {NAN,INFINITY}};
    for (int phase=BCVPresentationCompact; phase<=BCVPresentationCollapsing; phase++) {
        for (unsigned i=0; i<sizeof(hosts)/sizeof(*hosts); i++) {
            for (unsigned j=0; j<sizeof(preferred)/sizeof(*preferred); j++) {
                BCVPanelLayoutSize size = BCVSafePanelLayout(phase, hosts[i][0], hosts[i][1],
                                                            preferred[j][0], preferred[j][1]);
                CHECK(isfinite(size.width) && isfinite(size.height));
                CHECK(size.width >= 196 && size.height >= 160);
                // Production fixed chrome: header 88 + divider 1/scale + two 4pt gaps
                // + footer 16 + bottom 9. This checks arithmetic, not UIKit Auto Layout.
                for (int scale=1; scale<=3; scale++)
                    CHECK(size.height - (88.0 + 1.0/scale + 4.0 + 4.0 + 16.0 + 9.0) > 0);
                bool realExpanded = phase != BCVPresentationCompact &&
                    isfinite(hosts[i][0]) && isfinite(hosts[i][1]) &&
                    hosts[i][0] >= 196 && hosts[i][1] >= 160;
                if (realExpanded) {
                    CHECK(size.width == hosts[i][0] && size.height == hosts[i][1]);
                } else {
                    CHECK(size.width == (isfinite(preferred[j][0]) ? fmax(196,preferred[j][0]) : 314));
                    CHECK(size.height == (isfinite(preferred[j][1]) ? fmax(196,preferred[j][1]) : 300));
                }
            }
        }
    }
    // Explicit old-failure cases: will-expand/will-collapse while still/already 1x1.
    CHECK(BCVSafePanelLayout(BCVPresentationExpanding,64,64,314,196).height == 196);
    CHECK(BCVSafePanelLayout(BCVPresentationCollapsing,76,76,394,468).height == 468);
    CHECK(BCVSafePanelLayout(BCVPresentationCompact,394,468,314,196).width == 314);
}

static void transition_completion_regressions(void) {
    CHECK(!BCVMayFinishTransition(false,false));
    CHECK(!BCVMayFinishTransition(false,true));
    CHECK(!BCVMayFinishTransition(true,false));
    CHECK(BCVMayFinishTransition(true,true));
    // Model only the lifecycle flags wired into the controller (no UIKit execution).
    bool visible = true, awaiting = true; // visible + will-expand
    CHECK(BCVMayFinishTransition(visible,awaiting));
    visible = false; awaiting = false; // dismiss/inactive invalidates the will
    CHECK(!BCVMayFinishTransition(visible,awaiting)); // late did-expand
    CHECK(!BCVMayFinishTransition(visible,awaiting)); // late did-collapse
    visible = true; // reopen without a new will must not accept an old did
    CHECK(!BCVMayFinishTransition(visible,awaiting));
    awaiting = true; // a new, visible will starts a valid transition
    CHECK(BCVMayFinishTransition(visible,awaiting)); // actual final mode may be cancelled
    awaiting = false; // consume a completion exactly once
    CHECK(!BCVMayFinishTransition(visible,awaiting)); // duplicate did
}

int main(void) {
    panel_layout_regressions();
    transition_completion_regressions();
    const double compacts[] = {48, 60, 62, 64, 68.5, 76, 80, 96, 112, 128};
    const double expanded[][2] = {{314,196},{314,430},{343,442},{394,468},{430,932},{932,430}};
    for (unsigned i=0; i<sizeof(compacts)/sizeof(*compacts); i++) {
        for (unsigned j=0; j<sizeof(expanded)/sizeof(*expanded); j++) {
            for (unsigned repeat=0; repeat<20; repeat++) {
                layout_cycle(compacts[i], expanded[j][0], expanded[j][1]);
            }
        }
    }
    // Cancelled expansion, reverse transition and CC dismiss/reopen.
    CHECK(!BCVCompactMayBeVisible(BCVPresentationExpanding, 76, 76));
    CHECK(BCVCompactMayBeVisible(BCVPresentationCompact, 76, 76));
    CHECK(!BCVCompactMayBeVisible(BCVPresentationCollapsing, 76, 76));
    CHECK(!BCVCompactMayBeVisible(BCVPresentationExpanded, 76, 76));
    CHECK(BCVCompactSideForLayout(BCVPresentationExpanded, 394, 468, 76)==76);
    CHECK(!BCVCompactMayBeVisible(BCVPresentationCompact, 394, 468));
    CHECK(BCVCompactMayBeVisible(BCVPresentationCompact, 76, 76));
    // Invalid / provisional geometry must never become a giant fallback glyph.
    const double invalid[][2] = {{0,0},{-1,64},{320,64},{200,200},{NAN,64},{64,INFINITY},{23,23}};
    for (unsigned i=0; i<sizeof(invalid)/sizeof(*invalid); i++) {
        CHECK(!BCVBoundsAreCompact(invalid[i][0], invalid[i][1]));
        CHECK(!BCVCompactMayActivate(BCVPresentationCompact, invalid[i][0], invalid[i][1]));
        CHECK(BCVCompactSideForLayout(BCVPresentationCompact, invalid[i][0], invalid[i][1], 76)==76);
    }
    CHECK(BCVCompactSideForLayout(BCVPresentationExpanded,430,932,NAN)==64);
    CHECK(BCVCompactSideForLayout(BCVPresentationExpanded,430,932,999)==64);
    // Row cards stay centered with a REAL separate 12pt native-indicator gutter.
    for (int panelWidth=196; panelWidth<=600; panelWidth++) {
        double scrollLeft=BCVListSideInset;
        double scrollRight=panelWidth-(BCVListSideInset-BCVListIndicatorGutter);
        double rowLeft=scrollLeft;
        double rowRight=scrollRight-BCVListIndicatorGutter;
        CHECK(rowLeft==panelWidth-rowRight);
        CHECK(rowRight-rowLeft>0);
        CHECK(scrollRight-rowRight>=12);
        // Native indicator's typical inside-edge placement (3pt wide, 3pt inset).
        CHECK((scrollRight-6)-rowRight>=6);
    }
    printf("PASS: %lu production-policy assertions; 1200 transition cycles; 405 gutter widths.\n",checks);
    return 0;
}
