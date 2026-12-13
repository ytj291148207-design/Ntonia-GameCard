#pragma once
#include <stdbool.h>
#include <stddef.h>

// Coordinates are pixel edges in the original PNG, clockwise from the top left.
typedef struct { double x, y; } STPixel;
typedef struct { STPixel p[4]; } STQuad;
bool STValidQuad(STQuad q, double w, double h);
bool STParseCFG(const char *bytes, size_t length, double w, double h, STQuad *out);
bool STWriteCFG(STQuad q, double w, double h, char *buf, size_t length);
