#import "GNGenieAnimator.h"

#import <math.h>
#import <os/log.h>

#pragma mark - Math

static inline CGFloat GNClamp(CGFloat x) {

    return fmax(0.0, fmin(1.0, x));
}

static inline CGFloat GNLerp(CGFloat a,
                             CGFloat b,
                             CGFloat t) {

    return a + (b - a) * t;
}

static inline CGFloat GNSmooth(CGFloat x) {

    x = GNClamp(x);

    return x * x * (3.0 - 2.0 * x);
}

static inline CGFloat GNSmoother(CGFloat x) {

    x = GNClamp(x);

    return x * x * x *
        (x * (x * 6.0 - 15.0) + 10.0);
}

#pragma mark - Private properties

@interface GNGenieAnimator ()

@property (nonatomic, strong)
    NSMutableArray<CALayer *> *strips;

@property (nonatomic, strong)
    CALayer *containerLayer;

@property (nonatomic, strong)
    CADisplayLink *displayLink;

@property (nonatomic, assign)
    CGRect sourceRect;

@property (nonatomic, assign)
    CGRect targetRect;

@property (nonatomic, assign)
    CFTimeInterval startTime;

@property (nonatomic, assign)
    BOOL reversed;

@property (nonatomic, assign, readwrite)
    BOOL running;

@property (nonatomic, copy)
    void (^completion)(void);

@end

@implementation GNGenieAnimator

#pragma mark - Initialization

- (instancetype)init {

    self = [super init];

    if (self) {

        _style = GNAnimationStyleMacOS;

        _stripCount = 64;

        _duration = 0.75;

        _running = NO;

        _strips = [NSMutableArray array];
    }

    return self;
}

#pragma mark - Animation setup

- (void)animateImage:(UIImage *)image
              inView:(UIView *)hostView
            fromRect:(CGRect)sourceRect
              toRect:(CGRect)targetRect
             reverse:(BOOL)reverse
          completion:(void (^)(void))completion {

    if (self.running) {

        [self cancel];
    }

    if (!image.CGImage ||
        !hostView ||
        CGRectIsEmpty(sourceRect) ||
        CGRectIsEmpty(targetRect)) {

        if (completion) {
            completion();
        }

        return;
    }

    self.sourceRect = sourceRect;
    self.targetRect = targetRect;

    self.reversed = reverse;

    self.completion = completion;

    self.running = YES;

    NSInteger count = MAX(8, MIN(self.stripCount, 160));

    [CATransaction begin];

    [CATransaction setDisableActions:YES];

    self.containerLayer = [CALayer layer];

    self.containerLayer.frame = hostView.bounds;

    self.containerLayer.masksToBounds = NO;

    [hostView.layer addSublayer:self.containerLayer];

    for (NSInteger i = 0; i < count; i++) {

        CALayer *strip = [CALayer layer];

        CGFloat v0 = (CGFloat)i / count;

        CGFloat v1 = (CGFloat)(i + 1) / count;

        strip.contents = (__bridge id)image.CGImage;

        strip.contentsScale = image.scale;

        strip.contentsGravity = kCAGravityResize;

        strip.contentsRect = CGRectMake(
            0.0,
            v0,
            1.0,
            v1 - v0
        );

        strip.minificationFilter = kCAFilterLinear;

        strip.magnificationFilter = kCAFilterLinear;

        strip.opaque = NO;

        strip.masksToBounds = YES;

        [self.containerLayer addSublayer:strip];

        [self.strips addObject:strip];
    }

    [self updateProgress:reverse ? 1.0 : 0.0];

    [CATransaction commit];

    self.startTime = CACurrentMediaTime();

    self.displayLink =
        [CADisplayLink displayLinkWithTarget:self
                                   selector:@selector(tick:)];

    self.displayLink.preferredFramesPerSecond = 60;

    [self.displayLink addToRunLoop:NSRunLoop.mainRunLoop
                           forMode:NSRunLoopCommonModes];
}

#pragma mark - Display Link

- (void)tick:(CADisplayLink *)link {

    if (!self.running) {
        return;
    }

    CFTimeInterval elapsed =
        CACurrentMediaTime() - self.startTime;

    CGFloat t =
        GNClamp(elapsed / MAX(self.duration, 0.01));

    CGFloat progress =
        self.reversed ? 1.0 - t : t;

    [self updateProgress:progress];

    if (t >= 1.0) {

        [self finishAnimation];
    }
}

#pragma mark - Geometry

- (CGFloat)verticalPositionForRow:(CGFloat)row
                        progress:(CGFloat)p
                     targetBelow:(BOOL)targetBelow {

    CGRect source = self.sourceRect;

    CGRect target = self.targetRect;

    CGFloat top = GNLerp(
        CGRectGetMinY(source),
        CGRectGetMinY(target),
        GNSmooth(p)
    );

    CGFloat height = GNLerp(
        CGRectGetHeight(source),
        CGRectGetHeight(target),
        GNSmooth(p)
    );

    CGFloat orientedRow =
        targetBelow ? row : 1.0 - row;

    CGFloat strength =
        self.style == GNAnimationStyleMacOS
        ? 0.70
        : 0.28;

    CGFloat wave = sin(M_PI * p);

    CGFloat warpedRow =
        orientedRow +
        strength *
        wave *
        orientedRow *
        (1.0 - orientedRow);

    CGFloat finalRow =
        targetBelow ? warpedRow : 1.0 - warpedRow;

    return top + height * finalRow;
}

#pragma mark - Main animation

- (void)updateProgress:(CGFloat)progress {

    CGFloat p = GNClamp(progress);

    CGRect source = self.sourceRect;

    CGRect target = self.targetRect;

    NSInteger count = self.strips.count;

    if (count == 0) {
        return;
    }

    BOOL macStyle =
        self.style == GNAnimationStyleMacOS;

    BOOL targetBelow =
        CGRectGetMidY(target) >= CGRectGetMidY(source);

    CGFloat sourceWidth = CGRectGetWidth(source);

    CGFloat targetWidth = CGRectGetWidth(target);

    CGFloat sourceCenter = CGRectGetMidX(source);

    CGFloat targetCenter = CGRectGetMidX(target);

    CGFloat delay = macStyle ? 0.52 : 0.25;

    CGFloat bendStrength = macStyle ? 0.14 : 0.05;

    CGFloat overlap =
        1.0 / UIScreen.mainScreen.scale;

    [CATransaction begin];

    [CATransaction setDisableActions:YES];

    for (NSInteger i = 0; i < count; i++) {

        CALayer *strip = self.strips[i];

        CGFloat v0 = (CGFloat)i / count;

        CGFloat v1 = (CGFloat)(i + 1) / count;

        CGFloat v = (v0 + v1) * 0.5;

        CGFloat influence =
            targetBelow ? v : 1.0 - v;

        // Полосы ближе к иконке
        // начинают сужаться раньше.

        CGFloat localProgress = GNClamp(
            (p - (1.0 - influence) * delay)
            / (1.0 - delay)
        );

        CGFloat deformation =
            macStyle
            ? GNSmoother(localProgress)
            : GNSmooth(localProgress);

        CGFloat width = GNLerp(
            sourceWidth,
            targetWidth,
            deformation
        );

        CGFloat centerX = GNLerp(
            sourceCenter,
            targetCenter,
            deformation
        );

        // Дополнительное искривление поверхности.

        CGFloat bend =
            sin(M_PI * p) *
            sin(M_PI * influence) *
            (targetCenter - sourceCenter) *
            bendStrength;

        centerX += bend;

        CGFloat y0 =
            [self verticalPositionForRow:v0
                                progress:p
                             targetBelow:targetBelow];

        CGFloat y1 =
            [self verticalPositionForRow:v1
                                progress:p
                             targetBelow:targetBelow];

        CGFloat x = centerX - width * 0.5;

        CGFloat height = MAX(0.1, y1 - y0);

        strip.frame = CGRectMake(
            x,
            y0,
            MAX(1.0, width),
            height + (i + 1 < count ? overlap : 0.0)
        );
    }

    [CATransaction commit];
}

#pragma mark - Cleanup

- (void)finishAnimation {

    void (^completion)(void) = self.completion;

    [self cancel];

    if (completion) {

        completion();
    }
}

- (void)cancel {

    self.running = NO;

    [self.displayLink invalidate];

    self.displayLink = nil;

    [self.containerLayer removeFromSuperlayer];

    self.containerLayer = nil;

    [self.strips removeAllObjects];

    self.completion = nil;
}

#pragma mark - Test image

+ (UIImage *)demoImageWithSize:(CGSize)size
                         style:(GNAnimationStyle)style {

    BOOL macStyle =
        style == GNAnimationStyleMacOS;

    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc]
            initWithSize:size];

    return [renderer imageWithActions:
        ^(UIGraphicsImageRendererContext *context) {

        CGContextRef ctx = context.CGContext;

        CGRect bounds = CGRectMake(
            0,
            0,
            size.width,
            size.height
        );

        UIBezierPath *path =
            [UIBezierPath
                bezierPathWithRoundedRect:bounds
                cornerRadius:30.0];

        [path addClip];

        UIColor *color1 =
            macStyle
            ? [UIColor colorWithRed:0.28
                              green:0.12
                               blue:0.85
                              alpha:1.0]
            : [UIColor colorWithRed:0.02
                              green:0.48
                               blue:0.95
                              alpha:1.0];

        UIColor *color2 =
            macStyle
            ? [UIColor colorWithRed:0.90
                              green:0.15
                               blue:0.55
                              alpha:1.0]
            : [UIColor colorWithRed:0.03
                              green:0.82
                               blue:0.70
                              alpha:1.0];

        NSArray *colors = @[
            (__bridge id)color1.CGColor,
            (__bridge id)color2.CGColor
        ];

        CGColorSpaceRef space =
            CGColorSpaceCreateDeviceRGB();

        CGGradientRef gradient =
            CGGradientCreateWithColors(
                space,
                (__bridge CFArrayRef)colors,
                NULL
            );

        CGContextDrawLinearGradient(
            ctx,
            gradient,
            CGPointZero,
            CGPointMake(size.width, size.height),
            0
        );

        CGGradientRelease(gradient);

        CGColorSpaceRelease(space);

        // Сетка для демонстрации деформации.

        CGContextSetStrokeColorWithColor(
            ctx,
            [UIColor colorWithWhite:1.0
                              alpha:0.22].CGColor
        );

        CGContextSetLineWidth(ctx, 1.0);

        for (CGFloat x = 0; x < size.width; x += 28) {

            CGContextMoveToPoint(ctx, x, 0);

            CGContextAddLineToPoint(
                ctx,
                x,
                size.height
            );
        }

        for (CGFloat y = 0; y < size.height; y += 28) {

            CGContextMoveToPoint(ctx, 0, y);

            CGContextAddLineToPoint(
                ctx,
                size.width,
                y
            );
        }

        CGContextStrokePath(ctx);

        NSMutableParagraphStyle *paragraph =
            [[NSMutableParagraphStyle alloc] init];

        paragraph.alignment =
            NSTextAlignmentCenter;

        NSDictionary *titleAttributes = @{

            NSFontAttributeName:
                [UIFont boldSystemFontOfSize:36],

            NSForegroundColorAttributeName:
                UIColor.whiteColor,

            NSParagraphStyleAttributeName:
                paragraph
        };

        NSDictionary *subtitleAttributes = @{

            NSFontAttributeName:
                [UIFont systemFontOfSize:20
                                  weight:UIFontWeightMedium],

            NSForegroundColorAttributeName:
                UIColor.whiteColor,

            NSParagraphStyleAttributeName:
                paragraph
        };

        [@"Genie15"
            drawInRect:CGRectMake(
                0,
                size.height * 0.5 - 50,
                size.width,
                50
            )
            withAttributes:titleAttributes];

        NSString *subtitle =
            macStyle
            ? @"macOS Style"
            : @"iOS Style";

        [subtitle
            drawInRect:CGRectMake(
                0,
                size.height * 0.5 + 4,
                size.width,
                35
            )
            withAttributes:subtitleAttributes];

    }];
}

#pragma mark - Demo

+ (void)runDemoInView:(UIView *)hostView {

    if (!hostView.window ||
        CGRectIsEmpty(hostView.bounds)) {

        os_log(OS_LOG_DEFAULT,
               "[Genie15] Demo host unavailable");

        return;
    }

    UIView *overlay =
        [[UIView alloc] initWithFrame:hostView.bounds];

    overlay.userInteractionEnabled = NO;

    overlay.backgroundColor = UIColor.clearColor;

    overlay.autoresizingMask =
        UIViewAutoresizingFlexibleWidth |
        UIViewAutoresizingFlexibleHeight;

    [hostView addSubview:overlay];

    os_log(OS_LOG_DEFAULT,
           "[Genie15] Starting visual demo");

    [self runDemoStage:0
                overlay:overlay];
}

+ (void)runDemoStage:(NSInteger)stage
             overlay:(UIView *)overlay {

    if (stage >= 4 || !overlay.window) {

        [overlay removeFromSuperview];

        os_log(OS_LOG_DEFAULT,
               "[Genie15] Demo completed");

        return;
    }

    CGFloat width =
        CGRectGetWidth(overlay.bounds);

    CGFloat height =
        CGRectGetHeight(overlay.bounds);

    BOOL macStyle = stage < 2;

    BOOL reverse = stage % 2 == 1;

    GNAnimationStyle style =
        macStyle
        ? GNAnimationStyleMacOS
        : GNAnimationStyleIOS;

    CGRect sourceRect = CGRectMake(
        16,
        50,
        width - 32,
        height - 120
    );

    CGFloat iconSize = 56.0;

    CGFloat iconX =
        macStyle
        ? width - 80.0
        : 24.0;

    CGRect targetRect = CGRectMake(
        iconX,
        height - 90.0,
        iconSize,
        iconSize
    );

    UIImage *image =
        [self demoImageWithSize:sourceRect.size
                         style:style];

    GNGenieAnimator *animator =
        [[GNGenieAnimator alloc] init];

    animator.style = style;

    animator.stripCount = 64;

    // Намеренно замедленные значения
    // для первой визуальной проверки.

    animator.duration =
        macStyle ? 1.4 : 0.9;

    os_log(OS_LOG_DEFAULT,
           "[Genie15] Demo stage: %ld",
           (long)stage);

    [animator animateImage:image
                    inView:overlay
                  fromRect:sourceRect
                    toRect:targetRect
                   reverse:reverse
                completion:^{

        [self runDemoStage:stage + 1
                   overlay:overlay];

    }];
}

@end