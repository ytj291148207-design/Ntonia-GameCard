#import <UIKit/UIKit.h>
#ifdef __cplusplus
extern "C" {
#endif
#import "FrameConfig.h"
#ifdef __cplusplus
}
#endif

#define ST_FRAME_SELECTION CFSTR("STSelectedFrameV1")
#define ST_FRAME_SELECTED_PNG CFSTR("STSelectedFramePNG")
#define ST_FRAME_SELECTED_CFG CFSTR("STSelectedFrameCFG")
FOUNDATION_EXPORT NSString *STSelectedFrame(void);
// Persist the selection marker beside imported assets for reliable cross-process reads.
FOUNDATION_EXPORT BOOL STSetSelectedFrame(NSString *identifier, NSError **error);
FOUNDATION_EXPORT NSURL *STFrameFolder(NSString *identifier);
FOUNDATION_EXPORT NSData *STReadFile(NSURL *url, NSUInteger maximum);
FOUNDATION_EXPORT UIImage *STReadPNG(NSData *data, NSUInteger maxSide);
FOUNDATION_EXPORT UIImage *STComposite(UIImage *shot, UIImage *overlay, STQuad quad);
FOUNDATION_EXPORT UIImage *STApplySelection(UIImage *shot, NSString *identifier);
#define ST_PNG_LIMIT (24 * 1024 * 1024)
