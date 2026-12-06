#import "BCVModule.h"
#import "ControlCenterUI-Structs.h"

@implementation BCVModule

- (instancetype)init {
    self = [super init];
    if (self) {
        _contentViewController = [[BCVContentViewController alloc] init];
    }
    return self;
}

- (CCUILayoutSize)moduleSizeForOrientation:(int)orientation {
    (void)orientation;
    return (CCUILayoutSize){ .width = 1, .height = 1 };
}

@end
