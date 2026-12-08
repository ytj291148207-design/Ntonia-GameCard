#ifndef BCV_APPEARANCE_VALIDATION_H
#define BCV_APPEARANCE_VALIDATION_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <math.h>

// Shared production helpers, also compiled and executed by host-side C regression tests.
static inline double BCVAppearanceClampScale(double value, double maximum) {
    if (!isfinite(value)) return 1.0;
    return value < 0.5 ? 0.5 : (value > maximum ? maximum : value);
}
static inline int BCVAppearanceHexDigit(unsigned char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}
// An explicit byte count avoids prefix acceptance, embedded NULs and buffer overreads.
static inline bool BCVAppearanceParseHex(const unsigned char *text, size_t length, uint8_t rgba[4]) {
    if (!text || !rgba || (length != 7 && length != 9) || text[0] != '#') return false;
    uint8_t result[4] = {0, 0, 0, 255};
    for (size_t i = 0; i < (length - 1) / 2; i++) {
        int hi = BCVAppearanceHexDigit(text[1 + 2 * i]);
        int lo = BCVAppearanceHexDigit(text[2 + 2 * i]);
        if (hi < 0 || lo < 0) return false;
        result[i] = (uint8_t)((hi << 4) | lo);
    }
    for (size_t i = 0; i < 4; i++) rgba[i] = result[i];
    return true;
}
#endif
