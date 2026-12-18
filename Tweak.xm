#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>

#import <os/log.h>

#import "GNGenieAnimator.h"
#import "GNIconPreview.h"
#import "GNTransitionProbe.h"

#define GN_VERSION "0.0.6"

#pragma mark - Interfaces

@interface SBHomeScreenViewController : UIViewController
@end

@interface SBZoomView : UIView
@end

@interface SBAppSwitcherPageView : UIView
@end

@interface SBFluidSwitcherItemContainer : UIView
@end

#pragma mark - Home screen

%group GNHomeScreen

%hook SBHomeScreenViewController

- (void)viewDidAppear:(BOOL)animated {

    %orig;

    if (!self.isViewLoaded) {

        return;
    }

    [[GNIconPreview sharedInstance]
        installInView:self.view];

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] Home screen appeared"
    );
}

%end

%end

#pragma mark - Zoom view

%group GNZoomDiagnostics

%hook SBZoomView

- (void)didMoveToWindow {

    %orig;

    if (self.window) {

        [GNTransitionProbe
            attachToView:self
                    type:GNProbeTypeZoom];

    } else {

        [GNTransitionProbe
            detachFromView:self];
    }
}

%end

%end

#pragma mark - App switcher page

%group GNPageDiagnostics

%hook SBAppSwitcherPageView

- (void)didMoveToWindow {

    %orig;

    if (self.window) {

        [GNTransitionProbe
            attachToView:self
                    type:GNProbeTypePage];

    } else {

        [GNTransitionProbe
            detachFromView:self];
    }
}

%end

%end

#pragma mark - Fluid switcher container

%group GNContainerDiagnostics

%hook SBFluidSwitcherItemContainer

- (void)didMoveToWindow {

    %orig;

    if (self.window) {

        [GNTransitionProbe
            attachToView:self
                    type:GNProbeTypeContainer];

    } else {

        [GNTransitionProbe
            detachFromView:self];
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
                "[Genie15] Home screen initialized"
            );
        }

        Class zoomClass =
            NSClassFromString(
                @"SBZoomView"
            );

        if (zoomClass &&
            [zoomClass isSubclassOfClass:
                [UIView class]]) {

            %init(GNZoomDiagnostics);

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] GREEN - SBZoomView enabled"
            );
        }

        Class pageClass =
            NSClassFromString(
                @"SBAppSwitcherPageView"
            );

        if (pageClass &&
            [pageClass isSubclassOfClass:
                [UIView class]]) {

            %init(GNPageDiagnostics);

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] CYAN - Page view enabled"
            );

        } else {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] Page view unsupported"
            );
        }

        Class containerClass =
            NSClassFromString(
                @"SBFluidSwitcherItemContainer"
            );

        if (containerClass &&
            [containerClass isSubclassOfClass:
                [UIView class]]) {

            %init(GNContainerDiagnostics);

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] ORANGE - Container enabled"
            );

        } else {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] Container unsupported"
            );
        }

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] Initialization completed"
        );
    }
}