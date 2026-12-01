#pragma once
#import <Foundation/Foundation.h>

@class CCUIContentModuleContext;
@protocol CCUIContentModuleContextDelegate <NSObject>
- (void)requestExpandModuleForContentModuleContext:(CCUIContentModuleContext *)context;
- (void)dismissExpandedViewForContentModuleContext:(CCUIContentModuleContext *)context;
@end

@interface CCUIContentModuleContext : NSObject
@property (nonatomic, weak) id<CCUIContentModuleContextDelegate> delegate;
@property (nonatomic, readonly, copy) NSString *moduleIdentifier;
- (void)requestExpandModule;
- (void)dismissModule;
@end
