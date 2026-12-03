#import "VPNStore.h"
#import "PSSpecifier.h"
#import <dlfcn.h>
#import <objc/message.h>

// Built against VPNController, the private class behind Settings > VPN on
// iOS 16 (successor to the older, no-longer-present VPNNEController).
// _controller is typed `id` since no header declares its real interface.
@interface BCVPNStore ()
- (id)bcv_connectionForEntry:(BCVPNEntry *)entry;
- (BOOL)bcv_entryIsConnected:(BCVPNEntry *)entry;
- (BOOL)bcv_entryIsCurrent:(BCVPNEntry *)entry;
- (void)bcv_setEntry:(BCVPNEntry *)entry connected:(BOOL)connected;
@end

@implementation BCVPNEntry
@end

@implementation BCVPNStore {
    id _controller;
    id _lastActivatedServiceID;
    NSUInteger _lastActivatedGrade;
}

+ (instancetype)sharedStore {
    static BCVPNStore *shared;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[BCVPNStore alloc] init];
    });
    return shared;
}

- (instancetype)init {
    if ((self = [super init])) [self bcv_setUp];
    return self;
}

- (void)bcv_setUp {
    NSString *bundlePath = @"/System/Library/PreferenceBundles/VPNPreferences.bundle/VPNPreferences";
    void *handle = dlopen([bundlePath fileSystemRepresentation], RTLD_NOW);
    if (!handle) {
        return;
    }

    Class controllerClass = NSClassFromString(@"VPNController");
    if (!controllerClass) {
        return;
    }

    @try {
        _controller = [[controllerClass alloc] init];
    } @catch (NSException *exception) {
        _controller = nil;
    }
}

- (BOOL)available {
    return _controller != nil;
}

- (NSArray<BCVPNEntry *> *)availableVPNs {
    if (!_controller || ![_controller respondsToSelector: @selector(specifiers)]) {
        return @[];
    }

    NSArray<PSSpecifier *> *specifiers = nil;
    @try {
        // No @interface declares -specifiers on this dynamically-typed
        // controller, so a plain message send won't compile.
        specifiers = ((id (*)(id, SEL)) objc_msgSend)(_controller, @selector(specifiers));
    } @catch (NSException *exception) {
        return @[];
    }

    NSMutableArray<BCVPNEntry *> *entries = [NSMutableArray array];
    for (PSSpecifier *specifier in specifiers) {
        NSString *name = nil;
        NSInteger cellType = -1;
        NSDictionary *userInfo = nil;
        @try {
            name = [specifier respondsToSelector: @selector(name)] ? [specifier name] : nil;
            cellType = [specifier respondsToSelector: @selector(cellType)] ? [specifier cellType] : -1;
            userInfo = [specifier respondsToSelector: @selector(userInfo)] ? [specifier userInfo] : nil;
        } @catch (NSException *exception) {
            continue;
        }

        id serviceID = userInfo[@"vpn-service-id"];
        NSNumber *gradeNumber = userInfo[@"service-grade"];
        if (!serviceID || ![gradeNumber respondsToSelector: @selector(unsignedIntegerValue)] ||
            (cellType != BCVPNSpecifierCellTypeLinkList && cellType != BCVPNSpecifierCellTypeAppVPN) ||
            name.length == 0) {
            continue;
        }
        NSUInteger grade = [gradeNumber unsignedIntegerValue];
        if (grade != 0 && grade != 1 && grade != 2) continue;

        BCVPNEntry *entry = [[BCVPNEntry alloc] init];
        entry.displayName = name;
        entry.identifier = [specifier respondsToSelector: @selector(identifier)] ? [specifier identifier] : name;
        entry.serviceID = serviceID;
        entry.grade = grade;
        entry.specifier = specifier;
        entry.connected = [self bcv_entryIsConnected: entry];
        entry.active = grade == 2 ? entry.connected : [self bcv_entryIsCurrent: entry];
        [entries addObject: entry];
    }
    return entries;
}

- (id)bcv_connectionForEntry:(BCVPNEntry *)entry {
    Class storeClass = NSClassFromString(@"VPNConnectionStore");
    if (![storeClass respondsToSelector: @selector(sharedInstance)]) return nil;
    id store = ((id (*)(id, SEL)) objc_msgSend)(storeClass, @selector(sharedInstance));
    SEL selector = NSSelectorFromString(@"connectionWithServiceID:withGrade:");
    if (![store respondsToSelector: selector]) return nil;
    @try {
        return ((id (*)(id, SEL, id, NSUInteger)) objc_msgSend)(store, selector, entry.serviceID, entry.grade);
    } @catch (NSException *exception) {
        return nil;
    }
}

- (BOOL)bcv_entryIsConnected:(BCVPNEntry *)entry {
    id connection = [self bcv_connectionForEntry: entry];
    // VPNConnection.connected is status==3. Do not use
    // notDisconnectedOrDisconnecting: App VPNs can retain cached sessions after
    // Settings reports them as OFF.
    SEL selector = NSSelectorFromString(@"connected");
    if ([connection respondsToSelector: selector]) {
        @try { return ((BOOL (*)(id, SEL)) objc_msgSend)(connection, selector); }
        @catch (NSException *exception) { return NO; }
    }
    selector = NSSelectorFromString(@"status");
    if ([connection respondsToSelector: selector]) {
        @try { return ((NSUInteger (*)(id, SEL)) objc_msgSend)(connection, selector) == 3; }
        @catch (NSException *exception) { return NO; }
    }
    return NO;
}

- (BOOL)bcv_entryIsCurrent:(BCVPNEntry *)entry {
    if (entry.grade == 2) return [self bcv_entryIsConnected: entry];
    Class storeClass = NSClassFromString(@"VPNConnectionStore");
    if (![storeClass respondsToSelector: @selector(sharedInstance)]) return NO;
    id store = ((id (*)(id, SEL)) objc_msgSend)(storeClass, @selector(sharedInstance));
    SEL selector = NSSelectorFromString(@"activeVPNIDWithGrade:");
    if (![store respondsToSelector: selector]) return NO;
    @try {
        id activeID = ((id (*)(id, SEL, NSUInteger)) objc_msgSend)(store, selector, entry.grade);
        return activeID && [activeID isEqual: entry.serviceID];
    } @catch (NSException *exception) {
        return NO;
    }
}

- (BOOL)bcv_selectSystemEntry:(BCVPNEntry *)entry {
    if (entry.grade == 2 || !entry.specifier ||
        ![_controller respondsToSelector: @selector(changeActiveVPN:)]) return NO;
    @try {
        ((void (*)(id, SEL, id)) objc_msgSend)(_controller, @selector(changeActiveVPN:), entry.specifier);
    } @catch (NSException *exception) {
        NSLog(@"[BetterCCVPN] Settings selection request failed");
        return NO;
    }
    return [self bcv_entryIsCurrent: entry];
}

- (void)bcv_setEntry:(BCVPNEntry *)entry connected:(BOOL)connected {
    if (!entry) return;
    if (entry.grade == 2) {
        id connection = [self bcv_connectionForEntry: entry];
        SEL selector = NSSelectorFromString(connected ? @"connect" : @"disconnect");
        if (![connection respondsToSelector: selector]) {
            NSLog(@"[BetterCCVPN] App VPN tunnel method unavailable");
            return;
        }
        @try { ((void (*)(id, SEL)) objc_msgSend)(connection, selector); }
        @catch (NSException *exception) { NSLog(@"[BetterCCVPN] App VPN tunnel request failed"); }
        return;
    }
    SEL selector = entry.grade == 1
        ? @selector(setPersonalVPNActive:specifier:)
        : @selector(setEnterpriseVPNActive:specifier:);
    if (![_controller respondsToSelector: selector]) return;
    @try { ((void (*)(id, SEL, BOOL, id)) objc_msgSend)(_controller, selector, connected, entry.specifier); }
    @catch (NSException *exception) { NSLog(@"[BetterCCVPN] VPN connection request failed"); }
}

// Selected profile and established tunnel are separate system states. The
// compact tile reflects connection status; expanded-row checkmarks still show
// the selected Personal/Enterprise profile and connected App VPN tunnels.
- (BOOL)isAnyVPNActive {
    for (BCVPNEntry *entry in [self availableVPNs]) {
        if (entry.connected) return YES;
    }
    return NO;
}

- (void)setAnyVPNActive:(BOOL)active {
    NSArray<BCVPNEntry *> *entries = [self availableVPNs];
    if (!active) {
        BCVPNEntry *target = nil;
        // Prefer the exact tunnel this module last selected. If the module was
        // just installed/restarted, fall back to one connected configured VPN.
        for (BCVPNEntry *entry in entries) {
            if (entry.connected && entry.grade == _lastActivatedGrade &&
                _lastActivatedServiceID && [entry.serviceID isEqual:_lastActivatedServiceID]) {
                target = entry;
                break;
            }
        }
        if (!target) {
            for (BCVPNEntry *entry in entries) {
                if (!entry.connected || entry.grade == 2) continue;
                if (entry.active) { target = entry; break; }
            }
        }
        if (!target) {
            BCVPNEntry *onlyAppTunnel = nil;
            NSUInteger connectedAppTunnels = 0;
            for (BCVPNEntry *entry in entries) {
                if (entry.grade == 2 && entry.connected) {
                    onlyAppTunnel = entry;
                    connectedAppTunnels++;
                }
            }
            if (connectedAppTunnels == 1) target = onlyAppTunnel;
        }
        if (target) [self bcv_setEntry:target connected:NO];
        return;
    }

    BCVPNEntry *target = nil;
    if (_lastActivatedServiceID) {
        for (BCVPNEntry *entry in entries) {
            if (entry.grade == _lastActivatedGrade &&
                [entry.serviceID isEqual:_lastActivatedServiceID]) { target = entry; break; }
        }
    }
    if (!target) {
        for (BCVPNEntry *entry in entries) {
            if (entry.grade != 2 && entry.active) { target = entry; break; }
        }
    }
    if (!target) target = entries.firstObject;
    if (target) [self activateEntry:target];
}

- (void)activateEntry:(BCVPNEntry *)entry {
    if (!entry) return;

    NSArray<BCVPNEntry *> *entries = [self availableVPNs];
    BCVPNEntry *previous = nil;
    if (_lastActivatedServiceID) {
        for (BCVPNEntry *candidate in entries) {
            if (candidate.grade == _lastActivatedGrade &&
                [candidate.serviceID isEqual:_lastActivatedServiceID]) {
                previous = candidate;
                break;
            }
        }
    }

    if (entry.grade == 2) {
        // iOS has no globally selected profile ID for App VPN grade 2. Ask
        // the system VPNConnection object to start this exact provider tunnel.
        // Stop only the system-selected classic tunnel or prior module choice;
        // leave unrelated managed/per-app tunnels alone.
        for (BCVPNEntry *candidate in entries) {
            if (!candidate.connected || candidate.grade == 2 || !candidate.active) continue;
            [self bcv_setEntry:candidate connected:NO];
        }
        if (previous && previous.connected && previous.grade == 2 &&
            ![previous.serviceID isEqual:entry.serviceID]) {
            [self bcv_setEntry:previous connected:NO];
        }
        _lastActivatedServiceID = entry.serviceID;
        _lastActivatedGrade = entry.grade;
        [self bcv_setEntry:entry connected:YES];
        return;
    }

    // Reuse the Settings action to persist the service UUID/grade. Only start
    // after the system's active VPN ID confirms this exact row is selected.
    if (![_controller respondsToSelector:@selector(changeActiveVPN:)]) return;
    @try {
        ((void (*)(id, SEL, id))objc_msgSend)(_controller, @selector(changeActiveVPN:), entry.specifier);
    } @catch (NSException *exception) {
        NSLog(@"[BetterCCVPN] Settings VPN selection failed");
        return;
    }
    if (![self bcv_entryIsCurrent:entry]) {
        NSLog(@"[BetterCCVPN] Settings VPN selection not confirmed");
        return;
    }
    if (previous && previous.grade == 2 && previous.connected) {
        [self bcv_setEntry:previous connected:NO];
    }
    _lastActivatedServiceID = entry.serviceID;
    _lastActivatedGrade = entry.grade;
    [self bcv_setEntry:entry connected:YES];
}

@end
