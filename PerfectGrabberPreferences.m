#import "PerfectGrabberPreferences.h"

NSString *const PGPreferencesDomain = @"com.netskao.perfectgrabber";
NSString *const PGPreferencesChangedNotification = @"com.netskao.perfectgrabber.settingschanged";

@interface PerfectGrabberPreferences ()
@property (nonatomic, readwrite, getter=isEnabled) BOOL enabled;
@property (nonatomic, readwrite) BOOL vibrationFeedback;
@property (nonatomic, readwrite) BOOL disable24Hour;
@property (nonatomic, readwrite) CGFloat fontSize;
@property (nonatomic, readwrite) UIColor *textColor;
@property (nonatomic, readwrite) UIColor *cardBackgroundColor;
@property (nonatomic, readwrite) CGFloat cardWidth;
@property (nonatomic, readwrite) CGFloat cardScale;
@property (nonatomic, readwrite) CGFloat cardHeightScale;
@property (nonatomic, readwrite) CGFloat fontWeight;
@property (nonatomic, readwrite) BOOL longPressControls;
@property (nonatomic, readwrite) BOOL lyricsLookupEnabled;
@property (nonatomic, readwrite) CGFloat cardBlur;
@property (nonatomic, readwrite) CGFloat cardOpacity;
@property (nonatomic, readwrite) CGFloat cardCornerRadius;
@property (nonatomic, readwrite) NSInteger cornerStyle;
@property (nonatomic, readwrite) NSInteger backgroundMode;
@property (nonatomic, readwrite) BOOL edgeSnap;
@property (nonatomic, readwrite) UIColor *progressColor;
@property (nonatomic, readwrite) NSInteger progressStyle;
@end

@implementation PerfectGrabberPreferences

+ (instancetype)sharedPreferences {
    static PerfectGrabberPreferences *preferences;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        preferences = [[self alloc] init];
        [preferences reload];
    });
    return preferences;
}

- (id)valueForKey:(NSString *)key fallback:(id)fallback {
    CFPropertyListRef value = CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                        (__bridge CFStringRef)PGPreferencesDomain);
    return CFBridgingRelease(value) ?: fallback;
}

+ (UIColor *)colorFromHexString:(NSString *)value fallback:(UIColor *)fallback {
    if (![value isKindOfClass:NSString.class]) return fallback;
    NSString *hex = [[value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
                     stringByReplacingOccurrencesOfString:@"#" withString:@""];
    if (hex.length != 6 && hex.length != 8) return fallback;
    unsigned long long rgba = 0;
    NSScanner *scanner = [NSScanner scannerWithString:hex];
    if (![scanner scanHexLongLong:&rgba] || !scanner.isAtEnd) return fallback;
    CGFloat alpha = hex.length == 8 ? ((rgba >> 24) & 0xff) / 255.0 : 1.0;
    CGFloat red = ((rgba >> 16) & 0xff) / 255.0;
    CGFloat green = ((rgba >> 8) & 0xff) / 255.0;
    CGFloat blue = (rgba & 0xff) / 255.0;
    return [UIColor colorWithRed:red green:green blue:blue alpha:alpha];
}

- (void)reload {
    self.enabled = [[self valueForKey:@"EnabledPerfectGrabber" fallback:@NO] boolValue];
    // 设置页已取消「滑动触觉反馈」开关，震动统一常开（旧版本写入的 NO 不再生效）。
    self.vibrationFeedback = YES;
    self.disable24Hour = NO;   // 固定 24 小时制，设置项已移除
    self.fontSize = MAX(8.0, MIN(50.0, [[self valueForKey:@"FontSize" fallback:@15.0] doubleValue]));
    self.textColor = [PerfectGrabberPreferences colorFromHexString:
                      [self valueForKey:@"TextColor" fallback:@"#FFFFFF"] fallback:UIColor.whiteColor];
    self.cardBackgroundColor = [PerfectGrabberPreferences colorFromHexString:
                      [self valueForKey:@"CardBackgroundColor" fallback:@"#0A1420"]
                      fallback:[UIColor colorWithRed:0.039 green:0.078 blue:0.125 alpha:1.0]];
    // 宽度滑块 240–900pt，这里同步钳制。
    self.cardWidth = MAX(240.0, MIN(900.0,
                      [[self valueForKey:@"CardWidth" fallback:@460.0] doubleValue]));
    self.cardScale = MAX(0.7, MIN(1.6, [[self valueForKey:@"CardScale" fallback:@1.0] doubleValue]));
    self.cardHeightScale = MAX(0.20, MIN(1.00, [[self valueForKey:@"CardHeightScale" fallback:@1.0] doubleValue]));
    self.fontWeight = MAX(0.0, MIN(1.0, [[self valueForKey:@"FontWeight" fallback:@0.6] doubleValue]));
    self.longPressControls = [[self valueForKey:@"LongPressControls" fallback:@YES] boolValue];
    self.lyricsLookupEnabled = [[self valueForKey:@"LyricsLookupEnabled" fallback:@NO] boolValue];
    self.cardBlur = MAX(0.0, MIN(1.0, [[self valueForKey:@"CardBlur" fallback:@0.82] doubleValue]));
    self.cardOpacity = MAX(0.05, MIN(1.0, [[self valueForKey:@"CardOpacity" fallback:@0.32] doubleValue]));
    self.cardCornerRadius = MAX(0.0, MIN(160.0,
                            [[self valueForKey:@"CardCornerRadius" fallback:@34.0] doubleValue]));
    self.cornerStyle = MAX(0, MIN(1, [[self valueForKey:@"CornerStyle" fallback:@0] integerValue]));
    self.backgroundMode = MAX(0, MIN(2, [[self valueForKey:@"BackgroundMode" fallback:@1] integerValue]));
    // 默认居中显示（不再默认贴边）；贴边由设置页的开关手动开启。
    // 换到新键 EdgeSnapV2：老版本可能把 YES 写进了 EdgeSnap，升级后要强制从"居中"开始。
    self.edgeSnap = [[self valueForKey:@"EdgeSnapV2" fallback:@NO] boolValue];
    self.progressColor = [PerfectGrabberPreferences colorFromHexString:
                          [self valueForKey:@"ProgressColor" fallback:@"#0D6BF2"]
                          fallback:[UIColor colorWithRed:0.05 green:0.42 blue:0.95 alpha:1.0]];
    self.progressStyle = MAX(0, MIN(2, [[self valueForKey:@"ProgressStyle" fallback:@0] integerValue]));
}

@end
