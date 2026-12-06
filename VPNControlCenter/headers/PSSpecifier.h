#import <Foundation/Foundation.h>

// Preferences.framework 的 PSSpecifier 最小声明。设置里的 VPN 列表就是由
// 这些 specifier 组成的，我们只读取需要的字段，避免依赖完整私有头文件。
typedef NS_ENUM(NSInteger, BCVPSSpecifierCellType) {
    BCVPSSpecifierCellTypeGroup = 0,
    BCVPSSpecifierCellTypeLinkList = 1,
    BCVPSSpecifierCellTypeAppVPN = 2,
};

@interface PSSpecifier : NSObject
- (NSString *)name;
- (NSString *)identifier;
- (NSInteger)cellType;
- (NSDictionary *)userInfo;
@end
