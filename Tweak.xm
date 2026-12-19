#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>

#import <os/log.h>

#import "GNIconPreview.h"
#import "GNNativeMesh.h"
#import "GNSystemAnimator.h"

#define GN_VERSION "0.1.0"

#pragma mark - Interfaces

@interface SBHomeScreenViewController : UIViewController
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
}

- (void)viewDidDisappear:(BOOL)animated {

    %orig;

    // Останавливаем только автономный
    // предпросмотр карточки.

    [GNNativeMesh stopDemo];

    // GNSystemAnimator здесь не останавливаем:
    // домашний экран может исчезнуть до завершения
    // системного перехода.
}

%end

%end

#pragma mark - Application container

%group GNApplicationContainer

%hook SBFluidSwitcherItemContainer

- (void)didMoveToWindow {

    %orig;

    if (self.window) {

        [[GNSystemAnimator sharedInstance]
            registerContainer:self];

    } else {

        [[GNSystemAnimator sharedInstance]
            unregisterContainer:self];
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

        BOOL supported =
            [GNNativeMesh isSupported];

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] Native Mesh API: %{public}@",
            supported ? @"SUPPORTED" : @"UNSUPPORTED"
        );

        Class containerClass =
            NSClassFromString(
                @"SBFluidSwitcherItemContainer"
            );

        if (supported &&
            containerClass &&
            [containerClass isSubclassOfClass:
                [UIView class]]) {

            %init(GNApplicationContainer);

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] SYSTEM container integration enabled"
            );

        } else {

            os_log(
                OS_LOG_DEFAULT,
                "[Genie15] SYSTEM integration unavailable"
            );
        }
    }
}