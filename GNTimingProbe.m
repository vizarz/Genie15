#import "GNTimingProbe.h"

#import <QuartzCore/QuartzCore.h>
#import <os/log.h>
#import <math.h>

extern void GNReportInjectionStatus(
    CALayer *layer,
    const char *mode
);

#define GN_TIMING_ENABLED 1

#define GN_TIMING_MAX_ANCESTORS 5
#define GN_TIMING_MAX_CHILD_DEPTH 4
#define GN_TIMING_MAX_LAYERS 24
#define GN_TIMING_MAX_ANIMATIONS 32
#define GN_TIMING_MAX_GROUP_DEPTH 3

#define GN_TIME_LOG(...) \
    os_log(OS_LOG_DEFAULT, "[Genie15] TIMING " __VA_ARGS__)

@interface GNTimingProbe ()

@property (nonatomic, weak) UIView *container;

@property (nonatomic, assign) BOOL running;
@property (nonatomic, assign) BOOL closing;

@property (nonatomic, assign) NSUInteger stage;
@property (nonatomic, assign) NSUInteger callbacks;

@property (nonatomic, assign) NSUInteger layerCount;
@property (nonatomic, assign) NSUInteger animationCount;

@property (nonatomic, assign) CFTimeInterval startTime;
@property (nonatomic, assign) CFTimeInterval lastSampleTime;

@end

@implementation GNTimingProbe

#pragma mark - Singleton

+ (instancetype)sharedInstance
{
    static GNTimingProbe *instance = nil;

    static dispatch_once_t onceToken;

    dispatch_once(&onceToken, ^{
        instance = [[GNTimingProbe alloc] init];
    });

    return instance;
}

#pragma mark - Helpers

- (NSString *)modeName
{
    return self.closing ? @"CLOSE" : @"OPEN";
}

- (NSString *)ownerNameForLayer:(CALayer *)layer
{
    id owner = layer.delegate;

    if (!owner) {
        return @"none";
    }

    return NSStringFromClass([owner class]);
}

- (BOOL)isGenieAnimationKey:(NSString *)key
{
    return [key hasPrefix:@"com.genie15."];
}

#pragma mark - Animation analysis

- (void)reportAnimation:(CAAnimation *)animation
                    key:(NSString *)key
                  owner:(NSString *)owner
                  depth:(NSUInteger)depth
{
    if (!animation ||
        depth > GN_TIMING_MAX_GROUP_DEPTH ||
        self.animationCount >= GN_TIMING_MAX_ANIMATIONS) {

        return;
    }

    self.animationCount++;

    NSString *className =
        NSStringFromClass(animation.class);

    NSString *keyPath = @"none";

    if ([animation isKindOfClass:
            [CAPropertyAnimation class]]) {

        CAPropertyAnimation *property =
            (CAPropertyAnimation *)animation;

        keyPath = property.keyPath ?: @"none";
    }

    GN_TIME_LOG(
        "ANIM | mode=%{public}@ | "
        "owner=%{public}@ | "
        "key=%{public}@ | "
        "class=%{public}@ | "
        "path=%{public}@ | "
        "duration=%.5f | "
        "speed=%.4f | "
        "begin=%.5f | "
        "offset=%.5f | "
        "depth=%lu",

        [self modeName],
        owner,
        key,
        className,
        keyPath,
        (double)animation.duration,
        (double)animation.speed,
        (double)animation.beginTime,
        (double)animation.timeOffset,
        (unsigned long)depth
    );

    if ([animation isKindOfClass:
            [CASpringAnimation class]]) {

        CASpringAnimation *spring =
            (CASpringAnimation *)animation;

        GN_TIME_LOG(
            "SPRING | owner=%{public}@ | "
            "key=%{public}@ | "
            "mass=%.4f | "
            "stiffness=%.4f | "
            "damping=%.4f | "
            "velocity=%.4f | "
            "settling=%.5f",

            owner,
            key,
            (double)spring.mass,
            (double)spring.stiffness,
            (double)spring.damping,
            (double)spring.initialVelocity,
            (double)spring.settlingDuration
        );
    }

    if ([animation isKindOfClass:
            [CAKeyframeAnimation class]]) {

        CAKeyframeAnimation *keyframe =
            (CAKeyframeAnimation *)animation;

        GN_TIME_LOG(
            "KEYFRAME | owner=%{public}@ | "
            "key=%{public}@ | "
            "values=%lu | "
            "keyTimes=%lu | "
            "mode=%{public}@",

            owner,
            key,
            (unsigned long)keyframe.values.count,
            (unsigned long)keyframe.keyTimes.count,
            keyframe.calculationMode ?: @"none"
        );
    }

    if ([animation isKindOfClass:
            [CAAnimationGroup class]]) {

        CAAnimationGroup *group =
            (CAAnimationGroup *)animation;

        GN_TIME_LOG(
            "GROUP | owner=%{public}@ | "
            "key=%{public}@ | "
            "children=%lu",

            owner,
            key,
            (unsigned long)group.animations.count
        );

        NSUInteger index = 0;

        for (CAAnimation *child in group.animations) {

            if (self.animationCount >=
                GN_TIMING_MAX_ANIMATIONS) {

                break;
            }

            NSString *childKey =
                [NSString stringWithFormat:
                    @"%@[%lu]",
                    key,
                    (unsigned long)index];

            [self reportAnimation:child
                              key:childKey
                            owner:owner
                            depth:depth + 1];

            index++;
        }
    }
}

#pragma mark - Layer analysis

- (void)reportLayer:(CALayer *)layer
               role:(NSString *)role
{
    if (!layer ||
        self.layerCount >= GN_TIMING_MAX_LAYERS) {

        return;
    }

    self.layerCount++;

    NSString *owner =
        [self ownerNameForLayer:layer];

    NSString *layerClass =
        NSStringFromClass(layer.class);

    NSArray<NSString *> *keys =
        [layer.animationKeys copy];

    NSMutableArray<NSString *> *systemKeys =
        [NSMutableArray array];

    for (NSString *key in keys) {

        if (![self isGenieAnimationKey:key]) {
            [systemKeys addObject:key];
        }
    }

    CALayer *presentation =
        (CALayer *)layer.presentationLayer;

    CGFloat modelScaleX =
        layer.transform.m11;

    CGFloat modelScaleY =
        layer.transform.m22;

    CGFloat displayScaleX =
        presentation
            ? presentation.transform.m11
            : -1.0;

    CGFloat displayScaleY =
        presentation
            ? presentation.transform.m22
            : -1.0;

    CGPoint modelPosition = layer.position;

    CGPoint displayPosition =
        presentation
            ? presentation.position
            : CGPointMake(-1.0, -1.0);

    CGFloat modelWidth =
        CGRectGetWidth(layer.bounds);

    CGFloat displayWidth =
        presentation
            ? CGRectGetWidth(presentation.bounds)
            : -1.0;

    CFTimeInterval now =
        CACurrentMediaTime();

    CFTimeInterval localTime =
        [layer convertTime:now fromLayer:nil];

    GN_TIME_LOG(
        "LAYER | mode=%{public}@ | "
        "role=%{public}@ | "
        "owner=%{public}@ | "
        "class=%{public}@ | "
        "speed=%.4f | "
        "begin=%.5f | "
        "offset=%.5f | "
        "local=%.5f | "
        "systemAnimations=%lu",

        [self modeName],
        role,
        owner,
        layerClass,
        (double)layer.speed,
        (double)layer.beginTime,
        (double)layer.timeOffset,
        (double)localTime,
        (unsigned long)systemKeys.count
    );

    GN_TIME_LOG(
        "GEOMETRY | owner=%{public}@ | "
        "role=%{public}@ | "
        "modelScale=(%.4f,%.4f) | "
        "displayScale=(%.4f,%.4f) | "
        "modelPos=(%.2f,%.2f) | "
        "displayPos=(%.2f,%.2f) | "
        "boundsW=%.2f/%.2f",

        owner,
        role,

        (double)modelScaleX,
        (double)modelScaleY,

        (double)displayScaleX,
        (double)displayScaleY,

        (double)modelPosition.x,
        (double)modelPosition.y,

        (double)displayPosition.x,
        (double)displayPosition.y,

        (double)modelWidth,
        (double)displayWidth
    );

    for (NSString *key in systemKeys) {

        if (self.animationCount >=
            GN_TIMING_MAX_ANIMATIONS) {

            break;
        }

        CAAnimation *animation =
            [layer animationForKey:key];

        if (!animation) {
            continue;
        }

        [self reportAnimation:animation
                          key:key
                        owner:owner
                        depth:0];
    }
}

#pragma mark - Layer hierarchy

- (void)inspectChildrenOfLayer:(CALayer *)layer
                         depth:(NSUInteger)depth
{
    if (!layer ||
        depth > GN_TIMING_MAX_CHILD_DEPTH ||
        self.layerCount >= GN_TIMING_MAX_LAYERS) {

        return;
    }

    NSArray<CALayer *> *children =
        [layer.sublayers copy];

    for (CALayer *child in children) {

        if (self.layerCount >= GN_TIMING_MAX_LAYERS) {
            break;
        }

        NSString *role =
            [NSString stringWithFormat:
                @"CHILD_%lu",
                (unsigned long)depth];

        [self reportLayer:child
                     role:role];

        [self inspectChildrenOfLayer:child
                               depth:depth + 1];
    }
}

#pragma mark - Sampling

- (void)sampleStage:(NSString *)name
           progress:(CGFloat)progress
{
    UIView *container = self.container;

    if (!container || !container.window) {
        return;
    }

    CFTimeInterval now =
        CACurrentMediaTime();

    self.layerCount = 0;
    self.animationCount = 0;

    GN_TIME_LOG(
        "SAMPLE | mode=%{public}@ | "
        "stage=%{public}@ | "
        "P=%.1f%% | "
        "elapsed=%.5f | "
        "callbacks=%lu",

        [self modeName],
        name,
        (double)(progress * 100.0),
        (double)(now - self.startTime),
        (unsigned long)self.callbacks
    );

    CALayer *root = container.layer;

    [self reportLayer:root
                 role:@"CONTAINER"];

    CALayer *parent = root.superlayer;

    for (NSUInteger i = 0;
         parent && i < GN_TIMING_MAX_ANCESTORS;
         i++) {

        NSString *role =
            [NSString stringWithFormat:
                @"PARENT_%lu",
                (unsigned long)(i + 1)];

        [self reportLayer:parent
                     role:role];

        parent = parent.superlayer;
    }

    [self inspectChildrenOfLayer:root
                           depth:1];

    CFTimeInterval cost =
        CACurrentMediaTime() - now;

    self.lastSampleTime = now;

    GN_TIME_LOG(
        "SAMPLE END | mode=%{public}@ | "
        "stage=%{public}@ | "
        "layers=%lu | "
        "animations=%lu | "
        "cost=%.3fms",

        [self modeName],
        name,
        (unsigned long)self.layerCount,
        (unsigned long)self.animationCount,
        (double)(cost * 1000.0)
    );
}

#pragma mark - Public API

- (void)beginWithContainer:(UIView *)container
                  closing:(BOOL)closing
{
    if (!GN_TIMING_ENABLED ||
        !container ||
        !container.window) {

        return;
    }

    if (self.running) {
        [self finishWithReason:@"REPLACED"];
    }

    self.container = container;

    self.running = YES;
    self.closing = closing;

    self.stage = 0;
    self.callbacks = 0;

    self.startTime = CACurrentMediaTime();
    self.lastSampleTime = 0.0;

        GN_TIME_LOG(
        "IDENTITY | mode=%{public}@ "
        "| container=%{public}p "
        "| layer=%{public}p "
        "| time=%.6f",
        closing ? @"CLOSE" : @"OPEN",
        (__bridge void *)container,
        (__bridge void *)container.layer,
        CACurrentMediaTime()
    );

    GNReportInjectionStatus(
        container.layer,
        closing ? "CLOSE_START" : "OPEN_START"
    );
}

- (void)inspectContainer:(UIView *)container
                progress:(CGFloat)progress
{
    if (!GN_TIMING_ENABLED ||
        !self.running ||
        !container ||
        self.container != container ||
        !isfinite(progress)) {

        return;
    }

    self.callbacks++;

    @try {

        if (self.stage == 0) {

            self.stage = 1;

            [self sampleStage:@"A"
                     progress:progress];

            return;
        }

        if (self.stage == 1) {

            BOOL reachedMiddle =
                self.closing
                    ? progress <= 0.35
                    : progress >= 0.60;

            if (reachedMiddle) {

                self.stage = 2;

                [self sampleStage:@"B"
                         progress:progress];

                return;
            }
        }

        if (self.stage == 2) {

            BOOL reachedEnd =
                self.closing
                    ? progress <= 0.10
                    : progress >= 0.92;

            if (reachedEnd) {

                self.stage = 3;

                [self sampleStage:@"C"
                         progress:progress];
            }
        }

    } @catch (NSException *exception) {

        GN_TIME_LOG(
            "EXCEPTION | reason=%{public}@",
            exception.reason
        );

        [self finishWithReason:@"EXCEPTION"];
    }
}

- (void)finishWithReason:(NSString *)reason
{
    if (!self.running) {
        return;
    }

    CFTimeInterval duration =
        CACurrentMediaTime() - self.startTime;

    UIView *container = self.container;

    GNReportInjectionStatus(
        container.layer,
        self.closing ? "CLOSE_END" : "OPEN_END"
    );

    GN_TIME_LOG(
        "FINISHED | mode=%{public}@ | "
        "reason=%{public}@ | "
        "duration=%.5fs | "
        "callbacks=%lu | stages=%lu",

        [self modeName],
        reason,
        (double)duration,
        (unsigned long)self.callbacks,
        (unsigned long)self.stage
    );

    self.running = NO;
    self.container = nil;

    self.stage = 0;
    self.callbacks = 0;
}

@end