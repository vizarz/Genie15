#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

#import "GNGenieAnimator.h"

@interface GNSystemAnimator : NSObject

+ (instancetype)sharedInstance;

- (void)registerContainer:(UIView *)container;

- (void)unregisterContainer:(UIView *)container;

- (void)armWithTargetRect:(CGRect)targetRect
                 fromView:(UIView *)view
                    style:(GNAnimationStyle)style;

- (void)cancel;

@end