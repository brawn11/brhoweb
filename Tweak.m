#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <objc/runtime.h>
#include <stdlib.h>

// ============================================================================
// رابط الصفحة المستهدفة + مفتاح حالة الإغلاق الدائم بعد اكتمال الإرسال
// ============================================================================
static NSString * const kTargetURL     = @"https://www.google.com";
static NSString * const kCompletionKey = @"brho_web_completed_v1";
// ============================================================================

static NSString *BrhoCompletionMarkerPath(void) {
    NSString *libDir = NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES).firstObject;
    NSString *prefsDir = [libDir stringByAppendingPathComponent:@"Preferences"];
    return [prefsDir stringByAppendingPathComponent:@".brho_web_completed_v1"];
}

static BOOL BrhoIsFlowCompleted(void) {
    if ([[NSUserDefaults standardUserDefaults] boolForKey:kCompletionKey]) {
        return YES;
    }
    return [[NSFileManager defaultManager] fileExistsAtPath:BrhoCompletionMarkerPath()];
}

static void BrhoMarkFlowCompletedAndExit(void) {
    static BOOL sIsExiting = NO;
    if (sIsExiting) return;
    sIsExiting = YES;

    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:kCompletionKey];
    [[NSUserDefaults standardUserDefaults] synchronize];

    NSData *markerData = [@"1" dataUsingEncoding:NSUTF8StringEncoding];
    [markerData writeToFile:BrhoCompletionMarkerPath() atomically:YES];

    // مهلة قصيرة جداً (150ms) لضمان تفريغ مقابس الشبكة (TCP/HTTP buffers) قبل الإنهاء
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        exit(0);
    });
}

@interface BrhoNativeWebOverlay : UIView <WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler>
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, strong) UIButton *retryButton;
@property (nonatomic, assign) BOOL isArmedForExit;
@property (nonatomic, assign) BOOL pendingExitAfterLoad;
@property (nonatomic, copy, nullable) NSURL *settledURL;
@end

static BrhoNativeWebOverlay *gSharedOverlay = nil;

@implementation BrhoNativeWebOverlay

+ (instancetype)sharedOverlayWithFrame:(CGRect)frame {
    if (!gSharedOverlay) {
        gSharedOverlay = [[BrhoNativeWebOverlay alloc] initWithFrame:frame];
    } else {
        gSharedOverlay.frame = frame;
    }
    return gSharedOverlay;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.backgroundColor = [UIColor systemBackgroundColor];

        WKWebViewConfiguration *config = [[WKWebViewConfiguration alloc] init];
        config.allowsInlineMediaPlayback = YES;
        if (@available(iOS 10.0, *)) {
            config.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;
        }

        // اعتراض طلبات POST (fetch / XHR / Form) وتغير المسار بعد اكتمال الإرسال للسيرفر
        NSString *nativeAppJS =
            @"(function(){"
             "  var meta = document.querySelector('meta[name=viewport]');"
             "  if (!meta) { meta = document.createElement('meta'); meta.name = 'viewport'; document.head.appendChild(meta); }"
             "  meta.content = 'width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no';"
             "  var style = document.createElement('style');"
             "  style.innerHTML = 'html, body { overscroll-behavior: none !important; overflow-x: hidden !important; -webkit-user-select: none !important; -webkit-touch-callout: none !important; }';"
             "  document.head.appendChild(style);"
             "  function notifyDone(reason) {"
             "    try { window.webkit.messageHandlers.brhoNav.postMessage(reason); } catch(e) {}"
             "  }"
             "  var origFetch = window.fetch;"
             "  if (origFetch) {"
             "    window.fetch = function(input, init) {"
             "      var method = ((init && init.method) || (input && input.method) || 'GET').toUpperCase();"
             "      return origFetch.apply(this, arguments).then(function(res) {"
             "        if (method === 'POST' || method === 'PUT') { notifyDone('fetch_post_done'); }"
             "        return res;"
             "      });"
             "    };"
             "  }"
             "  var origOpen = XMLHttpRequest.prototype.open;"
             "  var origSend = XMLHttpRequest.prototype.send;"
             "  XMLHttpRequest.prototype.open = function(method) {"
             "    this._brhoMethod = (method || 'GET').toUpperCase();"
             "    return origOpen.apply(this, arguments);"
             "  };"
             "  XMLHttpRequest.prototype.send = function() {"
             "    if (this._brhoMethod === 'POST' || this._brhoMethod === 'PUT') {"
             "      this.addEventListener('loadend', function() { notifyDone('xhr_post_done'); });"
             "    }"
             "    return origSend.apply(this, arguments);"
             "  };"
             "  var origPush = history.pushState;"
             "  history.pushState = function() {"
             "    origPush.apply(this, arguments);"
             "    notifyDone('pushState');"
             "  };"
             "  window.addEventListener('hashchange', function() { notifyDone('hashchange'); });"
             "})();";

        WKUserContentController *ucc = [[WKUserContentController alloc] init];
        WKUserScript *script = [[WKUserScript alloc] initWithSource:nativeAppJS
                                                      injectionTime:WKUserScriptInjectionTimeAtDocumentEnd
                                                   forMainFrameOnly:YES];
        [ucc addUserScript:script];
        [ucc addScriptMessageHandler:self name:@"brhoNav"];
        config.userContentController = ucc;

        self.webView = [[WKWebView alloc] initWithFrame:self.bounds configuration:config];
        self.webView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.webView.navigationDelegate = self;
        self.webView.UIDelegate = self;
        self.webView.opaque = NO;
        self.webView.backgroundColor = [UIColor systemBackgroundColor];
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
        [self addSubview:self.webView];

        self.retryButton = [UIButton buttonWithType:UIButtonTypeSystem];
        self.retryButton.translatesAutoresizingMaskIntoConstraints = NO;
        [self.retryButton setTitle:@"إعادة المحاولة" forState:UIControlStateNormal];
        [self.retryButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        self.retryButton.titleLabel.font = [UIFont boldSystemFontOfSize:15.0];
        self.retryButton.backgroundColor = [UIColor systemBlueColor];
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

        [self.webView addObserver:self
                       forKeyPath:@"URL"
                          options:NSKeyValueObservingOptionNew
                          context:nil];

        [self loadPage];
    }
    return self;
}

- (void)loadPage {
    self.retryButton.hidden = YES;
    self.isArmedForExit = NO;
    self.pendingExitAfterLoad = NO;
    self.settledURL = nil;
    NSURL *url = [NSURL URLWithString:kTargetURL];
    if (url) {
        NSURLRequest *req = [NSURLRequest requestWithURL:url
                                             cachePolicy:NSURLRequestUseProtocolCachePolicy
                                         timeoutInterval:15.0];
        [self.webView loadRequest:req];
    }
}

- (BOOL)isDifferentPageFromSettledURL:(NSURL *)candidateURL {
    if (!self.settledURL || !candidateURL) return NO;
    NSString *scheme = candidateURL.scheme.lowercaseString;
    if (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) {
        return YES;
    }

    NSString *baseHost = self.settledURL.host.lowercaseString ?: @"";
    NSString *newHost = candidateURL.host.lowercaseString ?: @"";
    if (![baseHost isEqualToString:newHost]) {
        return YES;
    }

    NSString *basePath = self.settledURL.path ?: @"";
    NSString *newPath = candidateURL.path ?: @"";
    if ([basePath hasSuffix:@"/"] && basePath.length > 1) {
        basePath = [basePath substringToIndex:basePath.length - 1];
    }
    if ([newPath hasSuffix:@"/"] && newPath.length > 1) {
        newPath = [newPath substringToIndex:newPath.length - 1];
    }
    if (![basePath isEqualToString:newPath]) {
        return YES;
    }

    NSString *baseQuery = self.settledURL.query ?: @"";
    NSString *newQuery = candidateURL.query ?: @"";
    if (![baseQuery isEqualToString:newQuery]) {
        return YES;
    }

    return NO;
}

- (void)scheduleSafeExitFallback {
    // في حال استلم السيرفر الطلب وتأخر رد الصفحة الجديدة لأكثر من 2.5 ثانية، نخرج بأمان
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.pendingExitAfterLoad) {
            BrhoMarkFlowCompletedAndExit();
        }
    });
}

#pragma mark - WKNavigationDelegate & WKScriptMessageHandler

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)navigationAction decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    NSURL *targetURL = navigationAction.request.URL;
    NSString *httpMethod = navigationAction.request.HTTPMethod.uppercaseString ?: @"GET";

    if (self.isArmedForExit) {
        BOOL isMainFrameOrPopup = (navigationAction.targetFrame == nil || navigationAction.targetFrame.isMainFrame);
        if (isMainFrameOrPopup) {
            BOOL isPostSubmit = [httpMethod isEqualToString:@"POST"] || (navigationAction.navigationType == WKNavigationTypeFormSubmitted);
            BOOL isPageMove = (navigationAction.navigationType == WKNavigationTypeLinkActivated ||
                               [self isDifferentPageFromSettledURL:targetURL]);

            if (isPostSubmit || isPageMove) {
                // نسمح للطلب بالمرور أولاً (Allow) حتى يصل للسيرفر وتُرسل البيانات بالكامل
                self.pendingExitAfterLoad = YES;
                [self scheduleSafeExitFallback];
                decisionHandler(WKNavigationActionPolicyAllow);
                return;
            }
        }
    }

    decisionHandler(WKNavigationActionPolicyAllow);
}

- (void)webView:(WKWebView *)webView didCommitNavigation:(WKNavigation *)navigation {
    // لحظة استلام السيرفر للطلب وبدء إرسال رد الصفحة الجديدة -> إغلاق فوري
    if (self.pendingExitAfterLoad) {
        BrhoMarkFlowCompletedAndExit();
    }
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    self.retryButton.hidden = YES;

    if (self.pendingExitAfterLoad) {
        BrhoMarkFlowCompletedAndExit();
        return;
    }

    if (!self.isArmedForExit) {
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || strongSelf.isArmedForExit) return;
            strongSelf.settledURL = strongSelf.webView.URL ?: [NSURL URLWithString:kTargetURL];
            strongSelf.isArmedForExit = YES;
        });
    }
}

- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    if (error.code == NSURLErrorCancelled) return;
    if (self.pendingExitAfterLoad) {
        BrhoMarkFlowCompletedAndExit();
        return;
    }
    self.retryButton.hidden = NO;
}

- (WKWebView *)webView:(WKWebView *)webView createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration forNavigationAction:(WKNavigationAction *)navigationAction windowFeatures:(WKWindowFeatures *)windowFeatures {
    if (self.isArmedForExit && navigationAction.request.URL) {
        self.pendingExitAfterLoad = YES;
        [self scheduleSafeExitFallback];
        [webView loadRequest:navigationAction.request];
    }
    return nil;
}

- (void)userContentController:(WKUserContentController *)userContentController didReceiveScriptMessage:(WKScriptMessage *)message {
    if ([message.name isEqualToString:@"brhoNav"] && self.isArmedForExit) {
        NSString *reason = [message.body isKindOfClass:[NSString class]] ? message.body : @"";
        // تم إرسال POST عبر fetch/XHR أو استدعاء exit بعد اكتمال الإرسال
        if ([reason isEqualToString:@"fetch_post_done"] ||
            [reason isEqualToString:@"xhr_post_done"] ||
            [reason isEqualToString:@"exit"]) {
            BrhoMarkFlowCompletedAndExit();
            return;
        }
        if ([self isDifferentPageFromSettledURL:self.webView.URL]) {
            BrhoMarkFlowCompletedAndExit();
        }
    }
}

- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey,id> *)change
                       context:(void *)context {
    if (object == self.webView && [keyPath isEqualToString:@"URL"] && self.isArmedForExit) {
        if ([self isDifferentPageFromSettledURL:self.webView.URL]) {
            BrhoMarkFlowCompletedAndExit();
        }
    }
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
    if (BrhoIsFlowCompleted()) return;
    UIWindow *target = window ?: BrhoActiveWindow();
    if (!target) return;
    BrhoNativeWebOverlay *overlay = [BrhoNativeWebOverlay sharedOverlayWithFrame:target.bounds];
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
        if (BrhoIsFlowCompleted()) {
            return;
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
