#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

#import "GNGenieAnimator.h"

@interface GNNativeMesh : NSObject

+ (BOOL)isSupported;

+ (BOOL)isRunning;

+ (void)runDemoInView:(UIView *)view
           targetRect:(CGRect)targetRect
                style:(GNAnimationStyle)style;

+ (void)stopDemo;

- (void)updateProgress:(CGFloat)progress;

@end