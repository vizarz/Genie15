#import <UIKit/UIKit.h>

@interface GNIconTransitionProbe : NSObject

+ (instancetype)sharedInstance;

- (void)beginWithContainer:(UIView *)container
               targetRect:(CGRect)targetRect;

- (void)inspectContainer:(UIView *)container
                    morph:(CGFloat)morph
                 progress:(CGFloat)progress;

- (void)finish;

@end