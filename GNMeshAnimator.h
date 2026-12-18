#import <UIKit/UIKit.h>

#import "GNGenieAnimator.h"

@interface GNMeshAnimator : NSObject

@property (nonatomic, assign)
    GNAnimationStyle style;

@property (nonatomic, assign)
    NSInteger columns;

@property (nonatomic, assign)
    NSInteger rows;

@property (nonatomic, assign)
    NSTimeInterval duration;

@property (nonatomic, assign, readonly)
    BOOL running;

- (void)animateImage:(UIImage *)image
              inView:(UIView *)hostView
            fromRect:(CGRect)sourceRect
              toRect:(CGRect)targetRect
             reverse:(BOOL)reverse
          completion:(void (^)(void))completion;

- (void)updateProgress:(CGFloat)progress;

- (void)cancel;

@end