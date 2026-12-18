#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>

#import <os/log.h>

#import "GNGenieAnimator.h"
#import "GNMeshAnimator.h"
#import "GNIconPreview.h"

#define GN_VERSION "0.0.7"

@interface SBHomeScreenViewController : UIViewController
@end

#pragma mark - Home screen

%hook SBHomeScreenViewController

- (void)viewDidAppear:(BOOL)animated {

    %orig;

    if (!self.isViewLoaded) {

        return;
    }

    [[GNIconPreview sharedInstance]
        installInView:self.view];
}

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

            %init;

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] Home screen initialized"
            );
        }

        Class warpClass =
            NSClassFromString(
                @"SKWarpGeometryGrid"
            );

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] SpriteKit Mesh: %{public}@",
            warpClass ? @"AVAILABLE" : @"UNAVAILABLE"
        );

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] Classic renderer ready"
        );

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] Transition diagnostics disabled"
        );
    }
}