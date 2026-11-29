//
//  Preferences 的 specifier 键名。
//
//  这些键在运行时由 Preferences.framework 里的 PS* 常量提供。bundle 是以
//  -undefined dynamic_lookup 链接的，只要某个系统版本里常量的符号名有变化，
//  dyld 绑定失败就会让「设置」在打开本插件页面时直接闪退（Symbol not found）。
//  值本身是固定的字符串，所以这里直接写字面量，彻底不产生运行时符号引用。
//

#ifndef PGSpecifierKeys_h
#define PGSpecifierKeys_h

#define PGPSKeyNameKey                  @"key"
#define PGPSDefaultsKey                 @"defaults"
#define PGPSDefaultValueKey             @"default"
#define PGPSValueChangedNotificationKey @"PostNotification"
#define PGPSControlMinimumKey           @"min"
#define PGPSControlMaximumKey           @"max"
#define PGPSCellClassKey                @"cellClass"
#define PGPSFooterTextGroupKey          @"footerText"
#define PGPSTableCellHeightKey          @"height"

#endif /* PGSpecifierKeys_h */
