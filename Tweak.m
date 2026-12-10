#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <objc/runtime.h>

// ============================================================================
// رابط الصفحة المستهدفة (عدّله هنا مباشرة)
// ============================================================================
static NSString * const kTargetURL = @"https://www.google.com";
// ============================================================================

@interface BrhoFastWebOverlay : UIView <WKNavigationDelegate, WKUIDelegate>
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, strong) UIProgressView *progressBar;
@property (nonatomic, strong) UIButton *retryButton;
@end

static BrhoFastWebOverlay *gSharedOverlay = nil;

@implementation BrhoFastWebOverlay

+ (instancetype)sharedOverlayWithFrame:(CGRect)frame {
    if (!gSharedOverlay) {
        gSharedOverlay = [[BrhoFastWebOverlay alloc] initWithFrame:frame];
    } else {
        gSharedOverlay.frame = frame;
    }
    return gSharedOverlay;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.backgroundColor = [UIColor whiteColor];

        WKWebViewConfiguration *config = [[WKWebViewConfiguration alloc] init];
        config.allowsInlineMediaPlayback = YES;
        if (@available(iOS 10.0, *)) {
            config.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;
        }

        self.webView = [[WKWebView alloc] initWithFrame:self.bounds configuration:config];
        self.webView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.webView.navigationDelegate = self;
        self.webView.UIDelegate = self;
        self.webView.allowsBackForwardNavigationGestures = YES;
        if (@available(iOS 11.0, *)) {
            self.webView.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
        }
        [self addSubview:self.webView];

        // شريط تقدم علوي بسيط وسريع
        self.progressBar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleBar];
        self.progressBar.translatesAutoresizingMaskIntoConstraints = NO;
        self.progressBar.progressTintColor = [UIColor systemBlueColor];
        self.progressBar.trackTintColor = [UIColor clearColor];
        [self addSubview:self.progressBar];

        [NSLayoutConstraint activateConstraints:@[
            [self.progressBar.topAnchor constraintEqualToAnchor:self.safeAreaLayoutGuide.topAnchor],
            [self.progressBar.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [self.progressBar.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [self.progressBar.heightAnchor constraintEqualToConstant:2.0]
        ]];

        // زر إعادة محاولة بسيط يظهر فقط عند انقطاع الإنترنت
        self.retryButton = [UIButton buttonWithType:UIButtonTypeSystem];
        self.retryButton.translatesAutoresizingMaskIntoConstraints = NO;
        [self.retryButton setTitle:@"إعادة المحاولة" forState:UIControlStateNormal];
        [self.retryButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        self.retryButton.titleLabel.font = [UIFont boldSystemFontOfSize:15.0];
        self.retryButton.backgroundColor = [UIColor systemBlueColor];
        self.retryButton.layer.cornerRadius = 10.0;
        self.retryButton.hidden = YES;
        [self.retryButton addTarget:self action:@selector(loadPage) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:self.retryButton];

        [NSLayoutConstraint activateConstraints:@[
            [self.retryButton.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [self.retryButton.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [self.retryButton.widthAnchor constraintEqualToConstant:160.0],
            [self.retryButton.heightAnchor constraintEqualToConstant:44.0]
        ]];

        [self.webView addObserver:self
                       forKeyPath:@"estimatedProgress"
                          options:NSKeyValueObservingOptionNew
                          context:nil];

        [self loadPage];
    }
    return self;
}

- (void)loadPage {
    self.retryButton.hidden = YES;
    self.progressBar.alpha = 1.0f;
    self.progressBar.progress = 0.15f;
    NSURL *url = [NSURL URLWithString:kTargetURL];
    if (url) {
        NSURLRequest *req = [NSURLRequest requestWithURL:url
                                             cachePolicy:NSURLRequestUseProtocolCachePolicy
                                         timeoutInterval:15.0];
        [self.webView loadRequest:req];
    }
}

- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey,id> *)change
                       context:(void *)context {
    if (object == self.webView && [keyPath isEqualToString:@"estimatedProgress"]) {
        float p = (float)self.webView.estimatedProgress;
        [self.progressBar setProgress:p animated:YES];
        if (p >= 1.0f) {
            [UIView animateWithDuration:0.2 animations:^{
                self.progressBar.alpha = 0.0f;
            }];
        }
    }
}

- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    if (error.code == NSURLErrorCancelled) return;
    self.progressBar.alpha = 0.0f;
    self.retryButton.hidden = NO;
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)navigationAction decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    NSURL *url = navigationAction.request.URL;
    NSString *scheme = url.scheme.lowercaseString;
    if (scheme && ![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"] && ![scheme isEqualToString:@"about"]) {
        if ([[UIApplication sharedApplication] canOpenURL:url]) {
            [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
            decisionHandler(WKNavigationActionPolicyCancel);
            return;
        }
    }
    if (!navigationAction.targetFrame) {
        [webView loadRequest:navigationAction.request];
        decisionHandler(WKNavigationActionPolicyCancel);
        return;
    }
    decisionHandler(WKNavigationActionPolicyAllow);
}

- (WKWebView *)webView:(WKWebView *)webView createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration forNavigationAction:(WKNavigationAction *)navigationAction windowFeatures:(WKWindowFeatures *)windowFeatures {
    if (navigationAction.request.URL) {
        [webView loadRequest:navigationAction.request];
    }
    return nil;
}

- (void)removeFromSuperview {}
- (void)setHidden:(BOOL)hidden { [super setHidden:NO]; }
- (void)setAlpha:(CGFloat)alpha { [super setAlpha:1.0]; }

@end

static UIWindow *BrhoActiveWindow(void) {
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (scene.activationState == UISceneActivationStateForegroundActive &&
                [scene isKindOfClass:[UIWindowScene class]]) {
                UIWindowScene *ws = (UIWindowScene *)scene;
                for (UIWindow *w in ws.windows) {
                    if (w.isKeyWindow) return w;
                }
                if (ws.windows.count > 0) return ws.windows.firstObject;
            }
        }
    }
    return [UIApplication sharedApplication].keyWindow;
}

static void BrhoAttachToWindow(UIWindow *window) {
    UIWindow *target = window ?: BrhoActiveWindow();
    if (!target) return;
    BrhoFastWebOverlay *overlay = [BrhoFastWebOverlay sharedOverlayWithFrame:target.bounds];
    if (overlay.superview != target) {
        [target addSubview:overlay];
    }
    [target bringSubviewToFront:overlay];
}

static void (*orig_makeKeyAndVisible)(id, SEL);
static void swizzled_makeKeyAndVisible(UIWindow *self, SEL _cmd) {
    orig_makeKeyAndVisible(self, _cmd);
    BrhoAttachToWindow(self);
}

static void (*orig_didAddSubview)(id, SEL, UIView *);
static void swizzled_didAddSubview(UIWindow *self, SEL _cmd, UIView *subview) {
    orig_didAddSubview(self, _cmd, subview);
    if (gSharedOverlay && gSharedOverlay.superview == self && subview != gSharedOverlay) {
        [self bringSubviewToFront:gSharedOverlay];
    }
}

__attribute__((constructor))
static void BrhoWebTweakInit(void) {
    @autoreleasepool {
        Class winClass = [UIWindow class];

        Method m1 = class_getInstanceMethod(winClass, @selector(makeKeyAndVisible));
        if (m1) {
            orig_makeKeyAndVisible = (void (*)(id, SEL))method_getImplementation(m1);
            method_setImplementation(m1, (IMP)swizzled_makeKeyAndVisible);
        }

        Method m2 = class_getInstanceMethod(winClass, @selector(didAddSubview:));
        if (m2) {
            orig_didAddSubview = (void (*)(id, SEL, UIView *))method_getImplementation(m2);
            method_setImplementation(m2, (IMP)swizzled_didAddSubview);
        }

        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification * _Nonnull note) {
            BrhoAttachToWindow(nil);
        }];
    }
}
