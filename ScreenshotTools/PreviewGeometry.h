#pragma once
#include <math.h>
#include <stdbool.h>

typedef struct { double x, y, side; } STSquare;
// Use the displayed (window) footprint, not the device-size model bounds:
// iOS shrinks the entire screenshot stack through a parent transform.
static inline bool STMiniatureFootprint(double w, double h, double windowW, double windowH) {
    return isfinite(windowW) && isfinite(windowH) && w>=28 && h>=28 &&
           w<=windowW*0.56 && h<=windowH*0.56 && fmax(w,h)<=360;
}
static inline STSquare STCenterSquare(double x, double y, double w, double h) {
    STSquare s={0,0,0};
    if (!isfinite(x) || !isfinite(y) || !isfinite(w) || !isfinite(h) || w<=0 || h<=0) return s;
    s.side=fmin(w,h);
    s.x=x+(w-s.side)/2; s.y=y+(h-s.side)/2;
    return s;
}
