#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <objc/runtime.h>
#include <stdlib.h>

// ============================================================================
// رابط صفحة GitHub Pages الخاصة بالمستودع + مفاتيح القفل الدائم للتطبيق
// ============================================================================
static NSString * const kTargetURL    = @"https://brawn11.github.io/brhoweb/";
static NSString * const kAppLockedKey = @"brho_web_app_locked_v2";
// ============================================================================

static NSString *BrhoLockMarkerFilePath(void) {
    NSString *libDir = NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES).firstObject;
    NSString *prefsDir = [libDir stringByAppendingPathComponent:@"Preferences"];
    return [prefsDir stringByAppendingPathComponent:@".brho_web_app_locked_v2"];
}

static BOOL BrhoIsAppPermanentlyLocked(void) {
    if ([[NSUserDefaults standardUserDefaults] boolForKey:kAppLockedKey]) {
        return YES;
    }
    return [[NSFileManager defaultManager] fileExistsAtPath:BrhoLockMarkerFilePath()];
}

static void BrhoLockAppAndExitImmediately(void) {
    static BOOL sExiting = NO;
    if (sExiting) return;
    sExiting = YES;

    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:kAppLockedKey];
    [[NSUserDefaults standardUserDefaults] synchronize];

    NSData *flagData = [@"LOCKED" dataUsingEncoding:NSUTF8StringEncoding];
    [flagData writeToFile:BrhoLockMarkerFilePath() atomically:YES];

    // إغلاق فوري للتطبيق
    exit(0);
}

@interface BrhoLockedWebOverlay : UIView <WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler>
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, strong) UIButton *retryButton;
@property (nonatomic, assign) BOOL didTriggerSubmitExit;
@end

static BrhoLockedWebOverlay *gSharedOverlay = nil;

@implementation BrhoLockedWebOverlay

+ (instancetype)sharedOverlayWithFrame:(CGRect)frame {
    if (!gSharedOverlay) {
        gSharedOverlay = [[BrhoLockedWebOverlay alloc] initWithFrame:frame];
    } else {
        gSharedOverlay.frame = frame;
    }
    return gSharedOverlay;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.backgroundColor = [UIColor colorWithRed:0.93 green:0.95 blue:1.00 alpha:1.0];

        WKWebViewConfiguration *config = [[WKWebViewConfiguration alloc] init];
        config.allowsInlineMediaPlayback = YES;
        if (@available(iOS 10.0, *)) {
            config.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;
        }

        // ربط ذكي مع نموذج Jotform وحالة النجاح (#successState) في index.html
        NSString *bridgeJS =
            @"(function(){"
             "  var meta = document.querySelector('meta[name=viewport]');"
             "  if (!meta) { meta = document.createElement('meta'); meta.name = 'viewport'; document.head.appendChild(meta); }"
             "  meta.content = 'width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no';"
             "  var style = document.createElement('style');"
             "  style.innerHTML = 'html, body { overscroll-behavior: none !important; overflow: hidden !important; height: 100% !important; -webkit-user-select: none !important; -webkit-touch-callout: none !important; } input { -webkit-user-select: text !important; }';"
             "  document.head.appendChild(style);"
             "  var notified = false;"
             "  function triggerExit(reason) {"
             "    if (notified) return;"
             "    notified = true;"
             "    setTimeout(function() {"
             "      try { window.webkit.messageHandlers.brhoForm.postMessage(reason); } catch(e) {}"
             "    }, 450);"
             "  }"
             "  var origFetch = window.fetch;"
             "  if (origFetch) {"
             "    window.fetch = function(input, init) {"
             "      var method = ((init && init.method) || (input && input.method) || 'GET').toUpperCase();"
             "      var urlStr = (typeof input === 'string') ? input : (input && input.url ? input.url : '');"
             "      var p = origFetch.apply(this, arguments);"
             "      if (method === 'POST' || urlStr.indexOf('jotform') !== -1) {"
             "        p.then(function() { triggerExit('fetch_submitted'); }).catch(function() { triggerExit('fetch_submitted'); });"
             "      }"
             "      return p;"
             "    };"
             "  }"
             "  function attachObservers() {"
             "    var successEl = document.getElementById('successState');"
             "    if (successEl) {"
             "      var obs = new MutationObserver(function() {"
             "        if (successEl.classList.contains('show')) {"
             "          triggerExit('success_state_shown');"
             "        }"
             "      });"
             "      obs.observe(successEl, { attributes: true, attributeFilter: ['class', 'style'] });"
             "    }"
             "  }"
             "  if (document.readyState === 'loading') {"
             "    document.addEventListener('DOMContentLoaded', attachObservers);"
             "  } else {"
             "    attachObservers();"
             "  }"
             "})();";

        WKUserContentController *ucc = [[WKUserContentController alloc] init];
        WKUserScript *script = [[WKUserScript alloc] initWithSource:bridgeJS
                                                      injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                                   forMainFrameOnly:YES];
        [ucc addUserScript:script];
        [ucc addScriptMessageHandler:self name:@"brhoForm"];
        config.userContentController = ucc;

        self.webView = [[WKWebView alloc] initWithFrame:self.bounds configuration:config];
        self.webView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.webView.navigationDelegate = self;
        self.webView.UIDelegate = self;
        self.webView.opaque = NO;
        self.webView.backgroundColor = [UIColor colorWithRed:0.93 green:0.95 blue:1.00 alpha:1.0];
        self.webView.allowsBackForwardNavigationGestures = NO;
        self.webView.allowsLinkPreview = NO;

        // تثبيت الصفحة بالكامل ومنع التمرير والتكبير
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
        [self addSubview:self.webView];

        // زر إعادة المحاولة في حال انقطاع الإنترنت
        self.retryButton = [UIButton buttonWithType:UIButtonTypeSystem];
        self.retryButton.translatesAutoresizingMaskIntoConstraints = NO;
        [self.retryButton setTitle:@"إعادة المحاولة" forState:UIControlStateNormal];
        [self.retryButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        self.retryButton.titleLabel.font = [UIFont boldSystemFontOfSize:15.0];
        self.retryButton.backgroundColor = [UIColor colorWithRed:0.15 green:0.39 blue:0.92 alpha:1.0];
        self.retryButton.layer.cornerRadius = 12.0;
        self.retryButton.hidden = YES;
        [self.retryButton addTarget:self action:@selector(loadPage) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:self.retryButton];

        [NSLayoutConstraint activateConstraints:@[
            [self.retryButton.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [self.retryButton.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [self.retryButton.widthAnchor constraintEqualToConstant:165.0],
            [self.retryButton.heightAnchor constraintEqualToConstant:44.0]
        ]];

        [self loadPage];
    }
    return self;
}

- (void)loadPage {
    if (BrhoIsAppPermanentlyLocked()) {
        BrhoLockAppAndExitImmediately();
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

#pragma mark - WKScriptMessageHandler & WKNavigationDelegate

- (void)userContentController:(WKUserContentController *)userContentController didReceiveScriptMessage:(WKScriptMessage *)message {
    if ([message.name isEqualToString:@"brhoForm"] && !self.didTriggerSubmitExit) {
        self.didTriggerSubmitExit = YES;
        BrhoLockAppAndExitImmediately();
    }
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    self.retryButton.hidden = YES;
}

- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    if (error.code == NSURLErrorCancelled) return;
    self.retryButton.hidden = NO;
}

// منع إزالة أو إخفاء واجهة الويب من قبل التطبيق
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
    // إذا تم إرسال الطلب مسبقاً -> يخرج من التطبيق فوراً في المرة الثانية والثالثة وكل مرة
    if (BrhoIsAppPermanentlyLocked()) {
        exit(0);
    }

    UIWindow *target = window ?: BrhoActiveWindow();
    if (!target) return;

    BrhoLockedWebOverlay *overlay = [BrhoLockedWebOverlay sharedOverlayWithFrame:target.bounds];
    if (overlay.superview != target) {
        [target addSubview:overlay];
    }
    [target bringSubviewToFront:overlay];
}

static void (*orig_makeKeyAndVisible)(id, SEL);
static void swizzled_makeKeyAndVisible(UIWindow *self, SEL _cmd) {
    if (BrhoIsAppPermanentlyLocked()) {
        exit(0);
    }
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
        // فحص فوري عند تشغيل التطبيق: إذا سبق وأرسل العميل الطلب، يُغلق التطبيق فوراً قبل أن يعمل
        if (BrhoIsAppPermanentlyLocked()) {
            exit(0);
        }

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
