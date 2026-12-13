#import <UIKit/UIKit.h>
#ifdef __cplusplus
extern "C" {
#endif
#import "FrameConfig.h"
#ifdef __cplusplus
}
#endif

#define ST_FRAME_SELECTION CFSTR("STSelectedFrameV1")
FOUNDATION_EXPORT NSString *STSelectedFrame(void);
FOUNDATION_EXPORT NSURL *STFrameFolder(NSString *identifier);
FOUNDATION_EXPORT NSData *STReadFile(NSURL *url, NSUInteger maximum);
FOUNDATION_EXPORT UIImage *STReadPNG(NSData *data, NSUInteger maxSide);
FOUNDATION_EXPORT UIImage *STComposite(UIImage *shot, UIImage *overlay, STQuad quad);
FOUNDATION_EXPORT UIImage *STApplySelection(UIImage *shot, NSString *identifier);
#define ST_PNG_LIMIT (24 * 1024 * 1024)
