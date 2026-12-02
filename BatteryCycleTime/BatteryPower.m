#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>

// 读 AppleSmartBattery 的原始属性。
// 单独放在 .m 文件里：IOKitLib.h 内部用 __BEGIN_DECLS 把一堆头包在 extern "C" 中，
// 在 ObjC++（Tweak.xm）里会被新 clang 判为 module-import-in-extern-c 报错，纯 ObjC 文件没有这个问题。

static double BCNumberProperty(io_service_t service, CFStringRef key) {
    double value = -1;
    CFTypeRef prop = IORegistryEntryCreateCFProperty(service, key, kCFAllocatorDefault, 0);
    if (prop) {
        if (CFGetTypeID(prop) == CFNumberGetTypeID()) {
            int64_t x = 0;
            if (CFNumberGetValue((CFNumberRef)prop, kCFNumberSInt64Type, &x)) value = (double)x;
        }
        CFRelease(prop);
    }
    return value;
}

// 同一含义在不同机型/系统上 key 不一样，按优先级逐个试。
static double BCFirstNumberProperty(io_service_t service, CFStringRef *keys, int count) {
    for (int i = 0; i < count; i++) {
        double value = BCNumberProperty(service, keys[i]);
        if (value >= 0) return value;
    }
    return -1;
}

// 瞬时电流，单位 mA，放电为负值。读不到返回 -1。
double BCCurrentMilliamps(void) {
    io_service_t service = IOServiceGetMatchingService(kIOMasterPortDefault,
                                                       IOServiceMatching("AppleSmartBattery"));
    if (service) {
        double value = BCNumberProperty(service, CFSTR("Amperage"));
        IOObjectRelease(service);
        if (value != -1) return value;
    }

    // 退回 IOPowerSources：部分机型没有 Current 字段，读到 -1 时由调用方按电量差兜底
    double result = -1;
    CFTypeRef blob = IOPSCopyPowerSourcesInfo();
    if (blob) {
        CFArrayRef list = IOPSCopyPowerSourcesList(blob);
        if (list && CFArrayGetCount(list) > 0) {
            CFDictionaryRef desc = IOPSGetPowerSourceDescription(blob, CFArrayGetValueAtIndex(list, 0));
            if (desc) {
                CFNumberRef num = (CFNumberRef)CFDictionaryGetValue(desc, CFSTR(kIOPSCurrentKey));
                if (num) {
                    int x = 0;
                    if (CFNumberGetValue(num, kCFNumberIntType, &x)) result = x;
                }
            }
        }
        if (list) CFRelease(list);
        CFRelease(blob);
    }
    return result;
}

// 电池当前剩余容量，单位 mAh。读不到返回 -1。
// 不同机型 key 不完全一致：AppleRawCurrentCapacity / CurrentCapacity / NominalChargeCapacity。
double BCCurrentCapacityMilliampHours(void) {
    io_service_t service = IOServiceGetMatchingService(kIOMasterPortDefault,
                                                       IOServiceMatching("AppleSmartBattery"));
    if (!service) return -1;
    CFStringRef keys[] = {
        CFSTR("AppleRawCurrentCapacity"),
        CFSTR("CurrentCapacity"),
        CFSTR("AppleCurrentCapacity")
    };
    double value = BCFirstNumberProperty(service, keys, 3);
    IOObjectRelease(service);
    return value >= 0 ? value : -1;
}

// 电池满充容量，单位 mAh。读不到返回 -1。
// 注意：IOPSCopyPowerSourcesInfo 的 kIOPSMaxCapacityKey 在 iOS 上是百分比（100），
// 不能当 mAh 用；所以这里不再拿它兜底，避免把 100 当成容量。
double BCCapacityMilliampHours(void) {
    io_service_t service = IOServiceGetMatchingService(kIOMasterPortDefault,
                                                       IOServiceMatching("AppleSmartBattery"));
    if (!service) return -1;
    CFStringRef keys[] = {
        CFSTR("AppleRawMaxCapacity"),
        CFSTR("NominalChargeCapacity"),
        CFSTR("DesignCapacity"),
        CFSTR("MaxCapacity")
    };
    double value = BCFirstNumberProperty(service, keys, 4);
    IOObjectRelease(service);
    if (value >= 100) return value;
    return -1;
}
