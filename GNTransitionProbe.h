#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

typedef NS_ENUM(NSInteger, GNProbeType) {

    GNProbeTypeZoom = 0,

    GNProbeTypePage = 1,

    GNProbeTypeContainer = 2

};

@interface GNTransitionProbe : NSObject

+ (void)attachToView:(UIView *)view
               type:(GNProbeType)type;

+ (void)detachFromView:(UIView *)view;

@end