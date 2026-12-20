#import <UIKit/UIKit.h>

@interface GNContentRetention : NSObject

+ (instancetype)sharedInstance;

- (void)beginWithContainer:(UIView *)container
                targetRect:(CGRect)targetRect;

- (void)updateWithContainer:(UIView *)container
                      morph:(CGFloat)morph
                   progress:(CGFloat)progress;

- (void)finishWithReason:(NSString *)reason;

@end