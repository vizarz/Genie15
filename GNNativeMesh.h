#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

@interface GNNativeMesh : NSObject

+ (BOOL)isSupported;

+ (void)printDiagnostics;

+ (void)runDemoInView:(UIView *)view;

@end