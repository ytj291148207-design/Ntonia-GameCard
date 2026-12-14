#import <UIKit/UIKit.h>

#define ST_DOMAIN CFSTR("com.netskao.screenshottools")
#define ST_CHANGED CFSTR("com.netskao.screenshottools.settingschanged")
#define ST_FRAME_KEY CFSTR("STDeviceFrameEnabled")
#define ST_PAIR_KEY CFSTR("STSideBySideEnabled")
#define ST_PREFIX "com.netskao.screenshottools."
#define ST_SHOW CFSTR(ST_PREFIX "overlay.show")
#define ST_HIDE CFSTR(ST_PREFIX "overlay.hide")
#define ST_FRAME CFSTR(ST_PREFIX "action.deviceframe.v2")
#define ST_PAIR CFSTR(ST_PREFIX "action.sidebyside")
#define ST_SAVED CFSTR(ST_PREFIX "result.saved")
#define ST_NEED_TWO CFSTR(ST_PREFIX "result.needtwo")
#define ST_NO_IMAGE CFSTR(ST_PREFIX "result.noimage")
#define ST_NO_ACCESS CFSTR(ST_PREFIX "result.noaccess")
#define ST_FAILED CFSTR(ST_PREFIX "result.failed")
#define ST_NO_FRAME CFSTR(ST_PREFIX "result.noframe")
#define ST_FRAME_DENIED CFSTR(ST_PREFIX "result.framedenied")
#define ST_CUSTOM_SAVED CFSTR(ST_PREFIX "result.customsaved")
#define ST_BUILTIN_SAVED CFSTR(ST_PREFIX "result.builtinsaved")
#define ST_BAD_FRAME CFSTR(ST_PREFIX "result.badframe")
#define ST_BUSY CFSTR(ST_PREFIX "result.busy")

static inline BOOL STEnabled(CFStringRef key) {
    id value = CFBridgingRelease(CFPreferencesCopyAppValue(key, ST_DOMAIN));
    return [value isKindOfClass:NSNumber.class] ? [value boolValue] : YES;
}
static inline void STPost(CFStringRef name) {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), name, NULL, NULL, YES);
}
static inline void STListen(CFStringRef name, CFNotificationCallback callback) {
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, callback, name,
                                    NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
}
FOUNDATION_EXPORT void STInstallScreenshotOverlayObservers(void);
