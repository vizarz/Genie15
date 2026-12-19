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

// System transition API

+ (id)systemMeshWithProgress:(CGFloat)progress
                  targetRect:(CGRect)targetRect
                screenBounds:(CGRect)screenBounds
                       style:(GNAnimationStyle)style;

+ (id)meshForLayer:(CALayer *)layer;

+ (void)setMesh:(id)mesh
       forLayer:(CALayer *)layer;
+ (id)systemMeshWithProgress:(CGFloat)progress
                  targetRect:(CGRect)targetRect
                screenBounds:(CGRect)screenBounds
                       style:(GNAnimationStyle)style
                     closing:(BOOL)closing;
@end