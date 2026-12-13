#pragma once
#import <Foundation/Foundation.h>
#import "FrameConfig.h"

// Accept JSON single-screen templates and the original text CFGs.
FOUNDATION_EXPORT BOOL STDecodeConfig(NSData *data, double w, double h, STQuad *quad,
    NSDictionary **source, NSString **reason);
FOUNDATION_EXPORT NSData *STEncodeSingle(STQuad quad, double w, double h, NSString *name, NSString *author);
