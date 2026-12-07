#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <dlfcn.h>
#import <math.h>

// 「充电记录」用的电池读数。
//
// 单独放在纯 ObjC 文件里（不是 .mm）：IOKitLib.h 用 __BEGIN_DECLS 包了一堆头，
// 在 ObjC++（Tweak.xm）里会被新 clang 判为 module-import-in-extern-c 报错。
// 这个文件同时编进 tweak（SpringBoard 侧每秒采样）和设置 bundle（详情页读数）。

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
//   C 0.01°C  3159 → 31.6°C    （部分新机型，按 0.1K 会算成 42.8°C）
//
// 问题在于 A 和 C 会同时「合理」：3159 按 0.1K 是 42.8°C，按 0.01°C 是 31.6°C，
// 单看这一个数分不出谁对，而 42.8°C 也在电池物理区间内，所以旧逻辑（0.1K 优先）
// 会稳定偏高 11°C——卡片写 42.8、状态栏和温度页写 31.6，就是这里来的。
//
// 现在两种解释都成立且差得远时，用 HID 温度页的 gas gauge 电池温度当锚点
//（那一路直接报 °C，不用猜单位）挑一个；锚点读不到时才退回 0.1K 优先。
extern double BCHIDBatteryTempC(void);

static double BCTempFromRaw(int64_t raw, double voltageMv) {
    if (raw <= 0) return -1;
    if (voltageMv > 1000) {
        int64_t v = (int64_t)llround(voltageMv);
        if (raw >= v - 1 && raw <= v + 1) return -1;   // 和电压一模一样：读串了
    }
    double kelvin = raw / 10.0 - 273.15;   // 0.1K
    double deci   = raw / 10.0;            // 0.1°C
    double centi  = raw / 100.0;           // 0.01°C

    BOOL kelvinOK = (kelvin > -10.0 && kelvin < 65.0);
    // 0.01°C 这一档只在 raw 够大时才考虑：raw=303 时 centi 是 3.03，那是 0.1°C 机型。
    BOOL centiOK = (raw >= 800 && centi > 10.0 && centi < 65.0);

    if (kelvinOK && centiOK && fabs(kelvin - centi) > 2.0) {
        double anchor = BCHIDBatteryTempC();
        if (anchor > 1.0 && anchor < 110.0) {
            return fabs(kelvin - anchor) <= fabs(centi - anchor) ? kelvin : centi;
        }
        // 锚点读不到：0.1K 若落在电池少见的区间，信 0.01°C。
        if (kelvin > 45.0 || kelvin < 12.0) return centi;
        return kelvin;
    }

    // 0.1K 推出 50°C 以上：真到 50°C 电池会先降频停充，更可能是 0.01°C 的机型
    // （3300 → 0.1K 是 56.9，0.01°C 是 33.0，取后者）。
    if (kelvin > 50.0 && centi > 18.0 && centi < 45.0) return centi;
    if (kelvinOK) return kelvin;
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

    // 电压有三个候选，含义并不一样：
    //   Voltage                电芯电压。但 A17/A18 这一代报的是保护板输出侧，
    //                          比电芯低 1V 左右（实测 3.27V，同一时刻电芯是 4.34V）
    //   AppleRawBatteryVoltage 库仑计读到的原始电芯电压
    //   ChargingVoltage        充电 IC 实际加在电芯上的电压，充电时最准
    // 取三者里最高的合理值：放电时只有前两个有值，充电时 ChargingVoltage 会把
    // 偏低的 Voltage 顶上去。
    int64_t vRaw = 0, vAppleRaw = 0, vCharge = 0;
    BOOL hasVRaw = BCReadIntProperty(service, CFSTR("Voltage"), &vRaw);
    BOOL hasVApple = BCReadIntProperty(service, CFSTR("AppleRawBatteryVoltage"), &vAppleRaw);
    BOOL hasVCharge = BCReadIntProperty(service, CFSTR("ChargingVoltage"), &vCharge);

    int64_t amp = 0;
    BOOL hasAmp = BCReadIntProperty(service, CFSTR("Amperage"), &amp);
    if (!hasAmp) hasAmp = BCReadIntProperty(service, CFSTR("InstantAmperage"), &amp);

    int64_t charging = 0, external = 0, full = 0;
    BOOL hasCharging = BCReadIntProperty(service, CFSTR("IsCharging"), &charging);
    BCReadIntProperty(service, CFSTR("ExternalConnected"), &external);
    BCReadIntProperty(service, CFSTR("FullyCharged"), &full);

    // IsCharging 缺失时用电流方向判断（Apple 口径：充电为正）。
    if (!hasCharging) charging = (hasAmp && amp > 20) ? 1 : 0;

    // 单电芯锂电池的合理区间：2.5~5.2V。超出这个范围的候选一律不要，
    // 免得把 VBUS 或别的电压当成电芯电压。
    double voltageMv = -1;
    if (hasVRaw && vRaw > 2500 && vRaw < 5200) voltageMv = (double)vRaw;
    if (hasVApple && vAppleRaw > 2500 && vAppleRaw < 5200 && vAppleRaw > voltageMv) {
        voltageMv = (double)vAppleRaw;
    }
    if (charging && hasVCharge && vCharge > 2500 && vCharge < 5200 && vCharge > voltageMv) {
        voltageMv = (double)vCharge;
    }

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
    // 插着线但充满时 IsCharging 可能为 false，「会话是否继续」要看 ExternalConnected。
    if (!external && charging) external = 1;

    // 电量百分比优先用系统口径的 CurrentCapacity（0~100），和状态栏、设置里显示的
    // 电量完全一致。原来用 AppleRawCurrentCapacity / AppleRawMaxCapacity 算，那是电芯
    // 原始容量比，在 40% 附近会比系统低 1~2%，两个数并排出现会让人以为谁算错了。
    // raw 容量仍然保留，用来算 mAh 和充入量。
    int64_t sysPct = -1;
    double percent = -1;
    if (BCReadIntProperty(service, CFSTR("CurrentCapacity"), &sysPct)
        && sysPct >= 0 && sysPct <= 100) {
        percent = (double)sysPct;
    } else if (currentMah > 0 && maxMah > 100) {
        percent = currentMah / maxMah * 100.0;
        if (percent < 0 || percent > 100.5) percent = -1;
    }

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

// 从 AppleSmartBattery 的 AdapterDetails 读「当前生效档位」。
// IOPSCopyExternalPowerAdapterDetails 在 iOS 15+ 上给的是 PD 的基础档
// （5V / 3A / 15W），插着 27W 头也照报 15W，会让人以为充电器只有 15W；
// AdapterDetails 才是协商后的这一档（9V / 3A，27W）。
static NSDictionary *BCBatteryAdapterDetails(void) {
    io_service_t service = IOServiceGetMatchingService(kIOMasterPortDefault,
                                                       IOServiceMatching("AppleSmartBattery"));
    if (!service) return nil;
    CFTypeRef prop = IORegistryEntryCreateCFProperty(service, CFSTR("AdapterDetails"),
                                                     kCFAllocatorDefault, 0);
    IOObjectRelease(service);
    if (!prop) return nil;
    if (CFGetTypeID(prop) != CFDictionaryGetTypeID()) {
        CFRelease(prop);
        return nil;
    }
    NSDictionary *d = (__bridge_transfer NSDictionary *)prop;
    return [d isKindOfClass:[NSDictionary class]] && d.count ? d : nil;
}

// 充电器身份与协商档位。两个数据源合并：powerd 给名字，AdapterDetails 给当前档位。
// 注意：这里的 Voltage / Current 是这档 PD 的「上限」，不是实测值——实测在 VQ0u/IQ0u。
NSDictionary *BCReadAdapterDetails(void) {
    typedef CFDictionaryRef (*BCAdapterDetailsFn)(void);
    static BCAdapterDetailsFn fn = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW);
        if (handle) fn = (BCAdapterDetailsFn)dlsym(handle, "IOPSCopyExternalPowerAdapterDetails");
    });

    NSDictionary *fromBat = BCBatteryAdapterDetails();
    NSDictionary *fromPS = nil;
    if (fn) {
        CFDictionaryRef details = fn();
        if (details) {
            NSDictionary *d = (__bridge_transfer NSDictionary *)details;
            if ([d isKindOfClass:[NSDictionary class]] && d.count) fromPS = d;
        }
    }
    if (!fromBat && !fromPS) return nil;

    NSArray *sources = @[fromBat ?: @{}, fromPS ?: @{}];

    NSString *name = fromPS[@"Name"] ?: fromPS[@"Description"] ?: fromPS[@"Manufacturer"];
    if (![name isKindOfClass:[NSString class]] || !name.length) {
        name = fromBat[@"Name"] ?: fromBat[@"Description"] ?: fromBat[@"Manufacturer"];
    }

    // 电压取两边较高的合理值：基础档 5V 与当前档 9V 会同时出现，谁高信谁。
    double mv = 0;
    double ma = 0;
    double watts = 0;
    BOOL wireless = NO;
    for (NSDictionary *d in sources) {
        for (NSString *k in @[@"AdapterVoltage", @"Voltage", @"PMUConfiguredVoltage"]) {
            double v = [d[k] doubleValue];
            if (v > 3000 && v < 30000 && v > mv) mv = v;
        }
        double a = [d[@"Current"] doubleValue];
        if (a > 100 && a < 10000 && a > ma) ma = a;
        double w = [d[@"Watts"] doubleValue];
        if (w > 1 && w < 300 && w > watts) watts = w;
        if ([d[@"IsWireless"] boolValue]) wireless = YES;
    }

    // 有些机型的 Watts 按基础档算（5V×3A=15W），比当前档的 V×A 还小。
    // 这时以 V×A 为准，免得把 27W 的头标成 15W。
    if (mv > 0 && ma > 0) {
        double va = mv * ma / 1000000.0;
        if (va > watts) watts = va;
    }

    NSMutableDictionary *m = [NSMutableDictionary dictionary];
    if ([name isKindOfClass:[NSString class]] && name.length) m[@"name"] = name;
    if (watts > 0) m[@"watts"] = @(watts);
    if (mv > 0) m[@"mv"] = @(mv);
    if (ma > 0) m[@"ma"] = @(ma);
    if (wireless) m[@"wireless"] = @YES;
    return m.count ? m : nil;
}
