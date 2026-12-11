#import <Foundation/Foundation.h>

@class PSSpecifier;

typedef NS_ENUM(NSUInteger, BCVVPNGrade) {
    // 以系统实际行为为准：这批第三方 App 装的配置 grade 为 0，
    // 走 setEnterpriseVPNActive:specifier: 才能拨号（3.7 曾把 0/1 对调，导致完全连不上，已回滚）。
    BCVVPNGradeEnterprise = 0,
    BCVVPNGradePersonal   = 1,
    BCVVPNGradeApp        = 2,
};

@interface BCVVPNEntry : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *identifier;
@property (nonatomic, strong) id serviceID;
@property (nonatomic, assign) BCVVPNGrade grade;
@property (nonatomic, assign, getter=isConnected) BOOL connected;
@property (nonatomic, assign, getter=isSelected) BOOL selected;
@property (nonatomic, strong) PSSpecifier *specifier;

- (NSString *)kindTitle;   // 中性文案「VPN 配置」，不按不可靠的 grade 标注企业/个人
@end

@interface BCVVPNStore : NSObject

+ (instancetype)sharedStore;

@property (nonatomic, readonly) BOOL available;
@property (nonatomic, readonly, copy) NSString *unavailableReason;
@property (nonatomic, readonly, copy) NSArray<BCVVPNEntry *> *entries;

// 重新向系统设置要一次列表（展开面板、进入控制中心时调用）。
- (NSArray<BCVVPNEntry *> *)reloadEntries;

// 只刷新已缓存条目的连接状态，不重新构造 specifier 列表。返回状态是否有变化。
- (BOOL)refreshStatuses;

- (BOOL)anyConnected;
- (NSString *)stateSignature;

// 上次通过模块选择的 VPN > 系统当前配置 > 第一个系统 VPN > 第一个条目。
- (BCVVPNEntry *)preferredEntry;
- (BCVVPNEntry *)connectedEntry;

- (BOOL)activateEntry:(BCVVPNEntry *)entry;
- (BOOL)disconnectAll;
- (BOOL)disconnectEntry:(BCVVPNEntry *)entry;
- (BOOL)setDesiredState:(BOOL)desired;

- (void)rememberEntry:(BCVVPNEntry *)entry;

@end
