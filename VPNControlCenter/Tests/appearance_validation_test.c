#include "BCVAppearanceValidation.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <float.h>

int main(void) {
    unsigned long checks = 0;
    uint8_t result[4] = {1, 2, 3, 4};
    assert(!BCVAppearanceParseHex(NULL, 7, result)); checks++;
    assert(!BCVAppearanceParseHex((const unsigned char *)"#000000", 7, NULL)); checks++;
    for (unsigned int r = 0; r <= 255; r++) {
        for (unsigned int a = 0; a <= 255; a++) {
            char text[10];
            unsigned int g = (r * 13 + a) % 256, b = (r + a * 17) % 256;
            snprintf(text, sizeof(text), "#%02X%02X%02X%02X", r, g, b, a);
            assert(BCVAppearanceParseHex((const unsigned char *)text, 9, result));
            assert(result[0] == r && result[1] == g && result[2] == b && result[3] == a);
            text[7] = '\0';
            assert(BCVAppearanceParseHex((const unsigned char *)text, 7, result));
            assert(result[0] == r && result[1] == g && result[2] == b && result[3] == 255);
            checks += 4;
        }
    }
    for (size_t length = 0; length < 12; length++) {
        const unsigned char text[12] = "#aAbBcCdDxx";
        assert(BCVAppearanceParseHex(text, length, result) == (length == 7 || length == 9));
        checks++;
    }
    for (size_t pos = 1; pos < 9; pos++) {
        for (unsigned int byte = 0; byte < 256; byte++) {
            unsigned char text[] = "#00AaFf99";
            text[pos] = (unsigned char)byte;
            bool hex = (byte >= '0' && byte <= '9') || (byte >= 'a' && byte <= 'f') || (byte >= 'A' && byte <= 'F');
            assert(BCVAppearanceParseHex(text, 9, result) == hex);
            checks++;
        }
    }
    for (int index = -50000; index <= 50000; index++) {
        double raw = index / 10000.0;
        for (int k = 0; k < 2; k++) {
            double max = k ? 1.5 : 2.0;
            double expected = raw < 0.5 ? 0.5 : (raw > max ? max : raw);
            assert(BCVAppearanceClampScale(raw, max) == expected);
            checks++;
        }
    }
    const double invalid[] = {NAN, INFINITY, -INFINITY};
    for (size_t i = 0; i < sizeof(invalid)/sizeof(*invalid); i++) {
        assert(BCVAppearanceClampScale(invalid[i], 2.0) == 1.0); checks++;
    }
    assert(BCVAppearanceClampScale(DBL_MAX, 1.5) == 1.5); checks++;
    assert(BCVAppearanceClampScale(-DBL_MAX, 2.0) == 0.5); checks++;
    puts("PASS: production C color/scale helpers (no Foundation/UIKit runtime coverage).");
    printf("Executed %lu assertions.\n", checks);
    return 0;
}
