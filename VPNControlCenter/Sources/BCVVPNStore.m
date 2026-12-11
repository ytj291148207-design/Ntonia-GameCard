#import "BCVVPNStore.h"
#import "PSSpecifier.h"
#import <dlfcn.h>
#import <objc/message.h>

static NSString *const kBCVDefaultsSuite = @"com.brkr1.tweaks.betterccvpn";
static NSString *const kBCVLastServiceIDKey = @"lastServiceID";
static NSString *const kBCVLastGradeKey = @"lastGrade";
static NSString *const kBCVLastAppServiceIDKey = @"lastAppServiceID";

@implementation BCVVPNEntry
- (NSString *)kindTitle {
    // 系统 specifier 的 service-grade 在第三方 App 的 VPN 配置上也可能给 0，
    // 无法据此可靠区分「企业 / 个人 / App」。统一用中性文案，
    // 避免把 Shadowrocket 这类 App VPN 误标成「企业 VPN」。
    return @"VPN 配置";
}
- (NSString *)description {
    return [NSString stringWithFormat:@"<BCVVPNEntry %@ grade=%lu connected=%d selected=%d>",
            self.name, (unsigned long)self.grade, self.connected, self.selected];
}
@end

@interface BCVVPNStore ()
@property (nonatomic, readwrite) BOOL available;
@property (nonatomic, readwrite, copy) NSString *unavailableReason;
@property (nonatomic, readwrite, copy) NSArray<BCVVPNEntry *> *entries;
@end

@implementation BCVVPNStore {
    id _controller;
    NSMutableArray<BCVVPNEntry *> *_mutableEntries;
    NSDate *_lastReload;
    NSString *_lastUsedServiceID;
    NSUInteger _lastUsedGrade;
    NSString *_lastAppServiceID;
    NSUInteger _activationToken;
    NSUserDefaults *_defaults;
}

+ (instancetype)sharedStore {
    static BCVVPNStore *store;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        store = [[BCVVPNStore alloc] init];
    });
    return store;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _mutableEntries = [NSMutableArray array];
        _entries = @[];
        _defaults = [[NSUserDefaults alloc] initWithSuiteName:kBCVDefaultsSuite];
        if (!_defaults) _defaults = [NSUserDefaults standardUserDefaults];
        _lastUsedServiceID = [_defaults stringForKey:kBCVLastServiceIDKey];
        _lastUsedGrade = [_defaults integerForKey:kBCVLastGradeKey];
        _lastAppServiceID = [_defaults stringForKey:kBCVLastAppServiceIDKey];
        [self bcv_loadController];
    }
    return self;
}

#pragma mark - 系统 VPN 控制器

- (void)bcv_loadController {
    // RootHide / rootless 下 /System 仍然是真实系统路径，不需要改写。
    const char *preferencesPath = "/System/Library/PreferenceBundles/VPNPreferences.bundle/VPNPreferences";
    void *preferences = dlopen(preferencesPath, RTLD_NOW);
    if (!preferences) {
        self.available = NO;
        self.unavailableReason = @"无法载入系统 VPN 设置";
        NSLog(@"[VPN切换] dlopen VPNPreferences failed: %s", dlerror());
        return;
    }
    // VPNConnectionStore 可能在 NetworkExtension 里；提前载入，类查找更稳。
    dlopen("/System/Library/Frameworks/NetworkExtension.framework/NetworkExtension", RTLD_NOW);

    Class controllerClass = NSClassFromString(@"VPNController");
    if (!controllerClass) controllerClass = NSClassFromString(@"VPNPreferencesController");
    if (!controllerClass) {
        self.available = NO;
        self.unavailableReason = @"当前系统没有 VPN 设置控制器";
        return;
    }

    @try {
        _controller = [[controllerClass alloc] init];
    } @catch (NSException *exception) {
        NSLog(@"[VPN切换] VPNController init failed: %@", exception);
        _controller = nil;
    }

    self.available = (_controller != nil) &&
        [_controller respondsToSelector:@selector(specifiers)];
    self.unavailableReason = self.available ? @"" : @"无法读取系统 VPN 列表";
    if (self.available) [self reloadEntries];
}

#pragma mark - 读取列表

- (NSArray<BCVVPNEntry *> *)reloadEntries {
    if (!_controller || ![_controller respondsToSelector:@selector(specifiers)]) {
        return @[];
    }

    NSArray *specifiers = nil;
    @try {
        specifiers = ((id (*)(id, SEL))objc_msgSend)(_controller, @selector(specifiers));
    } @catch (NSException *exception) {
        NSLog(@"[VPN切换] -specifiers failed: %@", exception);
        return _mutableEntries.copy;
    }
    if (![specifiers isKindOfClass:[NSArray class]]) return _mutableEntries.copy;

    NSMutableArray<BCVVPNEntry *> *result = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];

    // 用 NSClassFromString 取类，避免在二进制里留下 PSSpecifier 的静态类引用；
    // 这样 bundle 加载时不需要 Preferences.framework 已经存在。
    Class specifierClass = NSClassFromString(@"PSSpecifier");
    for (PSSpecifier *specifier in specifiers) {
        if (specifierClass && ![specifier isKindOfClass:specifierClass]) continue;

        NSString *name = nil;
        NSString *identifier = nil;
        NSInteger cellType = -1;
        NSDictionary *userInfo = nil;
        @try {
            name = [specifier respondsToSelector:@selector(name)] ? [specifier name] : nil;
            identifier = [specifier respondsToSelector:@selector(identifier)] ? [specifier identifier] : nil;
            cellType = [specifier respondsToSelector:@selector(cellType)] ? [specifier cellType] : -1;
            userInfo = [specifier respondsToSelector:@selector(userInfo)] ? [specifier userInfo] : nil;
        } @catch (NSException *exception) {
            continue;
        }
        if (![userInfo isKindOfClass:[NSDictionary class]]) continue;

        id serviceID = userInfo[@"vpn-service-id"];
        NSNumber *gradeNumber = userInfo[@"service-grade"];
        if (!serviceID || ![gradeNumber isKindOfClass:[NSNumber class]]) continue;
        if (cellType != BCVPSSpecifierCellTypeLinkList &&
            cellType != BCVPSSpecifierCellTypeAppVPN) continue;
        if (name.length == 0) name = identifier;
        if (name.length == 0) continue;

        NSUInteger grade = gradeNumber.unsignedIntegerValue;
        if (grade > BCVVPNGradeApp) continue;

        NSString *dedupeKey = [NSString stringWithFormat:@"%lu:%@", (unsigned long)grade, serviceID];
        if ([seen containsObject:dedupeKey]) continue;
        [seen addObject:dedupeKey];

        BCVVPNEntry *entry = [[BCVVPNEntry alloc] init];
        entry.name = name;
        entry.identifier = identifier.length ? identifier : name;
        entry.serviceID = serviceID;
        entry.grade = (BCVVPNGrade)grade;
        entry.specifier = specifier;
        [result addObject:entry];
    }

    _mutableEntries = result;
    _entries = result.copy;
    _lastReload = [NSDate date];
    self.available = YES;
    self.unavailableReason = @"";
    [self refreshStatuses];
    return _entries;
}

- (NSArray<BCVVPNEntry *> *)entries {
    if (_mutableEntries.count == 0 && self.available &&
        (!_lastReload || -[_lastReload timeIntervalSinceNow] > 3.0)) {
        [self reloadEntries];
    }
    return _entries ?: @[];
}

#pragma mark - 连接状态

- (id)bcv_connectionForEntry:(BCVVPNEntry *)entry {
    Class storeClass = NSClassFromString(@"VPNConnectionStore");
    if (!storeClass) return nil;
    if (![storeClass respondsToSelector:@selector(sharedInstance)]) return nil;
    id store = ((id (*)(id, SEL))objc_msgSend)(storeClass, @selector(sharedInstance));
    SEL selector = NSSelectorFromString(@"connectionWithServiceID:withGrade:");
    if (!store || ![store respondsToSelector:selector]) return nil;
    @try {
        return ((id (*)(id, SEL, id, NSUInteger))objc_msgSend)(store, selector,
                                                               entry.serviceID, entry.grade);
    } @catch (NSException *exception) {
        return nil;
    }
}

- (BOOL)bcv_connectionIsConnected:(id)connection {
    if (!connection) return NO;
    SEL selector = NSSelectorFromString(@"connected");
    if ([connection respondsToSelector:selector]) {
        @try { return ((BOOL (*)(id, SEL))objc_msgSend)(connection, selector); }
        @catch (NSException *exception) { return NO; }
    }
    selector = NSSelectorFromString(@"status");
    if ([connection respondsToSelector:selector]) {
        @try { return ((NSInteger (*)(id, SEL))objc_msgSend)(connection, selector) == 3; }
        @catch (NSException *exception) { return NO; }
    }
    return NO;
}

- (id)bcv_activeVPNIDForGrade:(NSUInteger)grade {
    Class storeClass = NSClassFromString(@"VPNConnectionStore");
    if (!storeClass || ![storeClass respondsToSelector:@selector(sharedInstance)]) return nil;
    id store = ((id (*)(id, SEL))objc_msgSend)(storeClass, @selector(sharedInstance));
    SEL selector = NSSelectorFromString(@"activeVPNIDWithGrade:");
    if (!store || ![store respondsToSelector:selector]) return nil;
    @try {
        return ((id (*)(id, SEL, NSUInteger))objc_msgSend)(store, selector, grade);
    } @catch (NSException *exception) {
        return nil;
    }
}

- (BOOL)refreshStatuses {
    if (_mutableEntries.count == 0) return NO;
    NSString *before = [self stateSignature];

    id personalActive = [self bcv_activeVPNIDForGrade:BCVVPNGradePersonal];
    id enterpriseActive = [self bcv_activeVPNIDForGrade:BCVVPNGradeEnterprise];

    for (BCVVPNEntry *entry in _mutableEntries) {
        BOOL connected = [self bcv_connectionIsConnected:[self bcv_connectionForEntry:entry]];
        entry.connected = connected;
        if (entry.grade == BCVVPNGradeApp) {
            // App VPN 没有系统级“当前配置”槽位，连接即选中。
            entry.selected = connected;
        } else {
            id activeID = entry.grade == BCVVPNGradePersonal ? personalActive : enterpriseActive;
            entry.selected = activeID &&
                ([activeID isEqual:entry.serviceID] ||
                 [[activeID description] isEqual:[entry.serviceID description]]);
        }
    }
    return ![before isEqualToString:[self stateSignature]];
}

- (BOOL)anyConnected {
    for (BCVVPNEntry *entry in _mutableEntries) {
        if (entry.connected) return YES;
    }
    return NO;
}

- (BCVVPNEntry *)connectedEntry {
    for (BCVVPNEntry *entry in _mutableEntries) {
        if (entry.connected) return entry;
    }
    return nil;
}

- (NSString *)stateSignature {
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithCapacity:_mutableEntries.count];
    for (BCVVPNEntry *entry in _mutableEntries) {
        [parts addObject:[NSString stringWithFormat:@"%lu:%@:%d:%d:%@",
                          (unsigned long)entry.grade, entry.serviceID,
                          entry.connected, entry.selected, entry.name ?: @""]];
    }
    [parts sortUsingSelector:@selector(compare:)];
    return [parts componentsJoinedByString:@"|"];
}

#pragma mark - 选择与开关

- (BCVVPNEntry *)entryMatchingLastUsed {
    if (_lastUsedServiceID.length == 0) return nil;
    for (BCVVPNEntry *entry in _mutableEntries) {
        if (entry.grade == _lastUsedGrade &&
            [[entry.serviceID description] isEqual:_lastUsedServiceID]) {
            return entry;
        }
    }
    return nil;
}

- (BCVVPNEntry *)preferredEntry {
    BCVVPNEntry *remembered = [self entryMatchingLastUsed];
    // App VPN 没有系统选中槽位，上次用过的 App 隧道优先；
    // 系统 VPN 则以“设置里当前选中的那一条”为准，避免手动改过设置后被旧记忆覆盖。
    if (remembered && remembered.grade == BCVVPNGradeApp) return remembered;

    for (BCVVPNEntry *entry in _mutableEntries) {
        if (entry.grade != BCVVPNGradeApp && entry.selected) return entry;
    }
    if (remembered) return remembered;
    for (BCVVPNEntry *entry in _mutableEntries) {
        if (entry.connected) return entry;
    }
    for (BCVVPNEntry *entry in _mutableEntries) {
        if (entry.grade != BCVVPNGradeApp) return entry;
    }
    return _mutableEntries.firstObject;
}

- (void)rememberEntry:(BCVVPNEntry *)entry {
    if (!entry) return;
    _lastUsedServiceID = [entry.serviceID description];
    _lastUsedGrade = entry.grade;
    [_defaults setObject:_lastUsedServiceID forKey:kBCVLastServiceIDKey];
    [_defaults setInteger:(NSInteger)_lastUsedGrade forKey:kBCVLastGradeKey];
    if (entry.grade == BCVVPNGradeApp) {
        _lastAppServiceID = _lastUsedServiceID;
        [_defaults setObject:_lastAppServiceID forKey:kBCVLastAppServiceIDKey];
    }
    [_defaults synchronize];
}

- (BOOL)bcv_setEntry:(BCVVPNEntry *)entry connected:(BOOL)connected {
    if (!entry) return NO;

    // App VPN 没有系统配置可切，直接操作隧道。
    if (entry.grade == BCVVPNGradeApp) {
        id connection = [self bcv_connectionForEntry:entry];
        SEL direct = NSSelectorFromString(connected ? @"connect" : @"disconnect");
        if (![connection respondsToSelector:direct]) {
            NSLog(@"[VPN切换] App VPN 隧道方法不可用: %@", entry.name);
            return NO;
        }
        @try {
            ((void (*)(id, SEL))objc_msgSend)(connection, direct);
            return YES;
        } @catch (NSException *exception) {
            NSLog(@"[VPN切换] App VPN 隧道操作失败: %@", exception);
            return NO;
        }
    }

    // 系统 VPN 必须走设置里的开关：它会先切换“当前配置”再连接。
    // 只调 VPNConnection connect 时，切到另一条会因为系统配置没切过去而超时。
    SEL primary = entry.grade == BCVVPNGradePersonal
        ? NSSelectorFromString(@"setPersonalVPNActive:specifier:")
        : NSSelectorFromString(@"setEnterpriseVPNActive:specifier:");
    SEL fallback = entry.grade == BCVVPNGradePersonal
        ? NSSelectorFromString(@"setEnterpriseVPNActive:specifier:")
        : NSSelectorFromString(@"setPersonalVPNActive:specifier:");
    SEL target = [_controller respondsToSelector:primary] ? primary :
                 ([_controller respondsToSelector:fallback] ? fallback : NULL);
    if (target) {
        @try {
            ((void (*)(id, SEL, BOOL, id))objc_msgSend)(_controller, target, connected, entry.specifier);
            return YES;
        } @catch (NSException *exception) {
            NSLog(@"[VPN切换] 系统 VPN 开关失败: %@", exception);
        }
    }

    // 老系统兜底：直接操作隧道。
    id connection = [self bcv_connectionForEntry:entry];
    SEL direct = NSSelectorFromString(connected ? @"connect" : @"disconnect");
    if ([connection respondsToSelector:direct]) {
        @try {
            ((void (*)(id, SEL))objc_msgSend)(connection, direct);
            return YES;
        } @catch (NSException *exception) {
            NSLog(@"[VPN切换] VPN 隧道操作失败: %@", exception);
        }
    }
    return NO;
}

- (BCVVPNEntry *)bcv_reloadedEntryForEntry:(BCVVPNEntry *)entry {
    if (!entry) return nil;
    [self reloadEntries];
    for (BCVVPNEntry *candidate in _mutableEntries) {
        if (candidate.grade == entry.grade &&
            [[candidate.serviceID description] isEqual:[entry.serviceID description]]) {
            return candidate;
        }
    }
    return entry;
}

- (BOOL)activateEntry:(BCVVPNEntry *)entry {
    if (!entry) return NO;
    [self rememberEntry:entry];

    if (entry.grade == BCVVPNGradeApp) {
        // App VPN 没有全局选中槽位：先停掉当前系统 VPN 和模块上次启动的 App 隧道，
        // 再请求这一条隧道连接。其它客户端自己管理的隧道不碰。
        for (BCVVPNEntry *candidate in _mutableEntries) {
            if (candidate.grade != BCVVPNGradeApp && candidate.selected && candidate.connected) {
                [self bcv_setEntry:candidate connected:NO];
            }
        }
        if (_lastAppServiceID.length && ![_lastAppServiceID isEqual:[entry.serviceID description]]) {
            for (BCVVPNEntry *candidate in _mutableEntries) {
                if (candidate.grade == BCVVPNGradeApp && candidate.connected &&
                    [[candidate.serviceID description] isEqual:_lastAppServiceID]) {
                    [self bcv_setEntry:candidate connected:NO];
                }
            }
        }
        _lastAppServiceID = [entry.serviceID description];
        [_defaults setObject:_lastAppServiceID forKey:kBCVLastAppServiceIDKey];
        return [self bcv_setEntry:entry connected:YES];
    }

    BOOL sent = NO;
    if ([_controller respondsToSelector:@selector(changeActiveVPN:)]) {
        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(_controller, @selector(changeActiveVPN:), entry.specifier);
            sent = YES;
        } @catch (NSException *exception) {
            NSLog(@"[VPN切换] 选择 VPN 失败: %@", exception);
        }
    }
    // 系统把新配置写成 current 需要一点时间，且 changeActiveVPN: 会重建 specifier。
    // 立刻用旧/新 specifier 拨号都可能打到上一条配置上，表现为「切过去了但连不上」。
    // 延迟 0.35s 后重新加载列表，取到当前 specifier 再拨号。
    NSUInteger token = ++_activationToken;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        BCVVPNStore *store = weakSelf;
        if (!store || store->_activationToken != token) return;   // 期间又切了/断开了，作废
        BCVVPNEntry *fresh = [store bcv_reloadedEntryForEntry:entry];
        if (fresh) [store bcv_setEntry:fresh connected:YES];
    });

    // 切到系统 VPN 时，把模块上次启动的 App 隧道收起来，避免两个隧道同时在线。
    if (_lastAppServiceID.length) {
        for (BCVVPNEntry *candidate in _mutableEntries) {
            if (candidate.grade == BCVVPNGradeApp && candidate.connected &&
                [[candidate.serviceID description] isEqual:_lastAppServiceID]) {
                [self bcv_setEntry:candidate connected:NO];
            }
        }
    }
    return sent;
}

- (BOOL)disconnectAll {
    _activationToken++;   // 取消尚未执行的延迟拨号
    BOOL sent = NO;
    BOOL hadConnected = NO;
    for (BCVVPNEntry *entry in _mutableEntries) {
        if (!entry.connected) continue;
        hadConnected = YES;
        if ([self bcv_setEntry:entry connected:NO]) sent = YES;
    }
    return sent || !hadConnected;
}

- (BOOL)disconnectEntry:(BCVVPNEntry *)entry {
    if (!entry) return NO;
    _activationToken++;
    return [self bcv_setEntry:entry connected:NO];
}

- (BOOL)setDesiredState:(BOOL)desired {
    [self refreshStatuses];
    BOOL connected = [self anyConnected];
    // 关闭时总是发一次断开请求，不能因为“还没连上”就提前返回：
    // 连接中的隧道也需要被取消。
    if (!desired) return [self disconnectAll];
    if (connected) return YES;

    BCVVPNEntry *entry = [self preferredEntry];
    if (!entry) {
        self.unavailableReason = self.available ? @"没有可用的 VPN 配置" : self.unavailableReason;
        return NO;
    }
    return [self activateEntry:entry];
}

@end
