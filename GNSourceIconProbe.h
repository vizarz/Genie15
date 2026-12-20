#import <UIKit/UIKit.h>

@interface GNSourceIconProbe : NSObject

+ (instancetype)sharedInstance;

- (void)captureIconView:(UIView *)iconView;

- (void)openingFinished;

- (void)beginClosingWithTargetRect:(CGRect)targetRect;

- (void)inspectClosingMorph:(CGFloat)morph;

- (void)finishClosingWithReason:(NSString *)reason;

@end