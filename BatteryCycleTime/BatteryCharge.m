#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <dlfcn.h>
#import <math.h>

// 「充电记录」用的电池读数。
//
// 单独放在纯 ObjC 文件里（不是 .mm）：IOKitLib.h 用 __BEGIN_DECLS 包了一堆头，
// 在 ObjC++（Tweak.xm）里会被新 clang 判为 module-import-in-extern-c 报错。
// 这个文件同时编进 tweak（SpringBoard 侧每 3 秒采样）和设置 bundle（详情页读数）。

static BOOL BCReadIntProperty(io_service_t service, CFStringRef key, int64_t *out) {
    CFTypeRef prop = IORegistryEntryCreateCFProperty(service, key, kCFAllocatorDefault, 0);
    if (!prop) return NO;
    BOOL ok = NO;
    CFTypeID type = CFGetTypeID(prop);
    if (type == CFNumberGetTypeID()) {
        ok = CFNumberGetValue((CFNumberRef)prop, kCFNumberSInt64Type, out);
    } else if (type == CFBooleanGetTypeID()) {
        *out = CFBooleanGetValue((CFBooleanRef)prop) ? 1 : 0;
        ok = YES;
    }
    CFRelease(prop);
    return ok;
}

static int64_t BCFirstIntProperty(io_service_t service, CFStringRef *keys, int count, BOOL *found) {
    for (int i = 0; i < count; i++) {
        int64_t value = 0;
        if (BCReadIntProperty(service, keys[i], &value)) {
            if (found) *found = YES;
            return value;
        }
    }
    if (found) *found = NO;
    return -1;
}

// 电池温度的单位在各机型之间并不统一，同一个 key 可能是：
//   A 0.1K    3031 → 30.0°C    （多数机型）
//   B 0.1°C   303  → 30.3°C
//   C 0.01°C  3919 → 39.2°C    （部分新机型，3919 这个数很像电压，最容易被当成 0.1K 算成 118.8°C）
// 按「先 0.1K、再 0.1°C、最后 0.01°C」的顺序取第一个落在物理合理区间的结果。
// 电池在充电时 -10~65°C 之外都不正常，宁可返回 -1 不画，也不要画一条 118°C 的线。
static double BCTempFromRaw(int64_t raw, double voltageMv) {
    if (raw <= 0) return -1;
    if (voltageMv > 1000) {
        int64_t v = (int64_t)llround(voltageMv);
        if (raw >= v - 1 && raw <= v + 1) return -1;   // 和电压一模一样：读串了
    }
    double kelvin = raw / 10.0 - 273.15;   // 0.1K
    double deci   = raw / 10.0;            // 0.1°C
    double centi  = raw / 100.0;           // 0.01°C

    // 0.1K 推出 50°C 以上：真到 50°C 电池会先降频停充，更可能是 0.01°C 的机型
    // （3300 → 0.1K 是 56.9，0.01°C 是 33.0，取后者）。
    if (kelvin > 50.0 && centi > 18.0 && centi < 45.0) return centi;
    if (kelvin > -10.0 && kelvin < 65.0) return kelvin;
    if (deci > -10.0 && deci < 65.0) return deci;
    if (centi > -10.0 && centi < 65.0) return centi;
    return -1;
}

// 一次读齐充电记录需要的全部字段。读不到 AppleSmartBattery（沙盒 / 机型不支持）
// 时返回 nil，调用方退回 UIDevice 的电量百分比。
//
// 返回键：
//   percent     电量百分比（按 raw 容量算，带小数，比系统 1% 步进细）
//   currentMah  当前剩余容量 mAh
//   maxMah      满充容量 mAh
//   voltageMv   电压 mV
//   amperageMa  电流 mA（Apple 口径：充电为正、放电为负）
//   tempC       电池温度 °C（读不到为 -1）
//   charging    是否正在充电
//   external    是否插着电源（充满后 IsCharging 为 false，这个仍为 true）
//   full        是否已充满
NSDictionary *BCReadChargeBattery(void) {
    io_service_t service = IOServiceGetMatchingService(kIOMasterPortDefault,
                                                       IOServiceMatching("AppleSmartBattery"));
    if (!service) return nil;

    BOOL found = NO;

    CFStringRef curKeys[] = { CFSTR("AppleRawCurrentCapacity"),
                              CFSTR("CurrentCapacity"),
                              CFSTR("AppleCurrentCapacity") };
    double currentMah = BCFirstIntProperty(service, curKeys, 3, &found);

    CFStringRef maxKeys[] = { CFSTR("AppleRawMaxCapacity"),
                              CFSTR("NominalChargeCapacity"),
                              CFSTR("DesignCapacity") };
    double maxMah = BCFirstIntProperty(service, maxKeys, 3, &found);
    if (maxMah < 100) maxMah = -1;

    CFStringRef voltKeys[] = { CFSTR("Voltage"), CFSTR("AppleRawBatteryVoltage") };
    double voltageMv = BCFirstIntProperty(service, voltKeys, 2, &found);

    int64_t amp = 0;
    BOOL hasAmp = BCReadIntProperty(service, CFSTR("Amperage"), &amp);
    if (!hasAmp) hasAmp = BCReadIntProperty(service, CFSTR("InstantAmperage"), &amp);

    // 温度：单位随机型变化，交给 BCTempFromRaw 判断。某个 key 存在但值不可信时
    // 继续试下一个，全都判不出来才是 -1。
    CFStringRef tempKeys[] = { CFSTR("Temperature"),
                               CFSTR("VirtualTemperature"),
                               CFSTR("BatteryTemperature") };
    double tempC = -1;
    for (int i = 0; i < 3 && tempC < 0; i++) {
        int64_t rawTemp = 0;
        if (BCReadIntProperty(service, tempKeys[i], &rawTemp)) {
            tempC = BCTempFromRaw(rawTemp, voltageMv);
        }
    }

    int64_t charging = 0, external = 0, full = 0;
    BOOL hasCharging = BCReadIntProperty(service, CFSTR("IsCharging"), &charging);
    BCReadIntProperty(service, CFSTR("ExternalConnected"), &external);
    BCReadIntProperty(service, CFSTR("FullyCharged"), &full);

    // IsCharging 缺失时用电流方向判断（Apple 口径：充电为正）。
    if (!hasCharging) charging = (hasAmp && amp > 20) ? 1 : 0;
    // 插着线但充满时 IsCharging 可能为 false，「会话是否继续」要看 ExternalConnected。
    if (!external && charging) external = 1;

    double percent = -1;
    if (currentMah > 0 && maxMah > 100) percent = currentMah / maxMah * 100.0;
    if (percent < 0 || percent > 100.5) percent = -1;

    IOObjectRelease(service);

    return @{
        @"percent":     @(percent),
        @"currentMah":  @(currentMah),
        @"maxMah":      @(maxMah),
        @"voltageMv":   @(voltageMv),
        @"amperageMa":  @(hasAmp ? (double)amp : -1.0),
        @"tempC":       @(tempC),
        @"charging":    @(charging != 0),
        @"external":    @(external != 0),
        @"full":        @(full != 0)
    };
}

// 充电器身份与协商档位。IOPSCopyExternalPowerAdapterDetails 是 powerd 的私有接口，
// 越狱进程能直接调；沙盒里也能用，所以没有额外权限要求。
//
// 注意：Voltage / Current 是这档 PD 的「上限」，不是实测值——实测在 VQ0u/IQ0u。
NSDictionary *BCReadAdapterDetails(void) {
    typedef CFDictionaryRef (*BCAdapterDetailsFn)(void);
    static BCAdapterDetailsFn fn = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW);
        if (handle) fn = (BCAdapterDetailsFn)dlsym(handle, "IOPSCopyExternalPowerAdapterDetails");
    });
    if (!fn) return nil;

    CFDictionaryRef details = fn();
    if (!details) return nil;
    NSDictionary *d = (__bridge_transfer NSDictionary *)details;
    if (![d isKindOfClass:[NSDictionary class]] || d.count == 0) return nil;

    NSString *name = d[@"Name"] ?: d[@"Description"] ?: d[@"Manufacturer"];
    double watts = [d[@"Watts"] doubleValue];
    double mv = [d[@"Voltage"] doubleValue] ?: [d[@"AdapterVoltage"] doubleValue];
    double ma = [d[@"Current"] doubleValue];
    BOOL wireless = [d[@"IsWireless"] boolValue];

    NSMutableDictionary *m = [NSMutableDictionary dictionary];
    if ([name isKindOfClass:[NSString class]] && name.length) m[@"name"] = name;
    if (watts > 0) m[@"watts"] = @(watts);
    if (mv > 0) m[@"mv"] = @(mv);
    if (ma > 0) m[@"ma"] = @(ma);
    if (wireless) m[@"wireless"] = @YES;
    return m.count ? m : nil;
}
