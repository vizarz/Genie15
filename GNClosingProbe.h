#import <UIKit/UIKit.h>

@interface GNClosingProbe : NSObject

+ (instancetype)sharedInstance;

- (void)registerContainer:(UIView *)container;

- (void)unregisterContainer:(UIView *)container;

- (void)startAfterOpeningContainer:(UIView *)container
                       targetRect:(CGRect)targetRect;

- (void)homeWillAppear;

- (void)homeDidAppear;

- (void)homeWillDisappear;

- (void)homeDidDisappear;

- (void)stop;

@end