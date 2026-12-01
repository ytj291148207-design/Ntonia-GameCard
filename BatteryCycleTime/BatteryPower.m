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
// 与满充容量（AppleRawMaxCapacity）配套，用差值就能精确算出本轮用了多少 mAh，
// 比瞬时电流积分更稳：电流字段在很多机型上只短暂出现、经常是 0 或读不到。
double BCCurrentCapacityMilliampHours(void) {
    io_service_t service = IOServiceGetMatchingService(kIOMasterPortDefault,
                                                       IOServiceMatching("AppleSmartBattery"));
    if (service) {
        double value = BCNumberProperty(service, CFSTR("AppleRawCurrentCapacity"));
        IOObjectRelease(service);
        if (value >= 0) return value;
    }
    return -1;
}

// 电池满充容量，单位 mAh。读不到返回 -1。
double BCCapacityMilliampHours(void) {
    io_service_t service = IOServiceGetMatchingService(kIOMasterPortDefault,
                                                       IOServiceMatching("AppleSmartBattery"));
    if (service) {
        double value = BCNumberProperty(service, CFSTR("AppleRawMaxCapacity"));
        if (value < 100) {
            double nominal = BCNumberProperty(service, CFSTR("DesignCapacity"));
            if (value < 100 && nominal >= 100) value = nominal;
        }
        IOObjectRelease(service);
        if (value >= 100) return value;
    }

    double result = -1;
    CFTypeRef blob = IOPSCopyPowerSourcesInfo();
    if (blob) {
        CFArrayRef list = IOPSCopyPowerSourcesList(blob);
        if (list && CFArrayGetCount(list) > 0) {
            CFDictionaryRef desc = IOPSGetPowerSourceDescription(blob, CFArrayGetValueAtIndex(list, 0));
            if (desc) {
                CFNumberRef num = (CFNumberRef)CFDictionaryGetValue(desc, CFSTR(kIOPSMaxCapacityKey));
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
