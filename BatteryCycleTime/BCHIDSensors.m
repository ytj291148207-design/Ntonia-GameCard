#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <math.h>
#import <dlfcn.h>

// 读 Apple 私有 HID 传感器，数据源与系统自己控制充电时看的一致：
//   0xff08 电源页   usage 2 = 电流(A)、usage 3 = 电压(V)
//   0xff00 厂商页   usage 5 = 温度(°C)
//
// 两个页分开缓存服务列表：枚举服务（SetMatching + CopyServices）比读值贵一个量级，
// 而传感器只在插电后出现，所以每 8 秒重扫一次、中间每秒只 CopyEvent。
//
// 名字因机型而异（VQ0u/IQ0u/VQ0l/IQ0B/VP0u 是 iPhone 14/15 这一代），这里不写死
// 任何服务名，把整页读回来按名字片段匹配；匹配不上就不显示，绝不编数。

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

// 服务列表缓存。CFArray 里的 service client 由我们 retain，重扫时统一释放；
// 服务消失（拔线）后 CopyEvent 会返回 NULL，调用方按「这一帧没数据」处理。
static CFArrayRef gPowerCache = NULL;
static CFArrayRef gTempCache = NULL;
static NSTimeInterval gCacheStamp = 0;
static const NSTimeInterval BCHIDRescanInterval = 8.0;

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

// Product 不保证是字符串：某些服务是 CFNumber 甚至 CFData，强转会崩。
static NSString *BCHIDServiceName(CFTypeRef service) {
    CFTypeRef nameRef = gCopyProperty(service, CFSTR("Product"));
    if (!nameRef) return @"";
    NSString *name = @"";
    CFTypeID type = CFGetTypeID(nameRef);
    if (type == CFStringGetTypeID()) {
        name = (__bridge_transfer NSString *)nameRef;
    } else if (type == CFNumberGetTypeID()) {
        name = [(__bridge_transfer NSNumber *)nameRef stringValue];
    } else {
        CFRelease(nameRef);
    }
    return [name isKindOfClass:[NSString class]] ? name : @"";
}

static CFArrayRef BCHIDCopyCachedServices(NSDictionary *matching, BOOL tempPage) {
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    CFArrayRef *slot = tempPage ? &gTempCache : &gPowerCache;
    if (*slot && now - gCacheStamp < BCHIDRescanInterval) return (CFArrayRef)CFRetain(*slot);

    gSetMatching(gHIDClient, (__bridge CFDictionaryRef)matching);
    CFArrayRef services = gCopyServices(gHIDClient);
    if (*slot) CFRelease(*slot);
    *slot = services ? (CFArrayRef)CFRetain(services) : NULL;
    gCacheStamp = now;
    if (services) CFRelease(services);
    return *slot ? (CFArrayRef)CFRetain(*slot) : NULL;
}

// 读一页的原始值。eventType: 25=电源、15=温度。
static NSArray<NSDictionary *> *BCHIDReadPage(NSDictionary *matching, int64_t eventType, BOOL tempPage) {
    if (!gHIDReady) return @[];
    CFArrayRef services = BCHIDCopyCachedServices(matching, tempPage);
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

        NSString *name = BCHIDServiceName(service);
        if (name.length == 0) continue;
        [out addObject:@{@"name": name, @"v": @(value)}];
    }
    CFRelease(services);
    return out;
}

#pragma mark - 温度分区

// 名字按「词首」匹配，避免 cellular 被当成 cell（电池）、surface 被当成 rf（射频）。
static NSString *BCTempZone(NSString *name) {
    NSMutableArray<NSString *> *words = [NSMutableArray array];
    NSString *lower = name.lowercaseString;
    NSArray *parts = [lower componentsSeparatedByCharactersInSet:
                      [[NSCharacterSet alphanumericCharacterSet] invertedSet]];
    for (NSString *p in parts) if (p.length) [words addObject:p];

    BOOL (^has)(NSArray<NSString *> *) = ^BOOL(NSArray<NSString *> *keys) {
        for (NSString *k in keys) {
            for (NSString *w in words) if ([w hasPrefix:k]) return YES;
        }
        return NO;
    };
    if (has(@[@"unknown"])) return @"unnamed";
    if (has(@[@"modem", @"baseband", @"wifi", @"antenna", @"cellular", @"nfc", @"uwb", @"bt"])) return @"radio";
    if (has(@[@"cam"])) return @"camera";
    if (has(@[@"wlc", @"coil", @"magsafe", @"wireless", @"qi"])) return @"wireless";
    if (has(@[@"charger", @"chg", @"tcpm", @"usb", @"vbus", @"tq0"])) return @"charger";
    if (has(@[@"battery", @"batt", @"gauge", @"gas", @"cell", @"pack"])) return @"battery";
    if (has(@[@"nand", @"ssd", @"flash", @"nvme"])) return @"storage";
    if (has(@[@"display", @"lcd", @"oled", @"backlight"])) return @"display";
    if (has(@[@"tdie", @"tcal", @"soc", @"cpu", @"gpu", @"ane", @"pmu", @"die"])) return @"soc";
    if (has(@[@"skin", @"chassis", @"enclosure", @"front", @"back", @"rear", @"case"])) return @"surface";
    return @"other";
}

NSString *BCTempZoneTitle(NSString *zone) {
    if ([zone isEqualToString:@"battery"])  return @"电池";
    if ([zone isEqualToString:@"charger"])  return @"充电 IC";
    if ([zone isEqualToString:@"soc"])      return @"SoC";
    if ([zone isEqualToString:@"wireless"]) return @"无线线圈";
    if ([zone isEqualToString:@"storage"])  return @"闪存";
    if ([zone isEqualToString:@"radio"])    return @"射频";
    if ([zone isEqualToString:@"display"])  return @"屏幕";
    if ([zone isEqualToString:@"camera"])   return @"相机";
    if ([zone isEqualToString:@"surface"])  return @"外壳";
    if ([zone isEqualToString:@"unnamed"])  return @"未命名";
    return @"其他";
}

// 「Unknown Source」是系统没给名字的传感器。它的 0.0 是没数据，但 40~60 这种读数
// 是真的——上一版一律按占位名丢掉，结果机身最高温一直偏低（真机实测有 19 颗这样
// 的传感器，温度从 51.9 一路排到 42，全被扔了）。现在只拒绝明显不像机身温度的读数。
static BOOL BCTempUsable(NSString *name, double c) {
    if (name.length == 0) return NO;
    if ([name isEqualToString:@"?"]) return NO;
    if (!(c > 1.0 && c < 110.0)) return NO;
    NSString *low = name.lowercaseString;
    if ([low containsString:@"unknown"]) return c > 20.0;
    return YES;
}

#pragma mark - 对外接口

// 返回：
//   power   电源页 {name: value}
//   temps   温度页 [{name, v, zone, title}]，已过滤并按温度降序
// 读不到返回 nil（老系统 / 符号缺失 / 权限不足），上层隐藏对应卡片。
NSDictionary *BCReadHIDSensors(void) {
    BCHIDSetup();
    if (!gHIDReady) return nil;

    NSArray *powerList = BCHIDReadPage(@{@"PrimaryUsagePage": @(0xff08)}, 25, NO);
    NSArray *tempList  = BCHIDReadPage(@{@"PrimaryUsagePage": @(0xff00),
                                         @"PrimaryUsage": @(5)}, 15, YES);

    NSMutableDictionary *power = [NSMutableDictionary dictionary];
    for (NSDictionary *item in powerList) {
        // 同名服务会有多个（例如四条 gas gauge），保留第一个
        if (!power[item[@"name"]]) power[item[@"name"]] = item[@"v"];
    }

    // all 保留原始读数（含被判为不可用的），供「传感器明细」页核对：
    // 用户能看到 51.0°C 到底出自哪一颗、叫什么名字、被归到哪个区。
    NSMutableArray *all = [NSMutableArray array];
    NSMutableArray *temps = [NSMutableArray array];
    for (NSDictionary *item in tempList) {
        NSString *name = item[@"name"];
        double c = [item[@"v"] doubleValue];
        NSString *zone = BCTempZone(name);
        BOOL ok = BCTempUsable(name, c);
        NSString *why = nil;
        if (!ok) {
            NSString *low = name.lowercaseString;
            if (c <= 1.0) why = @"值为 0";
            else if (c >= 110.0) why = @"超出范围";
            else if ([low containsString:@"unknown"]) why = @"低于 20°C";
            else why = @"不可用";
        }
        [all addObject:@{@"name": name, @"v": @(c), @"zone": zone,
                         @"title": BCTempZoneTitle(zone), @"ok": @(ok),
                         @"why": why ?: @""}];
        if (!ok) continue;
        [temps addObject:@{@"name": name, @"v": @(c), @"zone": zone,
                           @"title": BCTempZoneTitle(zone)}];
    }
    [temps sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        double va = [a[@"v"] doubleValue], vb = [b[@"v"] doubleValue];
        if (va == vb) return NSOrderedSame;
        return va > vb ? NSOrderedAscending : NSOrderedDescending;
    }];

    return @{@"power": power, @"temps": temps, @"all": all};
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

// 单芯锂电的静息电压曲线（每 10% 一个点）。只在两条读数路径都给出不可信的
// 低压时用来兜底：充电被温控暂停时，ChargingVoltage 会消失，IOKit 的 Voltage
// 和 HID 的 VQ0l 都退回保护板输出侧的 3.3V 左右，乘电流会把电池功率算少 15%。
static double BCOCVFromPercent(double pct) {
    static const double v[] = {3.30, 3.55, 3.65, 3.72, 3.78, 3.82,
                               3.87, 3.92, 3.98, 4.06, 4.18};
    if (pct <= 0) return v[0];
    if (pct >= 100) return v[10];
    double pos = pct / 10.0;
    int i = (int)pos;
    if (i > 9) i = 9;
    double f = pos - i;
    return v[i] * (1.0 - f) + v[i + 1] * f;
}

// 充电器输入 → 电芯的功率轨道。
// USB-C 用 VQ0u/IQ0u，MagSafe 用 VQ1u/IQ1u；电芯侧优先 IOKit 的电压电流，
// HID（VP0u/VQ0l + IQ0B）只做兜底——bat 传 nil 时就只剩 HID 这一路。
NSDictionary *BCHIDPowerRails(NSDictionary *hid, NSDictionary *bat) {
    NSDictionary *power = [hid isKindOfClass:[NSDictionary class]] ? hid[@"power"] : nil;
    if (![power isKindOfClass:[NSDictionary class]]) power = @{};

    double inV = BCHIDPowerValue(power, @[@"VQ0u"]);
    double inA = BCHIDPowerValue(power, @[@"IQ0u"]);
    BOOL wireless = NO;
    BOOL hasIn = (inV > 3.0 && inV < 30.0 && inA > 0.02 && inA < 8.0);
    if (!hasIn) {
        double wV = BCHIDPowerValue(power, @[@"VQ1u"]);
        double wA = BCHIDPowerValue(power, @[@"IQ1u"]);
        if (wV > 3.0 && wV < 30.0 && wA > 0.02 && wA < 8.0) {
            inV = wV; inA = wA; hasIn = YES; wireless = YES;
        }
    }

    // 电芯侧优先用 IOKit。A17/A18 这一代 HID 的 VQ0l 报的是保护板输出侧，
    // 比电芯低 1V 左右（实测同一时刻 VQ0l 3.27V、充电 IC 4.34V），拿它乘电流
    // 会把电池功率算少四分之一，效率看着只有 60%。HID 只在 IOKit 读不到时兜底。
    double batV = -1, batA = -1;
    BOOL hasBat = NO;
    if ([bat isKindOfClass:[NSDictionary class]]) {
        double mv = [bat[@"voltageMv"] doubleValue];
        double ma = [bat[@"amperageMa"] doubleValue];
        double pct = [bat[@"percent"] doubleValue];
        // 电量 30% 以上时电芯不该低于 3.4V；对不上说明读的是别的节点。
        BOOL implausible = (pct > 30 && mv < 3400);
        if (mv > 2500 && mv < 5200 && ma > 20 && ma < 15000 && !implausible) {
            batV = mv / 1000.0;
            batA = ma / 1000.0;
            hasBat = YES;
        }
    }
    if (!hasBat) {
        double v = BCHIDPowerValue(power, @[@"VP0u", @"VQ0l"]);
        double a = BCHIDPowerValue(power, @[@"IQ0B"]);
        if (v > 2.0 && v < 5.2 && a > 0.02 && a < 15.0) {
            batV = v;
            batA = a;
            hasBat = YES;
        }
    }
    // 两条路都是「保护板输出侧」的低压时（温控暂停充电最常见：ChargingVoltage
    // 消失，IOKit 的 Voltage 和 HID 的 VQ0l 一起掉到 3.3V），按电量估一个电芯电压。
    // 电量 30% 以上的电芯不可能只有 3.3V，这个值虽然带 ±2% 误差，也比直接少算 15% 强。
    BOOL batVEst = NO;
    double pctForV = [bat isKindOfClass:[NSDictionary class]] ? [bat[@"percent"] doubleValue] : -1;
    if (hasBat && pctForV > 30 && batV < 3.40) {
        double est = BCOCVFromPercent(pctForV);
        if (est > 3.45) {
            batV = est;
            batVEst = YES;
        }
    }
    if (!hasIn && ![power isKindOfClass:[NSDictionary class]]) return nil;
    if (!hasIn && !hasBat) return nil;

    double inW  = hasIn ? inV * inA : 0;
    double batW = hasBat ? batV * batA : 0;
    // MiniWatts 在 iPhone 17/18 上确认：高功率时 IQ0u 与 IQ0B 会同时只读到
    // 一半，两边一起变小，效率看着反而正常，单看读数发现不了。能看出来的只有
    // 「电芯功率明显大于口上功率」这一种：升压/多相也会这样，但差值通常在
    // 3% 以内，超过 10% 基本就是输入侧读了半值。标出来，别把偏小的值当准确值。
    BOOL inPartial = (hasIn && hasBat && inW > 0.5 && batW > inW * 1.10);
    // 口上功率低于电芯侧很常见（多相/升压），这时不硬算损耗与效率。
    double lossW = (hasIn && hasBat && inW >= batW) ? inW - batW : 0;
    double eff = (hasIn && hasBat && inW > 0.5 && batW > 0)
                 ? MIN(batW / inW, 1.0) * 100.0 : 0;

    NSMutableDictionary *m = [NSMutableDictionary dictionary];
    m[@"inW"] = @(inW);
    m[@"batW"] = @(batW);
    m[@"lossW"] = @(lossW);
    m[@"eff"] = @(eff);
    m[@"hasIn"] = @(hasIn);
    m[@"hasBat"] = @(hasBat);
    m[@"wireless"] = @(wireless);
    m[@"batVEst"] = @(batVEst);
    m[@"inPartial"] = @(inPartial);
    if (hasIn) { m[@"inV"] = @(inV); m[@"inA"] = @(inA); }
    if (hasBat) { m[@"batV"] = @(batV); m[@"batA"] = @(batA); }
    return m;
}

// 温度汇总：每个区域只留最高的一颗，再给出全机最高。
// 没有可信传感器时 hottest 为 nil，界面显示「—」而不是 0.0°C。
NSDictionary *BCHIDThermalSummary(NSDictionary *hid) {
    NSArray *temps = [hid isKindOfClass:[NSDictionary class]] ? hid[@"temps"] : nil;
    if (![temps isKindOfClass:[NSArray class]] || temps.count == 0) return nil;

    NSMutableDictionary *zones = [NSMutableDictionary dictionary];
    for (NSDictionary *t in temps) {
        NSString *zone = t[@"zone"];
        NSDictionary *prev = zones[zone];
        if (!prev || [t[@"v"] doubleValue] > [prev[@"v"] doubleValue]) zones[zone] = t;
    }

    NSMutableDictionary *m = [NSMutableDictionary dictionary];
    m[@"zones"] = zones;
    m[@"rows"] = temps;
    if ([hid[@"all"] isKindOfClass:[NSArray class]]) m[@"all"] = hid[@"all"];
    // 显示用的顺序：电池 → 充电 IC → SoC → 无线 → 其他，各有就拿
    NSMutableArray *ordered = [NSMutableArray array];
    for (NSString *key in @[@"battery", @"charger", @"soc", @"wireless", @"storage", @"unnamed"]) {
        NSDictionary *t = zones[key];
        if (t) [ordered addObject:t];
    }
    // 一个已知区域都没有（名字全是我不认识的型号）时，至少把最热那颗列出来，
    // 否则会出现「曲线有温度、卡片是空的」。
    if (ordered.count == 0 && temps.count) {
        NSDictionary *top = temps.firstObject;
        [ordered addObject:@{@"name": top[@"name"], @"v": top[@"v"],
                             @"zone": top[@"zone"], @"title": @"最热传感器"}];
    }
    m[@"main"] = ordered;
    if (temps.count) m[@"hottest"] = temps.firstObject;   // 已按温度降序
    return m;
}

// 电池保护板温度（gas gauge，单位 °C）。
//
// 只用来给 BatteryCharge.m 的单位判别当锚点：IOKit 的 Temperature 在不同机型上
// 可能是 0.1K / 0.1°C / 0.01°C，同一个 raw 值能有 11°C 的两种解释——
// 3159 按 0.1K 是 42.8°C，按 0.01°C 是 31.6°C。HID 这条路直接报 °C，
// 不需要猜单位，拿它当裁判最省事。
//
// 1 秒缓存：充电采样和设置页都会每秒问一次，不必每次都枚举服务。
double BCHIDBatteryTempC(void) {
    static NSTimeInterval stamp = 0;
    static double cached = -1;
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    if (stamp > 0 && now - stamp < 1.0) return cached;
    stamp = now;

    cached = -1;
    NSDictionary *hid = BCReadHIDSensors();
    NSDictionary *thermal = BCHIDThermalSummary(hid);
    NSDictionary *zones = [thermal isKindOfClass:[NSDictionary class]] ? thermal[@"zones"] : nil;
    NSDictionary *b = [zones[@"battery"] isKindOfClass:[NSDictionary class]] ? zones[@"battery"] : nil;
    double c = [b[@"v"] doubleValue];
    if (c > 1.0 && c < 110.0) cached = c;
    return cached;
}
