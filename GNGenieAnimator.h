#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

typedef NS_ENUM(NSInteger, GNAnimationStyle) {

    GNAnimationStyleIOS = 0,

    GNAnimationStyleMacOS = 1

};

@interface GNGenieAnimator : NSObject

@property (nonatomic, assign) GNAnimationStyle style;

@property (nonatomic, assign) NSInteger stripCount;

@property (nonatomic, assign) NSTimeInterval duration;

@property (nonatomic, assign, readonly) BOOL running;

- (void)animateImage:(UIImage *)image
              inView:(UIView *)hostView
            fromRect:(CGRect)sourceRect
              toRect:(CGRect)targetRect
             reverse:(BOOL)reverse
          completion:(void (^)(void))completion;

- (void)updateProgress:(CGFloat)progress;

- (void)cancel;

+ (void)runDemoInView:(UIView *)hostView;

+ (UIImage *)demoImageWithSize:(CGSize)size
                         style:(GNAnimationStyle)style;

@end