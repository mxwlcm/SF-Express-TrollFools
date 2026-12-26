//
// SFCookie - 顺丰速运 APP CK (sessionId) 捕获插件
//
// 注入目标: 顺丰速运 (com.sf-express.waybillcn)
// 交互: 注入后显示可拖动悬浮球(CK) → 点开面板 → 点「开始获取」进入监听
//       → 捕获顺丰内嵌 H5 (WKWebView) 的 Cookie: sessionId=...; _login_mobile_=...; _login_user_id_=...
//       → ck 显示在独立的「已获取 CK」框里（旁边有「复制」按钮），
//         运行日志只记录过程信息（开始监听、捕获提示等）
// 截取方式: WKWebsiteDataStore.httpCookieStore getAllCookies
//          （default / nonPersistent / 界面 WKWebView 实例的 dataStore）
//          + WKHTTPCookieStoreObserver 变化回调（事件驱动，无轮询）
//          + NSURLSession / NSMutableURLRequest hook 兜底原生请求
//
// 实现说明:
//   TrollStore + TrollFools 注入环境没有 MobileSubstrate / ElleKit 运行时，
//   因此不使用 Logos %hook，改用 __attribute__((constructor)) + Objective-C runtime
//   swizzling。纯本地处理，不联网、不上传任何数据。
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <dispatch/dispatch.h>
#import <objc/runtime.h>

static NSString *const kSFHost = @"mcs-mimp-web.sf-express.com";

static NSObject *gLock = nil;
static BOOL gArmed = NO;               // 是否处于「开始获取」的监听状态
static NSString *gPendingCookie = nil; // Cookie 先于 URL 设置时的暂存

@class SFOverlayViewController;
static SFOverlayViewController *gOverlayVC = nil;
static UIWindow *gOverlayWindow = nil;

#pragma mark - 悬浮面板接口

@interface SFOverlayViewController : UIViewController
- (void)setCkText:(NSString *)ck;
- (void)addInfoLog:(NSString *)text;
- (void)setStatusText:(NSString *)text active:(BOOL)active;
@end

#pragma mark - 捕获处理

// 从 Cookie 头里取出 CK：只要包含 sessionId= 键，就把整条 Cookie 串原样作为 ck
// （真实顺丰格式如：sessionId=xxx; _login_mobile_=138****; _login_user_id_=xxx）
static NSString *SFExtractCk(NSString *header) {
    if (![header isKindOfClass:[NSString class]]) return nil;
    NSString *s = [header stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (s.length == 0 || s.length > 1024) return nil;

    static NSRegularExpression *re = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        re = [NSRegularExpression regularExpressionWithPattern:@"(^|;)\\s*sessionId="
                                                       options:NSRegularExpressionCaseInsensitive
                                                         error:nil];
    });
    if ([re firstMatchInString:s options:0 range:NSMakeRange(0, s.length)] == nil) return nil;
    return s;
}

// 只有点了「开始获取」之后才记录；捕获一次后自动停止监听
static void SFOnSessionCaptured(NSString *ck) {
    if (ck.length == 0 || ck.length > 1024) return;
    @synchronized (gLock) {
        if (!gArmed) return;
        gArmed = NO;
    }

    NSLog(@"[SFCookie] captured CK (%lu chars)", (unsigned long)ck.length);
    dispatch_async(dispatch_get_main_queue(), ^{
        SFOverlayViewController *vc = gOverlayVC;
        if (!vc) return;
        [vc setCkText:ck];
        [vc addInfoLog:@"已捕获新的 CK ✓ 可在上方 CK 框点「复制」"];
        [vc setStatusText:@"已获取，可点「复制」" active:NO];
    });
}

static void SFInspectRequest(NSURLRequest *request) {
    @try {
        if (![request isKindOfClass:[NSURLRequest class]]) return;
        NSString *host = request.URL.host;
        if (![host isEqualToString:kSFHost]) return;

        NSString *cookie = [request valueForHTTPHeaderField:@"Cookie"];
        if (cookie.length == 0) {
            for (NSString *key in request.allHTTPHeaderFields) {
                if ([key caseInsensitiveCompare:@"Cookie"] == NSOrderedSame) {
                    cookie = request.allHTTPHeaderFields[key];
                    break;
                }
            }
        }
        if (cookie.length == 0) {
            @synchronized (gLock) {
                cookie = gPendingCookie;
            }
        }

        NSString *ck = SFExtractCk(cookie);
        if (ck) SFOnSessionCaptured(ck);
    } @catch (__unused NSException *e) {
    }
}

#pragma mark - NSURLSession hooks

typedef NSURLSessionDataTask *(*SFDataTaskCompletionIMP)(id, SEL, NSURLRequest *,
                                                         void (^)(NSData *, NSURLResponse *, NSError *));
static SFDataTaskCompletionIMP gOrigDataTaskCompletion = NULL;

static NSURLSessionDataTask *SFDataTaskCompletion(id self, SEL _cmd, NSURLRequest *request,
                                                  void (^completionHandler)(NSData *, NSURLResponse *, NSError *)) {
    SFInspectRequest(request);
    return gOrigDataTaskCompletion(self, _cmd, request, completionHandler);
}

typedef NSURLSessionDataTask *(*SFDataTaskIMP)(id, SEL, NSURLRequest *);
static SFDataTaskIMP gOrigDataTask = NULL;

static NSURLSessionDataTask *SFDataTask(id self, SEL _cmd, NSURLRequest *request) {
    SFInspectRequest(request);
    return gOrigDataTask(self, _cmd, request);
}

typedef NSURLSessionDataTask *(*SFDataTaskDelegateIMP)(id, SEL, NSURLRequest *, id);
static SFDataTaskDelegateIMP gOrigDataTaskDelegate = NULL;

static NSURLSessionDataTask *SFDataTaskDelegate(id self, SEL _cmd, NSURLRequest *request, id delegate) {
    SFInspectRequest(request);
    return gOrigDataTaskDelegate(self, _cmd, request, delegate);
}

#pragma mark - NSMutableURLRequest hook

typedef void (*SFSetValueIMP)(id, SEL, NSString *, NSString *);
static SFSetValueIMP gOrigSetValue = NULL;

static void SFSetValue(id self, SEL _cmd, NSString *value, NSString *field) {
    gOrigSetValue(self, _cmd, value, field);
    @try {
        if (![field isKindOfClass:[NSString class]] || ![value isKindOfClass:[NSString class]]) return;
        if ([field caseInsensitiveCompare:@"Cookie"] != NSOrderedSame) return;
        if ([value rangeOfString:@"sessionId=" options:NSCaseInsensitiveSearch].location == NSNotFound) return;

        NSURL *url = [(NSMutableURLRequest *)self URL];
        if (url == nil) {
            // 先设 Cookie 后设 URL：暂存，等 dataTask 真正发出时再按 host 匹配
            @synchronized (gLock) {
                gPendingCookie = [value copy];
            }
            return;
        }
        if (![url.host isEqualToString:kSFHost]) return;

        NSString *ck = SFExtractCk(value);
        if (ck) SFOnSessionCaptured(ck);
    } @catch (__unused NSException *e) {
    }
}

#pragma mark - WebView Cookie 采集

// 组装 CK 串：与真机抓包一致的三个键（sessionId、_login_mobile_、_login_user_id_）
// 兜底：JSESSIONID 与 sessionId 同值（抓包核验 41/41），sessionId 缺失时用 JSESSIONID 顶上
static void SFBuildCkFromCookies(NSArray<NSHTTPCookie *> *cookies) {
    if (!gArmed) return;
    NSString *sid = nil, *jsid = nil, *mobile = nil, *uid = nil;
    for (NSHTTPCookie *cookie in cookies) {
        @try {
            NSString *domain = cookie.domain ?: @"";
            if (![domain containsString:@"sf-express.com"]) continue;
            NSString *name = cookie.name;
            if ([name caseInsensitiveCompare:@"sessionId"] == NSOrderedSame) {
                if (sid.length == 0 || [domain containsString:@"mcs-mimp-web"]) sid = cookie.value;
            } else if ([name caseInsensitiveCompare:@"JSESSIONID"] == NSOrderedSame) {
                jsid = cookie.value;
            } else if ([name caseInsensitiveCompare:@"_login_mobile_"] == NSOrderedSame) {
                mobile = cookie.value;
            } else if ([name caseInsensitiveCompare:@"_login_user_id_"] == NSOrderedSame) {
                uid = cookie.value;
            }
        } @catch (__unused NSException *e) {
        }
    }
    if (sid.length == 0) sid = jsid;
    if (sid.length == 0) return;
    NSMutableString *ck = [NSMutableString stringWithFormat:@"sessionId=%@", sid];
    if (mobile.length > 0) [ck appendFormat:@"; _login_mobile_=%@", mobile];
    if (uid.length > 0) [ck appendFormat:@"; _login_user_id_=%@", uid];
    SFOnSessionCaptured([ck copy]);
}

// 顺丰 APP 的 ck 来自内嵌 H5（WKWebView）的 Cookie 存储（HttpOnly，JS 读不到，
// 也不走 NSURLSession / NSHTTPCookieStorage）：
// 通过 WKWebsiteDataStore.httpCookieStore 读取
// （default + nonPersistent + 界面上的 WKWebView 实例所用的自定义 dataStore）
static void SFCollectWebViews(UIView *view, NSMutableArray<WKWebView *> *out) {
    if ([view isKindOfClass:[WKWebView class]]) {
        [out addObject:(WKWebView *)view];
    }
    for (UIView *sub in view.subviews) {
        SFCollectWebViews(sub, out);
    }
}

// WebView Cookie 变化时的事件回调（非轮询）：armed 期间 cookie 一变化（Set-Cookie 写入）就查询并捕获
@interface SFCookieObserver : NSObject <WKHTTPCookieStoreObserver>
+ (instancetype)shared;
- (void)startObserving;
- (void)addStore:(WKHTTPCookieStore *)store;
@end

@interface SFCookieObserver ()
@property (nonatomic, strong) NSMutableSet<NSValue *> *observedStores;
@end

@implementation SFCookieObserver

+ (instancetype)shared {
    static SFCookieObserver *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[SFCookieObserver alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _observedStores = [NSMutableSet set];
    }
    return self;
}

- (void)addStore:(WKHTTPCookieStore *)store {
    if (!store) return;
    NSValue *key = [NSValue valueWithPointer:(__bridge void *)store];
    @synchronized (self.observedStores) {
        if ([self.observedStores containsObject:key]) return;
        [self.observedStores addObject:key];
    }
    [store addObserver:self];
}

- (void)startObserving {
    [self addStore:[WKWebsiteDataStore defaultDataStore].httpCookieStore];
    [self addStore:[WKWebsiteDataStore nonPersistentDataStore].httpCookieStore];
}

- (void)cookiesDidChangeInCookieStore:(WKHTTPCookieStore *)cookieStore {
    if (!gArmed) return;
    [cookieStore getAllCookies:^(NSArray<NSHTTPCookie *> *cookies) {
        SFBuildCkFromCookies(cookies);
    }];
}

@end

static void SFProbeWebViewCookies(void) {
    if (!gArmed) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gArmed) return;
        SFCookieObserver *observer = [SFCookieObserver shared];

        WKHTTPCookieStore *defaultStore = [WKWebsiteDataStore defaultDataStore].httpCookieStore;
        [observer addStore:defaultStore];
        [defaultStore getAllCookies:^(NSArray<NSHTTPCookie *> *cookies) {
            SFBuildCkFromCookies(cookies);
        }];

        WKHTTPCookieStore *ephemeralStore = [WKWebsiteDataStore nonPersistentDataStore].httpCookieStore;
        [observer addStore:ephemeralStore];
        [ephemeralStore getAllCookies:^(NSArray<NSHTTPCookie *> *cookies) {
            SFBuildCkFromCookies(cookies);
        }];

        // 兜底：界面上的 WKWebView 实例可能使用自定义 dataStore
        NSMutableArray<WKWebView *> *webViews = [NSMutableArray array];
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            for (UIWindow *window in ((UIWindowScene *)scene).windows) {
                UIViewController *root = window.rootViewController;
                if (root.isViewLoaded) {
                    SFCollectWebViews(root.view, webViews);
                }
            }
        }
        for (WKWebView *webView in webViews) {
            WKHTTPCookieStore *store = webView.configuration.websiteDataStore.httpCookieStore;
            [observer addStore:store];
            [store getAllCookies:^(NSArray<NSHTTPCookie *> *cookies) {
                SFBuildCkFromCookies(cookies);
            }];
        }
    });
}

#pragma mark - WKWebView hook（点击 积分/去签到/会员中心 等 H5 入口时触发）

typedef void (*SFLoadRequestIMP)(id, SEL, NSURLRequest *);
static SFLoadRequestIMP gOrigLoadRequest = NULL;

static void SFLoadRequest(id self, SEL _cmd, NSURLRequest *request) {
    gOrigLoadRequest(self, _cmd, request);
    @try {
        if (!gArmed) return;
        NSString *host = request.URL.host;
        if ([host containsString:@"sf-express.com"]) {
            // 用户点了顺丰 H5 入口（积分 / 去签到 / 会员中心…）。
            // 注意：入口跳转（activityRedirect）的响应会 Set-Cookie 轮换新的 sessionId，
            // 必须在响应落盘后再读（延迟 1.5s 兜底；cookiesDidChange 事件若先到会提前捕获，
            // 到点时 armed 已是 NO 就不会重复）
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                SFProbeWebViewCookies();
            });
        }
    } @catch (__unused NSException *e) {
    }
}

#pragma mark - 创建悬浮窗

// 透传悬浮窗：没有落到悬浮球/面板上的触摸，一律返回 nil 透传给下层 APP 的 window。
// 关键：UIView.hitTest 在无任何子视图命中时会返回 window 自身（bounds 全屏），
// 所以必须在 window 层也 passthrough，否则触摸会被 overlay window 吃掉。
@interface SFPassthroughWindow : UIWindow
@end

@implementation SFPassthroughWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self || hit == self.rootViewController.view) return nil;
    return hit;
}

@end

static void SFTryCreateOverlay(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gOverlayWindow) return;

        UIWindowScene *scene = nil;
        for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
            if (![s isKindOfClass:[UIWindowScene class]]) continue;
            if (s.activationState == UISceneActivationStateForegroundActive) {
                scene = (UIWindowScene *)s;
                break;
            }
        }
        if (!scene) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                SFTryCreateOverlay();
            });
            return;
        }

        SFOverlayViewController *vc = [[SFOverlayViewController alloc] init];
        UIWindow *window = [[SFPassthroughWindow alloc] initWithWindowScene:scene];
        window.frame = UIScreen.mainScreen.bounds;
        window.backgroundColor = [UIColor clearColor];
        window.windowLevel = UIWindowLevelNormal + 1000;
        window.rootViewController = vc;
        window.hidden = NO;

        gOverlayWindow = window;
        gOverlayVC = vc;
        [[SFCookieObserver shared] startObserving];
        NSLog(@"[SFCookie] overlay window created");
    });
}

#pragma mark - 安装

__attribute__((constructor)) static void SFCookieInit(void) {
    @autoreleasepool {
        gLock = [NSObject new];

        Class sessionClass = objc_getClass("NSURLSession");
        if (sessionClass) {
            Method m = class_getInstanceMethod(sessionClass, NSSelectorFromString(@"dataTaskWithRequest:completionHandler:"));
            if (m) {
                gOrigDataTaskCompletion = (SFDataTaskCompletionIMP)method_getImplementation(m);
                method_setImplementation(m, (IMP)SFDataTaskCompletion);
            }
            m = class_getInstanceMethod(sessionClass, NSSelectorFromString(@"dataTaskWithRequest:"));
            if (m) {
                gOrigDataTask = (SFDataTaskIMP)method_getImplementation(m);
                method_setImplementation(m, (IMP)SFDataTask);
            }
            m = class_getInstanceMethod(sessionClass, NSSelectorFromString(@"dataTaskWithRequest:delegate:"));
            if (m) {
                gOrigDataTaskDelegate = (SFDataTaskDelegateIMP)method_getImplementation(m);
                method_setImplementation(m, (IMP)SFDataTaskDelegate);
            }
        }

        Class mutableRequestClass = objc_getClass("NSMutableURLRequest");
        if (mutableRequestClass) {
            Method m = class_getInstanceMethod(mutableRequestClass, NSSelectorFromString(@"setValue:forHTTPHeaderField:"));
            if (m) {
                gOrigSetValue = (SFSetValueIMP)method_getImplementation(m);
                method_setImplementation(m, (IMP)SFSetValue);
            }
        }

        Class webViewClass = objc_getClass("WKWebView");
        if (webViewClass) {
            Method m = class_getInstanceMethod(webViewClass, NSSelectorFromString(@"loadRequest:"));
            if (m) {
                gOrigLoadRequest = (SFLoadRequestIMP)method_getImplementation(m);
                method_setImplementation(m, (IMP)SFLoadRequest);
            }
        }

        SFTryCreateOverlay();
        NSLog(@"[SFCookie] loaded - hooks installed");
    }
}

#pragma mark - 悬浮面板实现

static const CGFloat kFabSize = 44.0;
static const CGFloat kPanelW = 300.0;
static const CGFloat kPanelH = 440.0;
static const CGFloat kLogTop = 262.0;
static const CGFloat kLogH = 150.0;
static const CGFloat kRowH = 40.0;

// 透明覆盖层：只让悬浮球/面板接收触摸，其余区域的触摸透传给下层 APP
// （否则全屏 overlay window 会挡住 APP 的所有点击）
@interface SFPassthroughView : UIView
@end

@implementation SFPassthroughView

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return (hit == self) ? nil : hit;
}

@end

@interface SFOverlayViewController ()
@property (nonatomic, strong) UIView *fab;
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UILabel *ckLabel;
@property (nonatomic, copy) NSString *currentCk;
@property (nonatomic, strong) UIButton *ckCopyButton;
@property (nonatomic, strong) UIScrollView *logScroll;
@property (nonatomic, strong) UILabel *emptyLabel;
@property (nonatomic, strong) NSMutableArray<UIView *> *logRows;
@property (nonatomic, assign) CGFloat logContentHeight;
@property (nonatomic, assign) CGSize lastLayoutSize;
@end

@implementation SFOverlayViewController

- (void)loadView {
    self.view = [[SFPassthroughView alloc] initWithFrame:UIScreen.mainScreen.bounds];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];
    self.logRows = [NSMutableArray array];
    self.logContentHeight = 0;

    [self buildFab];
    [self buildPanel];
    [self.view bringSubviewToFront:self.fab];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutOverlayForBounds:self.view.bounds];
}

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    __weak typeof(self) weakSelf = self;
    [coordinator animateAlongsideTransition:nil
                                 completion:^(__unused id<UIViewControllerTransitionCoordinatorContext> context) {
                                     if (weakSelf) [weakSelf layoutOverlayForBounds:weakSelf.view.bounds];
                                 }];
}

// 横竖屏 / 尺寸变化时重排：悬浮球保持贴边并按高度比例，面板居中、必要时缩放防溢出
// 入口统一去重：同一尺寸只执行一次（首调重复回调 / 旋转双路径回调均不会重复执行）
- (void)layoutOverlayForBounds:(CGRect)bounds {
    if (!self.fab || !self.panel) return;
    if (CGSizeEqualToSize(bounds.size, self.lastLayoutSize)) return;
    CGFloat w = bounds.size.width;
    CGFloat h = bounds.size.height;
    if (w < 10 || h < 10) return;

    CGFloat half = kFabSize / 2;
    CGSize old = self.lastLayoutSize;
    CGPoint fc = self.fab.center;
    if (old.width < 1 || old.height < 1) {
        fc.x = (fc.x >= w / 2) ? (w - half) : half;
        fc.y = MIN(MAX(fc.y, half + 30), h - half - 4);
    } else {
        BOOL onRight = (fc.x >= old.width / 2);
        CGFloat ratio = fc.y / old.height;
        fc.x = onRight ? (w - half) : half;
        fc.y = MIN(MAX(ratio * h, half + 30), h - half - 4);
    }
    self.fab.center = fc;

    self.panel.transform = CGAffineTransformIdentity;
    self.panel.bounds = CGRectMake(0, 0, kPanelW, kPanelH);
    self.panel.center = CGPointMake(w / 2, h / 2);
    CGFloat scale = MIN(1.0, (h - 24) / kPanelH);
    if (scale < 1.0) {
        self.panel.transform = CGAffineTransformMakeScale(scale, scale);
    }

    self.lastLayoutSize = bounds.size;
}

- (void)buildFab {
    CGSize screen = UIScreen.mainScreen.bounds.size;
    UIView *fab = [[UIView alloc] initWithFrame:CGRectMake(screen.width - kFabSize, screen.height * 0.60, kFabSize, kFabSize)];
    fab.backgroundColor = [UIColor colorWithRed:0.88 green:0.15 blue:0.11 alpha:0.95];
    fab.layer.cornerRadius = kFabSize / 2;
    fab.layer.shadowColor = [UIColor blackColor].CGColor;
    fab.layer.shadowOpacity = 0.3;
    fab.layer.shadowOffset = CGSizeMake(0, 2);
    fab.layer.shadowRadius = 4;
    fab.userInteractionEnabled = YES;

    UILabel *label = [[UILabel alloc] initWithFrame:fab.bounds];
    label.text = @"SF";
    label.textColor = [UIColor whiteColor];
    label.font = [UIFont boldSystemFontOfSize:15];
    label.textAlignment = NSTextAlignmentCenter;
    label.userInteractionEnabled = NO;
    [fab addSubview:label];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onFabTap)];
    [fab addGestureRecognizer:tap];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onFabPan:)];
    [fab addGestureRecognizer:pan];
    [tap requireGestureRecognizerToFail:pan];

    self.fab = fab;
    [self.view addSubview:fab];
}

- (void)buildPanel {
    CGSize screen = UIScreen.mainScreen.bounds.size;
    UIView *panel = [[UIView alloc] initWithFrame:CGRectMake((screen.width - kPanelW) / 2, (screen.height - kPanelH) / 2, kPanelW, kPanelH)];
    panel.backgroundColor = [UIColor colorWithWhite:0.98 alpha:1.0];
    panel.layer.cornerRadius = 14;
    panel.layer.shadowColor = [UIColor blackColor].CGColor;
    panel.layer.shadowOpacity = 0.35;
    panel.layer.shadowOffset = CGSizeMake(0, 6);
    panel.layer.shadowRadius = 14;
    panel.hidden = YES;

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(16, 14, 200, 22)];
    title.text = @"SFCookie · 顺丰 CK";
    title.font = [UIFont boldSystemFontOfSize:15];
    title.textColor = [UIColor colorWithWhite:0.1 alpha:1.0];
    [panel addSubview:title];

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    close.frame = CGRectMake(kPanelW - 58, 8, 46, 34);
    [close setTitle:@"收起" forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont systemFontOfSize:13];
    [close setTitleColor:[UIColor colorWithWhite:0.4 alpha:1.0] forState:UIControlStateNormal];
    [close addTarget:self action:@selector(onCloseTap) forControlEvents:UIControlEventTouchUpInside];
    [panel addSubview:close];

    UILabel *status = [[UILabel alloc] initWithFrame:CGRectMake(16, 40, 268, 18)];
    status.text = @"状态：未开始";
    status.font = [UIFont systemFontOfSize:12.5];
    status.textColor = [UIColor colorWithWhite:0.35 alpha:1.0];
    self.statusLabel = status;
    [panel addSubview:status];

    UIButton *start = [UIButton buttonWithType:UIButtonTypeSystem];
    start.frame = CGRectMake(16, 66, 268, 40);
    start.backgroundColor = [UIColor colorWithRed:0.88 green:0.15 blue:0.11 alpha:1.0];
    [start setTitle:@"开始获取" forState:UIControlStateNormal];
    [start setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    start.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    start.layer.cornerRadius = 8;
    [start addTarget:self action:@selector(onStartTap) forControlEvents:UIControlEventTouchUpInside];
    [panel addSubview:start];

    UILabel *hint = [[UILabel alloc] initWithFrame:CGRectMake(16, 112, 268, 16)];
    hint.text = @"点「开始获取」后，去点 我的 → 积分 / 去签到 / 会员中心";
    hint.font = [UIFont systemFontOfSize:10.5];
    hint.textColor = [UIColor colorWithWhite:0.5 alpha:1.0];
    hint.adjustsFontSizeToFitWidth = YES;
    [panel addSubview:hint];

    // ---- 已获取 CK：独立展示框 + 复制按钮 ----
    UILabel *ckTitle = [[UILabel alloc] initWithFrame:CGRectMake(16, 136, 120, 16)];
    ckTitle.text = @"已获取 CK";
    ckTitle.font = [UIFont boldSystemFontOfSize:12.5];
    ckTitle.textColor = [UIColor colorWithWhite:0.15 alpha:1.0];
    [panel addSubview:ckTitle];

    UIButton *copyBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    copyBtn.frame = CGRectMake(kPanelW - 16 - 52, 131, 52, 26);
    [copyBtn setTitle:@"复制" forState:UIControlStateNormal];
    [copyBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    copyBtn.titleLabel.font = [UIFont systemFontOfSize:13];
    copyBtn.backgroundColor = [UIColor colorWithRed:0.10 green:0.45 blue:0.95 alpha:1.0];
    copyBtn.layer.cornerRadius = 6;
    [copyBtn addTarget:self action:@selector(onCopyCkTap) forControlEvents:UIControlEventTouchUpInside];
    self.ckCopyButton = copyBtn;
    [panel addSubview:copyBtn];

    UIView *ckBox = [[UIView alloc] initWithFrame:CGRectMake(16, 160, 268, 70)];
    ckBox.backgroundColor = [UIColor whiteColor];
    ckBox.layer.cornerRadius = 8;
    ckBox.layer.borderWidth = 1;
    ckBox.layer.borderColor = [UIColor colorWithWhite:0.82 alpha:1.0].CGColor;
    [panel addSubview:ckBox];

    UILabel *ckLabel = [[UILabel alloc] initWithFrame:CGRectMake(8, 6, 252, 58)];
    ckLabel.numberOfLines = 0;
    ckLabel.font = [UIFont systemFontOfSize:11];
    ckLabel.textColor = [UIColor colorWithWhite:0.5 alpha:1.0];
    ckLabel.text = @"未获取，点「开始获取」后点 积分/去签到/会员中心";
    self.ckLabel = ckLabel;
    [ckBox addSubview:ckLabel];

    // ---- 运行日志（只放过程信息） ----
    UILabel *logTitle = [[UILabel alloc] initWithFrame:CGRectMake(16, 242, 100, 16)];
    logTitle.text = @"运行日志";
    logTitle.font = [UIFont boldSystemFontOfSize:12.5];
    logTitle.textColor = [UIColor colorWithWhite:0.15 alpha:1.0];
    [panel addSubview:logTitle];

    UIButton *clear = [UIButton buttonWithType:UIButtonTypeSystem];
    clear.frame = CGRectMake(kPanelW - 70, 237, 54, 24);
    [clear setTitle:@"清空" forState:UIControlStateNormal];
    clear.titleLabel.font = [UIFont systemFontOfSize:12.5];
    [clear addTarget:self action:@selector(onClearTap) forControlEvents:UIControlEventTouchUpInside];
    [panel addSubview:clear];

    UIScrollView *scroll = [[UIScrollView alloc] initWithFrame:CGRectMake(16, kLogTop, 268, kLogH)];
    scroll.backgroundColor = [UIColor colorWithWhite:0.94 alpha:1.0];
    scroll.layer.cornerRadius = 8;
    scroll.showsVerticalScrollIndicator = YES;
    self.logScroll = scroll;
    [panel addSubview:scroll];

    UILabel *empty = [[UILabel alloc] initWithFrame:CGRectMake(0, kLogH / 2 - 10, 268, 20)];
    empty.text = @"暂无日志";
    empty.textAlignment = NSTextAlignmentCenter;
    empty.font = [UIFont systemFontOfSize:12];
    empty.textColor = [UIColor colorWithWhite:0.55 alpha:1.0];
    self.emptyLabel = empty;
    [scroll addSubview:empty];

    UILabel *version = [[UILabel alloc] initWithFrame:CGRectMake(0, 414, kPanelW, 16)];
    version.text = @"版本号 v1.0.5";
    version.font = [UIFont systemFontOfSize:10.5];
    version.textColor = [UIColor colorWithWhite:0.55 alpha:1.0];
    version.textAlignment = NSTextAlignmentCenter;
    [panel addSubview:version];

    self.panel = panel;
    [self.view addSubview:panel];
}

#pragma mark 交互

- (void)onFabTap {
    BOOL hidden = self.panel.hidden;
    self.panel.hidden = !hidden;
    [self.view bringSubviewToFront:self.fab];
}

- (void)onCloseTap {
    self.panel.hidden = YES;
}

- (void)onFabPan:(UIPanGestureRecognizer *)g {
    UIView *v = g.view;
    CGPoint t = [g translationInView:self.view];
    CGPoint c = v.center;
    c.x += t.x;
    c.y += t.y;
    CGFloat half = kFabSize / 2;
    c.x = MAX(half + 4, MIN(self.view.bounds.size.width - half - 4, c.x));
    c.y = MAX(half + 30, MIN(self.view.bounds.size.height - half - 4, c.y));
    v.center = c;
    [g setTranslation:CGPointZero inView:self.view];

    if (g.state == UIGestureRecognizerStateEnded || g.state == UIGestureRecognizerStateCancelled) {
        [self snapFabToEdge];
    }
}

// 松手后自动贴边：按屏幕中线判断靠左还是靠右，上下位置保持
- (void)snapFabToEdge {
    CGSize size = self.view.bounds.size;
    CGPoint c = self.fab.center;
    CGFloat half = kFabSize / 2;
    c.x = (c.x < size.width / 2) ? half : (size.width - half);
    c.y = MAX(half + 30, MIN(size.height - half - 4, c.y));
    [UIView animateWithDuration:0.25
                          delay:0
                        options:UIViewAnimationOptionCurveEaseOut
                     animations:^{
                         self.fab.center = c;
                     }
                     completion:nil];
}

- (void)onStartTap {
    @synchronized (gLock) {
        gArmed = YES;
    }
    [self setCkText:@""];
    [self setStatusText:@"监听中… 去点 积分/去签到/会员中心" active:YES];
    [self addInfoLog:@"已开始监听，请点击 积分 / 去签到 / 会员中心"];
}

- (void)onCopyCkTap {
    NSString *ck = self.currentCk;
    if (ck.length == 0) return;
    UIPasteboard.generalPasteboard.string = ck;

    UIButton *btn = self.ckCopyButton;
    [btn setTitle:@"已复制" forState:UIControlStateNormal];
    btn.enabled = NO;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        btn.enabled = YES;
        [btn setTitle:@"复制" forState:UIControlStateNormal];
    });
}

- (void)onClearTap {
    for (UIView *row in self.logRows) {
        [row removeFromSuperview];
    }
    [self.logRows removeAllObjects];
    self.logContentHeight = 0;
    self.logScroll.contentSize = CGSizeMake(self.logScroll.bounds.size.width, 0);
    self.emptyLabel.hidden = NO;
}

#pragma mark 对外方法

- (void)setStatusText:(NSString *)text active:(BOOL)active {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self setStatusText:text active:active];
        });
        return;
    }
    self.statusLabel.text = [@"状态：" stringByAppendingString:text];
    self.statusLabel.textColor = active ? [UIColor orangeColor] : [UIColor colorWithWhite:0.35 alpha:1.0];
}

- (void)setCkText:(NSString *)ck {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self setCkText:ck];
        });
        return;
    }
    if (ck.length == 0) {
        // 重置为等待态（点「开始获取」后先不显示旧 ck）
        self.currentCk = nil;
        self.ckLabel.text = @"等待点击 积分 / 去签到 / 会员中心 …";
        self.ckLabel.textColor = [UIColor colorWithWhite:0.5 alpha:1.0];
        [self.ckCopyButton setTitle:@"复制" forState:UIControlStateNormal];
        return;
    }
    self.currentCk = ck;
    self.ckLabel.text = ck;
    self.ckLabel.textColor = [UIColor colorWithWhite:0.1 alpha:1.0];
    self.ckCopyButton.enabled = YES;
    [self.ckCopyButton setTitle:@"复制" forState:UIControlStateNormal];
}

- (void)addInfoLog:(NSString *)text {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self addInfoLog:text];
        });
        return;
    }

    self.emptyLabel.hidden = YES;

    static NSDateFormatter *formatter = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        formatter = [[NSDateFormatter alloc] init];
        formatter.dateFormat = @"HH:mm:ss";
    });
    NSString *time = [formatter stringFromDate:[NSDate date]];

    CGFloat w = self.logScroll.bounds.size.width;
    UIView *row = [[UIView alloc] initWithFrame:CGRectMake(0, self.logContentHeight, w, kRowH)];

    UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(8, 2, w - 16, kRowH - 4)];
    label.numberOfLines = 0;
    label.font = [UIFont systemFontOfSize:11];
    label.textColor = [UIColor colorWithWhite:0.15 alpha:1.0];
    label.text = [NSString stringWithFormat:@"[%@] %@", time, text];
    [row addSubview:label];

    UIView *line = [[UIView alloc] initWithFrame:CGRectMake(8, kRowH - 0.5, w - 16, 0.5)];
    line.backgroundColor = [UIColor colorWithWhite:0.86 alpha:1.0];
    [row addSubview:line];

    [self.logScroll addSubview:row];
    [self.logRows addObject:row];
    self.logContentHeight += kRowH;
    self.logScroll.contentSize = CGSizeMake(w, self.logContentHeight);

    CGFloat bottom = MAX(0, self.logContentHeight - self.logScroll.bounds.size.height);
    [self.logScroll setContentOffset:CGPointMake(0, bottom) animated:YES];
}

@end
