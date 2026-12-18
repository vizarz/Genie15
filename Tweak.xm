#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>

#import <os/log.h>

#import "GNGenieAnimator.h"
#import "GNMeshAnimator.h"
#import "GNIconPreview.h"
#import "GNNativeMesh.h"

#define GN_VERSION "0.0.8-1"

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

        dispatch_after(

            dispatch_time(
                DISPATCH_TIME_NOW,
                (int64_t)(7.0 * NSEC_PER_SEC)
            ),

            dispatch_get_main_queue(),

            ^{

                @autoreleasepool {

                    [GNNativeMesh printDiagnostics];

                }
            }
        );

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] Native Mesh API check scheduled"
        );
    }
}