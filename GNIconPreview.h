#import <UIKit/UIKit.h>

@interface GNIconPreview : NSObject

+ (instancetype)sharedInstance;

- (void)installInView:(UIView *)view;

- (void)remove;

- (void)prepareAutomaticModeInView:(UIView *)view;

- (void)handleAutomaticIconTap:(UIView *)icon;

@end