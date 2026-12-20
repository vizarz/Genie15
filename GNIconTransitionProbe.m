#import "GNIconTransitionProbe.h"

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <os/log.h>
#import <math.h>

#define GN_ICON_PROBE_MAX_ANCESTORS 6
#define GN_ICON_PROBE_MAX_DEPTH 8

#define GN_ICON_PROBE_MAX_REPORTS 42
#define GN_ICON_PROBE_MAX_VISITED 220

#define GN_ICON_PROBE_STAGE_A 0.08
#define GN_ICON_PROBE_STAGE_B 0.45
#define GN_ICON_PROBE_STAGE_C 0.82

@interface GNIconTransitionProbe ()

@property (nonatomic, weak)
    UIView *container;

@property (nonatomic, assign)
    CGRect targetRect;

@property (nonatomic, assign)
    BOOL running;

@property (nonatomic, assign)
    NSUInteger currentStage;

@property (nonatomic, assign)
    NSUInteger nextIdentifier;

@property (nonatomic, assign)
    NSUInteger reportCount;

@property (nonatomic, assign)
    NSUInteger visitedCount;

@property (nonatomic, strong)
    NSMapTable<CALayer *, NSNumber *> *identifiers;

@property (nonatomic, strong)
    NSHashTable<CALayer *> *visitedLayers;

@property (nonatomic, assign)
    CGRect activeRect;

@property (nonatomic, assign)
    CFTimeInterval startTime;

@end

@implementation GNIconTransitionProbe

#pragma mark - Singleton

+ (instancetype)sharedInstance {

    static GNIconTransitionProbe *instance = nil;

    static dispatch_once_t onceToken;

    dispatch_once(&onceToken, ^{

        instance =
            [[GNIconTransitionProbe alloc] init];
    });

    return instance;
}

- (instancetype)init {

    self = [super init];

    if (self) {

        _identifiers =
            [NSMapTable weakToStrongObjectsMapTable];

        _visitedLayers =
            [NSHashTable weakObjectsHashTable];

        _nextIdentifier = 1;
    }

    return self;
}

#pragma mark - Layer identification

- (NSUInteger)identifierForLayer:(CALayer *)layer {

    if (!layer) {
        return 0;
    }

    NSNumber *identifier =
        [self.identifiers objectForKey:layer];

    if (!identifier) {

        identifier = @(self.nextIdentifier++);

        [self.identifiers setObject:identifier
                             forKey:layer];
    }

    return identifier.unsignedIntegerValue;
}

- (NSString *)ownerClassForLayer:(CALayer *)layer {

    id owner = layer.delegate;

    if (!owner) {
        return @"-";
    }

    return NSStringFromClass([owner class]);
}

- (BOOL)isInterestingClass:(NSString *)name {

    if (!name.length) {
        return NO;
    }

    static NSArray<NSString *> *keywords;

    static dispatch_once_t onceToken;

    dispatch_once(&onceToken, ^{

        keywords = @[
            @"Icon",
            @"Zoom",
            @"Snapshot",
            @"Clip",
            @"Transition",
            @"Crossfade",
            @"Switcher",
            @"Mask",
            @"Portal",
            @"Replicant"
        ];
    });

    for (NSString *keyword in keywords) {

        if ([name rangeOfString:keyword
                       options:NSCaseInsensitiveSearch]
            .location != NSNotFound) {

            return YES;
        }
    }

    return NO;
}

#pragma mark - Presentation geometry

- (BOOL)getScreenRect:(CGRect *)result
              forLayer:(CALayer *)layer
                window:(UIWindow *)window {

    if (!result || !layer || !window) {
        return NO;
    }

    CALayer *presentation =
        (CALayer *)layer.presentationLayer;

    CALayer *windowPresentation =
        (CALayer *)window.layer.presentationLayer;

    if (!presentation ||
        !windowPresentation) {

        return NO;
    }

    CALayer *current = presentation;

    BOOL sameTree = NO;

    NSUInteger depth = 0;

    while (current && depth < 128) {

        if (current == windowPresentation) {

            sameTree = YES;

            break;
        }

        current = current.superlayer;

        depth++;
    }

    if (!sameTree) {
        return NO;
    }

    CGRect windowRect =
        [presentation convertRect:presentation.bounds
                          toLayer:windowPresentation];

    if (CGRectIsNull(windowRect) ||
        CGRectIsInfinite(windowRect) ||
        CGRectIsEmpty(windowRect)) {

        return NO;
    }

    CGRect screenRect =
        [window convertRect:windowRect
          toCoordinateSpace:
            window.screen.coordinateSpace];

    if (!isfinite(screenRect.origin.x) ||
        !isfinite(screenRect.origin.y) ||
        !isfinite(screenRect.size.width) ||
        !isfinite(screenRect.size.height)) {

        return NO;
    }

    if (CGRectIsNull(screenRect) ||
        CGRectIsInfinite(screenRect) ||
        CGRectIsEmpty(screenRect)) {

        return NO;
    }

    *result = screenRect;

    return YES;
}

#pragma mark - Candidate filtering

- (BOOL)rectIsRelevant:(CGRect)rect {

    if (CGRectIsEmpty(rect)) {
        return NO;
    }

    CGRect activeArea =
        CGRectInset(self.activeRect, -35.0, -35.0);

    CGRect targetArea =
        CGRectInset(self.targetRect, -35.0, -35.0);

    return CGRectIntersectsRect(rect, activeArea) ||
           CGRectIntersectsRect(rect, targetArea);
}

#pragma mark - Reporting

- (void)reportLayer:(CALayer *)layer
              stage:(NSString *)stage
               role:(NSString *)role
             window:(UIWindow *)window
              force:(BOOL)force {

    if (!layer ||
        self.reportCount >= GN_ICON_PROBE_MAX_REPORTS) {

        return;
    }

    NSString *owner =
        [self ownerClassForLayer:layer];

    NSString *layerClass =
        NSStringFromClass(layer.class);

    CGRect rect = CGRectZero;

    BOOL hasRect =
        [self getScreenRect:&rect
                   forLayer:layer
                     window:window];

    CALayer *presentation =
        (CALayer *)layer.presentationLayer;

    BOOL hasContents = layer.contents != nil;

    BOOL interesting =
        [self isInterestingClass:owner] ||
        [self isInterestingClass:layerClass];

    CGFloat presentationOpacity =
        presentation
            ? presentation.opacity
            : -1.0;

    BOOL opacityDifferent =
        presentation &&
        fabs(layer.opacity -
             presentationOpacity) > 0.015;

    BOOL partialOpacity =
        presentation &&
        presentationOpacity > 0.01 &&
        presentationOpacity < 0.99;

    BOOL relevant =
        hasRect && [self rectIsRelevant:rect];

    if (!force) {

        if (!relevant) {
            return;
        }

        if (!interesting &&
            !hasContents &&
            !opacityDifferent &&
            !partialOpacity &&
            !layer.masksToBounds &&
            !layer.mask) {

            return;
        }
    }

    NSUInteger identifier =
        [self identifierForLayer:layer];

    NSUInteger parentIdentifier =
        [self identifierForLayer:layer.superlayer];

    CGFloat radius =
        presentation
            ? presentation.cornerRadius
            : layer.cornerRadius;

    NSInteger presentationHidden =
        presentation
            ? (NSInteger)presentation.hidden
            : -1;

    self.reportCount++;

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] ICONPROBE %{public}@ | #%lu parent=#%lu | %{public}@ | owner=%{public}@ | layer=%{public}@ | opacity=%.3f display=%.3f | hidden=%d/%ld | contents=%d | clip=%d mask=%d | radius=%.1f | x=%.1f y=%.1f w=%.1f h=%.1f",
        stage,
        (unsigned long)identifier,
        (unsigned long)parentIdentifier,
        role,
        owner,
        layerClass,
        (double)layer.opacity,
        (double)presentationOpacity,
        (int)layer.hidden,
        (long)presentationHidden,
        (int)hasContents,
        (int)layer.masksToBounds,
        (int)(layer.mask != nil),
        (double)radius,
        (double)CGRectGetMinX(rect),
        (double)CGRectGetMinY(rect),
        (double)CGRectGetWidth(rect),
        (double)CGRectGetHeight(rect)
    );
}

#pragma mark - Layer traversal

- (void)scanLayer:(CALayer *)layer
             depth:(NSUInteger)depth
          maxDepth:(NSUInteger)maxDepth
              role:(NSString *)role
             stage:(NSString *)stage
            window:(UIWindow *)window
        forceRoot:(BOOL)forceRoot {

    if (!layer ||
        depth > maxDepth ||
        self.reportCount >= GN_ICON_PROBE_MAX_REPORTS ||
        self.visitedCount >= GN_ICON_PROBE_MAX_VISITED) {

        return;
    }

    if ([self.visitedLayers containsObject:layer]) {
        return;
    }

    [self.visitedLayers addObject:layer];

    self.visitedCount++;

    BOOL force =
        forceRoot && depth == 0;

    [self reportLayer:layer
                stage:stage
                 role:role
               window:window
                force:force];

    if (depth >= maxDepth) {
        return;
    }

    NSArray<CALayer *> *children =
        [layer.sublayers copy];

    for (CALayer *child in children) {

        if (self.visitedCount >=
            GN_ICON_PROBE_MAX_VISITED) {

            break;
        }

        if (self.reportCount >=
            GN_ICON_PROBE_MAX_REPORTS) {

            break;
        }

        [self scanLayer:child
                  depth:depth + 1
               maxDepth:maxDepth
                   role:role
                  stage:stage
                 window:window
              forceRoot:NO];
    }
}

#pragma mark - Capture

- (void)captureStage:(NSString *)stage
                morph:(CGFloat)morph
             progress:(CGFloat)progress {

    UIView *container = self.container;

    UIWindow *window = container.window;

    if (!container || !window) {
        return;
    }

    CALayer *rootLayer = container.layer;

    if (!rootLayer) {
        return;
    }

    self.reportCount = 0;

    self.visitedCount = 0;

    [self.visitedLayers removeAllObjects];

    CGRect currentRect = CGRectZero;

    BOOL available =
        [self getScreenRect:&currentRect
                   forLayer:rootLayer
                     window:window];

    if (!available) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] ICONPROBE %{public}@ | geometry unavailable",
            stage
        );

        return;
    }

    self.activeRect = currentRect;

    CFTimeInterval captureStart =
        CACurrentMediaTime();

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] ICONPROBE %{public}@ BEGIN | morph=%.1f%% | P=%.1f%% | active=%{public}@ | target=%{public}@",
        stage,
        (double)(morph * 100.0),
        (double)(progress * 100.0),
        NSStringFromCGRect(currentRect),
        NSStringFromCGRect(self.targetRect)
    );

    // Report the active container and its ancestors first.

    CALayer *ancestor = rootLayer;

    NSUInteger level = 0;

    while (ancestor &&
           level <= GN_ICON_PROBE_MAX_ANCESTORS) {

        NSString *role =
            level == 0
                ? @"ACTIVE"
                : @"ANCESTOR";

        [self reportLayer:ancestor
                    stage:stage
                     role:role
                   window:window
                    force:YES];

        [self.visitedLayers addObject:ancestor];

        self.visitedCount++;

        if (ancestor == window.layer) {
            break;
        }

        ancestor = ancestor.superlayer;

        level++;
    }

    // Inspect nearby siblings before longer subtree scans.

    CALayer *branch = rootLayer;

    for (NSUInteger index = 0;
         index < GN_ICON_PROBE_MAX_ANCESTORS;
         index++) {

        CALayer *parent = branch.superlayer;

        if (!parent) {
            break;
        }

        NSArray<CALayer *> *siblings =
            [parent.sublayers copy];

        for (CALayer *sibling in siblings) {

            if (sibling == branch) {
                continue;
            }

            if (self.visitedCount >=
                GN_ICON_PROBE_MAX_VISITED ||
                self.reportCount >=
                GN_ICON_PROBE_MAX_REPORTS) {

                break;
            }

            [self reportLayer:sibling
                        stage:stage
                         role:@"SIBLING"
                       window:window
                        force:NO];

            self.visitedCount++;
        }

        if (parent == window.layer) {
            break;
        }

        branch = parent;
    }

    // Inspect application contents.

    NSArray<CALayer *> *children =
        [rootLayer.sublayers copy];

    for (CALayer *child in children) {

        [self scanLayer:child
                  depth:0
               maxDepth:GN_ICON_PROBE_MAX_DEPTH
                   role:@"CONTENT"
                  stage:stage
                 window:window
              forceRoot:YES];
    }

    // Inspect nearby sibling descendants.

    branch = rootLayer;

    for (NSUInteger index = 0;
         index < GN_ICON_PROBE_MAX_ANCESTORS;
         index++) {

        CALayer *parent = branch.superlayer;

        if (!parent) {
            break;
        }

        NSArray<CALayer *> *siblings =
            [parent.sublayers copy];

        for (CALayer *sibling in siblings) {

            if (sibling == branch) {
                continue;
            }

            if (self.visitedCount >=
                GN_ICON_PROBE_MAX_VISITED ||
                self.reportCount >=
                GN_ICON_PROBE_MAX_REPORTS) {

                break;
            }

            NSArray<CALayer *> *descendants =
                [sibling.sublayers copy];

            for (CALayer *child in descendants) {

                [self scanLayer:child
                          depth:0
                       maxDepth:3
                           role:@"NEARBY"
                          stage:stage
                         window:window
                      forceRoot:NO];
            }
        }

        if (parent == window.layer) {
            break;
        }

        branch = parent;
    }

    double cost =
        (CACurrentMediaTime() - captureStart)
        * 1000.0;

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] ICONPROBE %{public}@ END | reports=%lu | visited=%lu | cost=%.2fms",
        stage,
        (unsigned long)self.reportCount,
        (unsigned long)self.visitedCount,
        cost
    );
}

#pragma mark - Public API

- (void)beginWithContainer:(UIView *)container
               targetRect:(CGRect)targetRect {

    [self finish];

    if (!container ||
        !container.window ||
        CGRectIsEmpty(targetRect) ||
        CGRectIsNull(targetRect)) {

        return;
    }

    self.container = container;

    self.targetRect = targetRect;

    self.running = YES;

    self.currentStage = 0;

    self.nextIdentifier = 1;

    self.startTime = CACurrentMediaTime();

    [self.identifiers removeAllObjects];

    [self.visitedLayers removeAllObjects];

    os_log(
        OS_LOG_DEFAULT,
        "[Genie15] ICONPROBE START | container=%{public}@ | window=%{public}@",
        NSStringFromClass(container.class),
        NSStringFromClass(container.window.class)
    );
}

- (void)inspectContainer:(UIView *)container
                    morph:(CGFloat)morph
                 progress:(CGFloat)progress {

    if (!self.running ||
        !container ||
        container != self.container) {

        return;
    }

    @try {

        if (self.currentStage == 0 &&
            morph >= GN_ICON_PROBE_STAGE_A) {

            self.currentStage = 1;

            [self captureStage:@"A"
                         morph:morph
                      progress:progress];

            return;
        }

        if (self.currentStage == 1 &&
            morph >= GN_ICON_PROBE_STAGE_B) {

            self.currentStage = 2;

            [self captureStage:@"B"
                         morph:morph
                      progress:progress];

            return;
        }

        if (self.currentStage == 2 &&
            morph >= GN_ICON_PROBE_STAGE_C) {

            self.currentStage = 3;

            [self captureStage:@"C"
                         morph:morph
                      progress:progress];

            return;
        }

    } @catch (NSException *exception) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] ICONPROBE exception: %{public}@",
            exception.reason
        );

        [self finish];
    }
}

- (void)finish {

    BOOL wasRunning = self.running;

    NSUInteger stages = self.currentStage;

    self.running = NO;

    self.container = nil;

    self.currentStage = 0;

    self.activeRect = CGRectZero;

    [self.identifiers removeAllObjects];

    [self.visitedLayers removeAllObjects];

    if (wasRunning) {

        os_log(
            OS_LOG_DEFAULT,
            "[Genie15] ICONPROBE FINISHED | stages=%lu",
            (unsigned long)stages
        );
    }
}

@end