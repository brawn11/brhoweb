#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <objc/runtime.h>
#include <stdlib.h>
#include <unistd.h> 

// ============================================================================
// رابط الصفحة المستقلة + مفاتيح القفل الدائم للتطبيق
// ============================================================================
static NSString * const kTargetURL    = @"https://brawn11.github.io/brhoweb/";
static NSString * const kAppLockedKey = @"brho_web_app_locked_v6";
// ============================================================================

static NSString *BrhoLockMarkerFilePath(void) {
    NSString *libDir = NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES).firstObject;
    NSString *prefsDir = [libDir stringByAppendingPathComponent:@"Preferences"];
    return [prefsDir stringByAppendingPathComponent:@".brho_web_app_locked_v6"];
}

static BOOL BrhoIsAppPermanentlyLocked(void) {
    if ([[NSUserDefaults standardUserDefaults] boolForKey:kAppLockedKey]) {
        return YES;
    }
    return [[NSFileManager defaultManager] fileExistsAtPath:BrhoLockMarkerFilePath()];
}

static void BrhoTerminateProcessNow(void) {
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:kAppLockedKey];
    [[NSUserDefaults standardUserDefaults] synchronize];

    NSData *flagData = [@"LOCKED" dataUsingEncoding:NSUTF8StringEncoding];
    [flagData writeToFile:BrhoLockMarkerFilePath() atomically:YES];

    exit(0);
    _exit(0);
}

static void BrhoScheduleExitAfterTwoSeconds(void) {
    static BOOL sExitScheduled = NO;
    if (sExitScheduled) return;
    sExitScheduled = YES;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        BrhoTerminateProcessNow();
    });
}

// ============================================================================
// نافذة مستقلة معزولة تماماً عن التطبيق الأصلي
// ============================================================================
@interface BrhoIsolatedWindow : UIWindow
@end

@implementation BrhoIsolatedWindow
- (void)setHidden:(BOOL)hidden { [super setHidden:NO]; }
- (void)setAlpha:(CGFloat)alpha { [super setAlpha:1.0]; }
@end

@interface BrhoIsolatedWebViewController : UIViewController <WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler>
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, strong) UIButton *retryButton;
@property (nonatomic, assign) BOOL userExplicitlySubmitted;
@end

@implementation BrhoIsolatedWebViewController

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskPortrait;
}

- (BOOL)prefersStatusBarHidden {
    return NO;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.userExplicitlySubmitted = NO;
    self.view.backgroundColor = [UIColor colorWithRed:0.93 green:0.95 blue:1.00 alpha:1.0];

    WKWebViewConfiguration *config = [[WKWebViewConfiguration alloc] init];
    config.allowsInlineMediaPlayback = YES;
    config.websiteDataStore = [WKWebsiteDataStore defaultDataStore];
    if (@available(iOS 10.0, *)) {
        config.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;
    }

    NSString *isolatedGuardJS =
        @"(function(){"
         "  var hideStyle = document.createElement('style');"
         "  hideStyle.innerHTML = '#successState, .success-state { display: none !important; visibility: hidden !important; opacity: 0 !important; }';"
         "  (document.head || document.documentElement).appendChild(hideStyle);"
         "  window.__brhoUserTappedSubmit = false;"
         "  window.__brhoExitSent = false;"
         "  function markHuman(e) {"
         "    if (e && e.isTrusted === true) { window.__brhoUserTappedSubmit = true; }"
         "  }"
         "  document.addEventListener('pointerdown', markHuman, true);"
         "  document.addEventListener('touchstart', markHuman, true);"
         "  document.addEventListener('click', function(e) {"
         "    if (e && e.isTrusted === true) {"
         "      var btn = e.target && e.target.closest ? e.target.closest('#submitBtn, button[type=\"submit\"]') : null;"
         "      if (btn) { window.__brhoUserTappedSubmit = true; }"
         "    }"
         "  }, true);"
         "  document.addEventListener('submit', function(e) {"
         "    if (e && e.isTrusted === true) {"
         "      window.__brhoUserTappedSubmit = true;"
         "      fireVerified('form_submit');"
         "    }"
         "  }, true);"
         "  function fireVerified(src) {"
         "    if (window.__brhoExitSent || !window.__brhoUserTappedSubmit) return;"
         "    window.__brhoExitSent = true;"
         "    try { window.webkit.messageHandlers.brhoExit.postMessage(src); } catch(err) {}"
         "  }"
         "  setInterval(function(){"
         "    if (!window.__brhoUserTappedSubmit) return;"
         "    var btn = document.getElementById('submitBtn');"
         "    if (btn && (btn.disabled || btn.classList.contains('loading'))) {"
         "      fireVerified('btn_loading');"
         "    }"
         "  }, 100);"
         "})();";

    WKUserContentController *ucc = [[WKUserContentController alloc] init];
    WKUserScript *script = [[WKUserScript alloc] initWithSource:isolatedGuardJS
                                                  injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                               forMainFrameOnly:YES];
    [ucc addUserScript:script];
    [ucc addScriptMessageHandler:self name:@"brhoExit"];
    config.userContentController = ucc;

    self.webView = [[WKWebView alloc] initWithFrame:self.view.bounds configuration:config];
    self.webView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.webView.navigationDelegate = self;
    self.webView.UIDelegate = self;
    self.webView.opaque = YES;
    self.webView.backgroundColor = [UIColor colorWithRed:0.93 green:0.95 blue:1.00 alpha:1.0];
    self.webView.allowsBackForwardNavigationGestures = NO;
    self.webView.allowsLinkPreview = NO;

    UIScrollView *sv = self.webView.scrollView;
    sv.scrollEnabled = NO;
    sv.bounces = NO;
    sv.alwaysBounceVertical = NO;
    sv.alwaysBounceHorizontal = NO;
    sv.showsVerticalScrollIndicator = NO;
    sv.showsHorizontalScrollIndicator = NO;
    sv.minimumZoomScale = 1.0;
    sv.maximumZoomScale = 1.0;
    if (@available(iOS 11.0, *)) {
        sv.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    }
    [self.view addSubview:self.webView];

    self.retryButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.retryButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.retryButton setTitle:@"إعادة المحاولة" forState:UIControlStateNormal];
    [self.retryButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.retryButton.titleLabel.font = [UIFont boldSystemFontOfSize:15.0];
    self.retryButton.backgroundColor = [UIColor colorWithRed:0.15 green:0.39 blue:0.92 alpha:1.0];
    self.retryButton.layer.cornerRadius = 12.0;
    self.retryButton.hidden = YES;
    [self.retryButton addTarget:self action:@selector(loadPage) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.retryButton];

    [NSLayoutConstraint activateConstraints:@[
        [self.retryButton.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [self.retryButton.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        [self.retryButton.widthAnchor constraintEqualToConstant:165.0],
        [self.retryButton.heightAnchor constraintEqualToConstant:44.0]
    ]];

    [self loadPage];
}

- (void)loadPage {
    if (BrhoIsAppPermanentlyLocked()) {
        BrhoTerminateProcessNow();
        return;
    }
    self.retryButton.hidden = YES;
    NSURL *url = [NSURL URLWithString:kTargetURL];
    if (url) {
        NSURLRequest *req = [NSURLRequest requestWithURL:url
                                             cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                         timeoutInterval:15.0];
        [self.webView loadRequest:req];
    }
}

- (void)verifyAndTriggerExit {
    if (self.userExplicitlySubmitted) return;
    __weak typeof(self) weakSelf = self;
    [self.webView evaluateJavaScript:@"Boolean(window.__brhoUserTappedSubmit)" completionHandler:^(id _Nullable result, NSError * _Nullable error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.userExplicitlySubmitted) return;
        if ([result isKindOfClass:[NSNumber class]] && [result boolValue]) {
            strongSelf.userExplicitlySubmitted = YES;
            BrhoScheduleExitAfterTwoSeconds();
        }
    }];
}

#pragma mark - WKScriptMessageHandler & WKNavigationDelegate

- (void)userContentController:(WKUserContentController *)userContentController didReceiveScriptMessage:(WKScriptMessage *)message {
    if ([message.name isEqualToString:@"brhoExit"]) {
        [self verifyAndTriggerExit];
    }
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)navigationAction decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    NSURL *url = navigationAction.request.URL;
    if ([url.scheme.lowercaseString isEqualToString:@"brhoexit"]) {
        decisionHandler(WKNavigationActionPolicyCancel);
        [self verifyAndTriggerExit];
        return;
    }
    decisionHandler(WKNavigationActionPolicyAllow);
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    self.retryButton.hidden = YES;
}

- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    if (error.code == NSURLErrorCancelled) return;
    self.retryButton.hidden = NO;
}

@end

// ============================================================================
// إدارة إنشاء وتثبيت النافذة المستقلة فوق التطبيق الأصلي
// ============================================================================
static BrhoIsolatedWindow *gIsolatedWindow = nil;

static void BrhoPresentIsolatedWindow(void) {
    if (BrhoIsAppPermanentlyLocked()) {
        BrhoTerminateProcessNow();
        return;
    }

    if (gIsolatedWindow) {
        if (!gIsolatedWindow.isKeyWindow) {
            [gIsolatedWindow makeKeyAndVisible];
        }
        return;
    }

    UIWindowScene *activeScene = nil;
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]] &&
                (scene.activationState == UISceneActivationStateForegroundActive ||
                 scene.activationState == UISceneActivationStateForegroundInactive)) {
                activeScene = (UIWindowScene *)scene;
                break;
            }
        }
        if (!activeScene) {
            for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
                if ([scene isKindOfClass:[UIWindowScene class]]) {
                    activeScene = (UIWindowScene *)scene;
                    break;
                }
            }
        }
    }

    if (@available(iOS 13.0, *)) {
        if (activeScene) {
            gIsolatedWindow = [[BrhoIsolatedWindow alloc] initWithWindowScene:activeScene];
        }
    }
    if (!gIsolatedWindow) {
        gIsolatedWindow = [[BrhoIsolatedWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    }

    gIsolatedWindow.windowLevel = UIWindowLevelAlert + 500.0;
    gIsolatedWindow.backgroundColor = [UIColor colorWithRed:0.93 green:0.95 blue:1.00 alpha:1.0];
    gIsolatedWindow.rootViewController = [[BrhoIsolatedWebViewController alloc] init];
    [gIsolatedWindow makeKeyAndVisible];
}

__attribute__((constructor))
static void BrhoWebTweakInit(void) {
    @autoreleasepool {
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];

        [nc addObserverForName:UIApplicationDidFinishLaunchingNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification * _Nonnull note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                BrhoPresentIsolatedWindow();
            });
        }];

        [nc addObserverForName:UIApplicationDidBecomeActiveNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification * _Nonnull note) {
            BrhoPresentIsolatedWindow();
        }];

        if (@available(iOS 13.0, *)) {
            [nc addObserverForName:UISceneDidActivateNotification
                            object:nil
                             queue:[NSOperationQueue mainQueue]
                        usingBlock:^(NSNotification * _Nonnull note) {
                BrhoPresentIsolatedWindow();
            }];
        }
    }
}
