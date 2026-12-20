#import <UIKit/UIKit.h>

@interface GNTimingProbe : NSObject

+ (instancetype)sharedInstance;

- (void)beginWithContainer:(UIView *)container
                  closing:(BOOL)closing;

- (void)inspectContainer:(UIView *)container
                progress:(CGFloat)progress;

- (void)finishWithReason:(NSString *)reason;

@end