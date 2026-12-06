#import <UIKit/UIKit.h>
#import "BCVVPNStore.h"

NS_ASSUME_NONNULL_BEGIN

@interface BCVRowView : UIControl
@property (nonatomic, strong, nullable) BCVVPNEntry *entry;
@property (nonatomic, assign, getter=isSwitching) BOOL switching;
- (void)updateWithEntry:(BCVVPNEntry *)entry;
- (void)playErrorShake;
@end

NS_ASSUME_NONNULL_END
