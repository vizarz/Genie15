#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>

#import <os/log.h>

#import "GNIconPreview.h"
#import "GNNativeMesh.h"

#define GN_VERSION "0.0.10"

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

- (void)viewDidDisappear:(BOOL)animated {

    %orig;

    [GNNativeMesh stopDemo];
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

        BOOL supported =
            [GNNativeMesh isSupported];

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] Native Mesh API: %{public}@",
            supported
            ? @"SUPPORTED"
            : @"UNSUPPORTED"
        );
    }
}