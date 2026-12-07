#import <UIKit/UIKit.h>
#import "CCUIContentModuleContentViewController-Protocol.h"

NS_ASSUME_NONNULL_BEGIN

// 系统控制中心按钮模块基类。参考 CCPerspective 1.0.1 反编译还原：
// 继承它后，providesOwnPlatter = NO 时由系统画 platter，
// setSelected: 会让那层 platter 切成系统原生的白色（选中）材质。
@interface CCUIButtonModuleViewController : UIViewController <CCUIContentModuleContentViewController>

@property (nonatomic, getter=isSelected) BOOL selected;

- (void)setGlyphImage:(nullable UIImage *)image;
- (void)setSelectedGlyphImage:(nullable UIImage *)image;
- (void)setGlyphColor:(nullable UIColor *)color;
- (void)setSelectedGlyphColor:(nullable UIColor *)color;

@end

NS_ASSUME_NONNULL_END
