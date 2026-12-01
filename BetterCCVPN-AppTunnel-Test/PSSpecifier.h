#import <Foundation/Foundation.h>

// Minimal forward declaration of Preferences.framework's PSSpecifier, the
// row model Settings.app lists (including the VPN picker) are built from.
typedef NS_ENUM(NSInteger, BCVPNSpecifierCellType) {
    BCVPNSpecifierCellTypeGroupCell = 0,
    BCVPNSpecifierCellTypeLinkList = 1,
    BCVPNSpecifierCellTypeAppVPN = 2,
};

@interface PSSpecifier : NSObject
- (NSString *)name;
- (NSString *)identifier;
- (NSInteger)cellType;
- (NSDictionary *)userInfo;
@end
