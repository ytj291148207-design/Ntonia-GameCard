#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <math.h>
#import <dlfcn.h>

// 读 Apple 私有 HID 传感器，拿两样东西：
//   0xff08 电源页   usage 2 = 电流(A)、usage 3 = 电压(V)
//   0xff00 厂商页   usage 5 = 温度(°C)
//
// 这些就是 iOS 自己控制充电时看的传感器。沙盒 App 每个进程只能建一个 client，
// 越狱进程没这个限制，但仍然只建一个反复用——建多了每个服务都会返回 NaN。
//
// 名字因机型而异（VQ0u/IQ0u/VQ0l/IQ0B/VP0u 是 iPhone 14/15 这一代），所以这里
// 不写死任何服务名，把整页读回来交给上层按名字片段匹配；匹配不上就不显示。

typedef CFTypeRef (*BCHIDCreateFn)(CFAllocatorRef);
typedef void (*BCHIDSetMatchingFn)(CFTypeRef, CFDictionaryRef);
typedef CFArrayRef (*BCHIDCopyServicesFn)(CFTypeRef);
typedef CFTypeRef (*BCHIDCopyPropertyFn)(CFTypeRef, CFStringRef);
typedef CFTypeRef (*BCHIDCopyEventFn)(CFTypeRef, int64_t, int32_t, int64_t);
typedef double (*BCHIDGetFloatFn)(CFTypeRef, int32_t);

static BCHIDSetMatchingFn gSetMatching = NULL;
static BCHIDCopyServicesFn gCopyServices = NULL;
static BCHIDCopyPropertyFn gCopyProperty = NULL;
static BCHIDCopyEventFn gCopyEvent = NULL;
static BCHIDGetFloatFn gGetFloat = NULL;
static CFTypeRef gHIDClient = NULL;
static BOOL gHIDReady = NO;
static dispatch_once_t gHIDOnce;

static void BCHIDSetup(void) {
    dispatch_once(&gHIDOnce, ^{
        void *handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW);
        if (!handle) return;
        gSetMatching  = (BCHIDSetMatchingFn)dlsym(handle, "IOHIDEventSystemClientSetMatching");
        gCopyServices = (BCHIDCopyServicesFn)dlsym(handle, "IOHIDEventSystemClientCopyServices");
        gCopyProperty = (BCHIDCopyPropertyFn)dlsym(handle, "IOHIDServiceClientCopyProperty");
        gCopyEvent    = (BCHIDCopyEventFn)dlsym(handle, "IOHIDServiceClientCopyEvent");
        gGetFloat     = (BCHIDGetFloatFn)dlsym(handle, "IOHIDEventGetFloatValue");
        BCHIDCreateFn create = (BCHIDCreateFn)dlsym(handle, "IOHIDEventSystemClientCreate");
        if (!create || !gSetMatching || !gCopyServices || !gCopyProperty || !gCopyEvent || !gGetFloat) return;
        gHIDClient = create(kCFAllocatorDefault);
        gHIDReady = (gHIDClient != NULL);
    });
}

// 按一个匹配字典枚举服务并读值。eventType: 25=电源、15=温度。
static NSArray<NSDictionary *> *BCHIDReadPage(NSDictionary *matching, int64_t eventType) {
    if (!gHIDReady) return @[];
    gSetMatching(gHIDClient, (__bridge CFDictionaryRef)matching);
    CFArrayRef services = gCopyServices(gHIDClient);
    if (!services) return @[];

    NSMutableArray *out = [NSMutableArray array];
    CFIndex count = CFArrayGetCount(services);
    for (CFIndex i = 0; i < count; i++) {
        CFTypeRef service = CFArrayGetValueAtIndex(services, i);
        CFTypeRef event = gCopyEvent(service, eventType, 0, 0);
        if (!event) continue;
        double value = gGetFloat(event, (int32_t)(eventType << 16));
        CFRelease(event);
        if (!isfinite(value)) continue;

        // Product 不保证是字符串：某些服务是 CFNumber 甚至 CFData，强转会崩。
        CFTypeRef nameRef = gCopyProperty(service, CFSTR("Product"));
        NSString *name = @"";
        if (nameRef) {
            if (CFGetTypeID(nameRef) == CFStringGetTypeID()) {
                name = (__bridge_transfer NSString *)nameRef;
            } else {
                if (CFGetTypeID(nameRef) == CFNumberGetTypeID()) {
                    name = [(__bridge_transfer NSNumber *)nameRef stringValue];
                } else {
                    CFRelease(nameRef);
                }
            }
        }
        if (name.length == 0) continue;
        [out addObject:@{@"name": name, @"v": @(value)}];
    }
    CFRelease(services);
    return out;
}

// 返回：
//   power  电源页全部读数，按名字索引（VQ0u/IQ0u/VQ0l/IQ0B/VP0u…）
//   temps  温度页全部读数 [{name, v}]，已过滤掉不可能的温度
// 读不到返回 nil（老系统 / 符号缺失 / 权限不足），上层隐藏对应卡片。
NSDictionary *BCReadHIDSensors(void) {
    BCHIDSetup();
    if (!gHIDReady) return nil;

    NSArray *powerList = BCHIDReadPage(@{@"PrimaryUsagePage": @(0xff08)}, 25);
    NSArray *tempList  = BCHIDReadPage(@{@"PrimaryUsagePage": @(0xff00),
                                         @"PrimaryUsage": @(5)}, 15);

    NSMutableDictionary *power = [NSMutableDictionary dictionary];
    for (NSDictionary *item in powerList) {
        // 同名服务会有多个（例如四条 gas gauge），保留第一个，跟旧版行为一致
        if (!power[item[@"name"]]) power[item[@"name"]] = item[@"v"];
    }

    // 温度合理性：-40~150°C 之外是哨兵值或读错的计数器，不是温度。
    NSMutableArray *temps = [NSMutableArray array];
    for (NSDictionary *item in tempList) {
        double c = [item[@"v"] doubleValue];
        if (c > -40.0 && c < 150.0) [temps addObject:item];
    }
    [temps sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [b[@"v"] doubleValue] > [a[@"v"] doubleValue] ? NSOrderedAscending : NSOrderedDescending;
    }];

    return @{@"power": power, @"temps": temps};
}

// 从电源页读数里按名字片段找值。nameFragments 里任意一个命中即可。
double BCHIDPowerValue(NSDictionary *power, NSArray<NSString *> *nameFragments) {
    if (![power isKindOfClass:[NSDictionary class]]) return -1;
    for (NSString *name in power) {
        for (NSString *frag in nameFragments) {
            if ([name rangeOfString:frag options:NSCaseInsensitiveSearch].location != NSNotFound) {
                return [power[name] doubleValue];
            }
        }
    }
    return -1;
}
