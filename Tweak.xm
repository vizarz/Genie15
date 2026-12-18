#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>

#import <os/log.h>

#import "GNGenieAnimator.h"
#import "GNIconPreview.h"

#define GN_VERSION "0.0.4"

#pragma mark - Interfaces

@interface SBHomeScreenViewController : UIViewController
@end

@interface SBZoomView : UIView
@end

#pragma mark - Home screen integration

%group GNHomeScreen

%hook SBHomeScreenViewController

- (void)viewDidAppear:(BOOL)animated {

    %orig;

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] Home screen appeared"
    );

    if (!self.isViewLoaded) {

        return;
    }

    [[GNIconPreview sharedInstance]
        installInView:self.view];
}

%end

%end

#pragma mark - Zoom view diagnostics

%group GNZoomDiagnostics

%hook SBZoomView

- (void)didMoveToWindow {

    %orig;

    if (self.window) {

        CGRect screenRect =
            [self convertRect:self.bounds
                       toView:self.window];

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] ZOOM ATTACHED | frame: %{public}@",
            NSStringFromCGRect(screenRect)
        );

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] ZOOM PARENT: %{public}@",
            NSStringFromClass(self.superview.class)
        );

    } else {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] ZOOM DETACHED"
        );
    }
}

%end

%end

#pragma mark - Constructor

%ctor {

    @autoreleasepool {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] v" GN_VERSION " loaded"
        );

        Class homeClass =
            NSClassFromString(
                @"SBHomeScreenViewController"
            );

        if (homeClass &&
            [homeClass isSubclassOfClass:
                [UIViewController class]]) {

            %init(GNHomeScreen);

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] Home screen hook initialized"
            );

        } else {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] Home screen class unavailable"
            );
        }

        Class zoomClass =
            NSClassFromString(@"SBZoomView");

        if (zoomClass &&
            [zoomClass isSubclassOfClass:[UIView class]]) {

            %init(GNZoomDiagnostics);

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] Zoom diagnostics initialized"
            );

        } else {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] SBZoomView unavailable or unsupported"
            );
        }

        Class iconImageClass =
            NSClassFromString(@"SBIconImageView");

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] SBIconImageView: %{public}@",
            iconImageClass ? @"YES" : @"NO"
        );
    }
}