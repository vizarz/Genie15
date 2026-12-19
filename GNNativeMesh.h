#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

@interface GNNativeMesh : NSObject

+ (BOOL)isSupported;

+ (BOOL)isRunning;

+ (void)runDemoInView:(UIView *)view;

+ (void)stopDemo;

@end