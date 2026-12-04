#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>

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

    // 温度：Apple 给的是 0.1K（2981 = 298.1K = 25.0°C）。个别机型直接给 0.1°C，
    // 用范围兜一下，两种口径都能落到 -20~120°C。
    CFStringRef tempKeys[] = { CFSTR("Temperature"),
                               CFSTR("BatteryTemperature"),
                               CFSTR("VirtualTemperature") };
    double tempC = -1;
    int64_t rawTemp = BCFirstIntProperty(service, tempKeys, 3, &found);
    if (found && rawTemp > 0) {
        double c = rawTemp / 10.0 - 273.15;
        if (c < -20 || c > 120) c = rawTemp / 10.0;
        if (c > -20 && c < 120) tempC = c;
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
