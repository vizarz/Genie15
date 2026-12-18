#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>

#import <os/log.h>

#import "GNGenieAnimator.h"

#define GN_VERSION "0.0.3"

static BOOL GNDemoStarted = NO;

static BOOL GNDemoScheduled = NO;

@interface SBHomeScreenViewController : UIViewController
@end

#pragma mark - Home screen

%hook SBHomeScreenViewController

- (void)viewDidAppear:(BOOL)animated {

    %orig;

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] Home screen appeared"
    );

    if (GNDemoStarted || GNDemoScheduled) {

        return;
    }

    GNDemoScheduled = YES;

    __weak SBHomeScreenViewController *weakController =
        self;

    dispatch_after(

        dispatch_time(
            DISPATCH_TIME_NOW,
            (int64_t)(2.0 * NSEC_PER_SEC)
        ),

        dispatch_get_main_queue(),

        ^{

            GNDemoScheduled = NO;

            @autoreleasepool {

                SBHomeScreenViewController *controller =
                    weakController;

                if (!controller ||
                    !controller.isViewLoaded ||
                    !controller.view.window) {

                    os_log(
                        OS_LOG_DEFAULT,
                        "[Genie15] Home screen not ready"
                    );

                    return;
                }

                if (GNDemoStarted) {

                    return;
                }

                UIView *host = controller.view;

                if (CGRectIsEmpty(host.bounds)) {

                    os_log(
                        OS_LOG_DEFAULT,
                        "[Genie15] Invalid host bounds"
                    );

                    return;
                }

                GNDemoStarted = YES;

                os_log(
                    OS_LOG_DEFAULT,
                    "[Genie15] Demo requested"
                );

                [GNGenieAnimator runDemoInView:host];

            }
        }
    );
}

%end

#pragma mark - Constructor

%ctor {

    @autoreleasepool {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] v" GN_VERSION " loaded"
        );

        Class homeController =
            NSClassFromString(
                @"SBHomeScreenViewController"
            );

        if (homeController) {

            %init;

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] Home screen hook initialized"
            );

        } else {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] Home controller unavailable"
            );
        }
    }
}