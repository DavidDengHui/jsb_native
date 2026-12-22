//  记事本助手 原生版 2.9.13
#import <UIKit/UIKit.h>
#import <Security/Security.h>
#import <CommonCrypto/CommonDigest.h>
#import <QuartzCore/QuartzCore.h>
#import <LocalAuthentication/LocalAuthentication.h>
#import <WebKit/WebKit.h>
#import <UserNotifications/UserNotifications.h>
#import <BackgroundTasks/BackgroundTasks.h>
#import <Photos/Photos.h>
#import <PhotosUI/PhotosUI.h>
#import <objc/runtime.h>
#import <objc/message.h>

static NSString *const kHost     = @"https://mznb.app3w.cn";
static NSString *const kApiBase  = @"https://mznb.app3w.cn/jsb-api/";
static NSString *const kProject  = @"jsb-wap";
static NSString *const kCDNKey   = @"efGFKSRdVp2M38YpRxTP";
static NSString *const kPubB64   = @"MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDRnErdKVEV6Z2GdIostCRIFyS3eOpmDTp3jBuy/tY9A4eM6+3zC8n6Z99uEUhsck0Psutpq/9zTOIxkKUXWMYUqe6vC0y6SOoDPCZmZsE3iRtYt3j64+2kOQG6Uiw7oKivxAwZkrxm93lcimF/Iah2huvwPZbNjbpCEZ+eCcvJ3wIDAQAB";
static NSString *const kAppVersion = @"2.9.73";
// 记事本版本号不写死：优先用更新源 / 官方公告里登记的最新版本，本地只留一个出厂兜底
static NSString *const kMainVersionDefault = @"1.1.1";
static NSString *const kAppVerKey = @"nb.appver";
static NSString *const NBAppVerChanged = @"NBAppVerChanged";

static NSString *NBAppVer(void) {
    NSString *v = [[NSUserDefaults standardUserDefaults] stringForKey:kAppVerKey];
    // 段数与当前登记口径不一致的旧缓存（如曾误存 1.1.1.111 四段号）直接作废
    if (v.length && [v componentsSeparatedByString:@"."].count != [kMainVersionDefault componentsSeparatedByString:@"."].count) v = nil;
    return v.length ? v : kMainVersionDefault;
}
static void NBAppVerStore(NSString *v) {
    if (!v.length) return;
    [[NSUserDefaults standardUserDefaults] setObject:v forKey:kAppVerKey];
}
static NSString *const kDownloadPage = @"https://ndst.tmsweb.cn/download/DownloadApp";
static NSString *const kUpdateURL = @"https://aka.doubaocdn.com/s/7459h4vYPO";
static NSString *const kPortIPA   = @"https://cdn.gh-proxy.org/https://github.com/DavidDengHui/jsb_update/releases/download/ios/jsb_ios_v1.1.1.111.ipa";

// 更新源：GitHub 仓库里的 source.json。地址里只写 GitHub 原始地址，
// 反代前缀由访问时自动拼接（见 NBSourceCandidates），设置里看到的永远是干净地址。
static NSString *const kSourceURL = @"https://raw.githubusercontent.com/DavidDengHui/jsb_update/main/source.json";
// 旧版本把 cdn.gh-proxy.org 的反代地址存进了偏好里，读到它就当没存，回到干净的默认源
static NSString *const kLegacySourceURL = @"https://cdn.gh-proxy.org/https://raw.githubusercontent.com/DavidDengHui/jsb_update/main/source.json";
static NSString *const kHapURL    = @"https://cdn.gh-proxy.org/https://github.com/DavidDengHui/jsb_update/releases/download/hmos/jsb_hmos_v1.0.1.1000101.hap";
// 鸿蒙版分发页：自建静态页，识别鸿蒙 UA 直接给安装按钮，其他设备只给下载
static NSString *const kHarmonyPage = @"https://daviddenghui.github.io/jsb_update/?p=harmony";
// 官方企业分发页，作为需要身份验证时的备选通道
static NSString *const kHarmonyOfficial = @"https://ndst.tmsweb.cn/download/DownloadApp";
static NSString *const kSourceKey = @"nb.source.url";

static NSString *NBSourceURL(void) {
    NSString *s = [[NSUserDefaults standardUserDefaults] stringForKey:kSourceKey];
    if ([s isEqualToString:kLegacySourceURL]) s = nil;
    return s.length ? s : kSourceURL;
}
static void NBSourceSet(NSString *s) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if (!s.length) [d removeObjectForKey:kSourceKey];
    else [d setObject:s forKey:kSourceKey];
    [d synchronize];
}
// —— 访问时自动加反代 ——
// 源地址统一用 GitHub 原始地址；实际请求时并发「直连 + 若干反代前缀」，谁先回合法内容用谁。
// 反代都是「前缀 + 完整原始地址」的形式（与 gh-proxy.com 文档一致）。
static NSArray<NSString *> *NBProxyPrefixes(void) {
    // gh-proxy 官方四节点（主域 / v4 / v6 / cdn）+ 三家常用第三方
    return @[@"https://gh-proxy.org/", @"https://v4.gh-proxy.org/", @"https://v6.gh-proxy.org/",
             @"https://cdn.gh-proxy.org/", @"https://gh-proxy.com/",
             @"https://ghfast.top/", @"https://ghproxy.net/"];
}
static BOOL NBIsGitHubURL(NSString *u) {
    NSString *h = [NSURL URLWithString:u ?: @""].host.lowercaseString;
    if (!h.length) return NO;
    return [h isEqualToString:@"github.com"] || [h isEqualToString:@"raw.githubusercontent.com"] ||
           [h hasSuffix:@".githubusercontent.com"] || [h isEqualToString:@"gist.githubusercontent.com"];
}
static NSArray<NSString *> *NBMirrors(NSString *base) {
    // jsDelivr / gitmirror 这类镜像不是「前缀拼接」，要把 raw 路径重排
    NSMutableArray<NSString *> *a = [NSMutableArray array];
    NSURL *u = [NSURL URLWithString:base ?: @""];
    if (![u.host.lowercaseString isEqualToString:@"raw.githubusercontent.com"]) return a;
    NSMutableArray<NSString *> *seg = [NSMutableArray array];
    for (NSString *x in [u.path componentsSeparatedByString:@"/"]) if (x.length) [seg addObject:x];
    if (seg.count < 4) return a;
    NSString *o = seg[0], *r = seg[1], *b = seg[2];
    NSArray *rest = [seg subarrayWithRange:NSMakeRange(3, seg.count - 3)];
    NSString *path = [rest componentsJoinedByString:@"/"];
    [a addObject:[NSString stringWithFormat:@"https://raw.gitmirror.com/%@/%@/%@/%@", o, r, b, path]];
    [a addObject:[NSString stringWithFormat:@"https://fastly.jsdelivr.net/gh/%@/%@@%@/%@", o, r, b, path]];
    [a addObject:[NSString stringWithFormat:@"https://gcore.jsdelivr.net/gh/%@/%@@%@/%@", o, r, b, path]];
    return a;
}
static NSArray<NSString *> *NBExpandProxies(NSString *base) {
    NSMutableArray<NSString *> *a = [NSMutableArray arrayWithObject:base];
    if ([base containsString:@"://"] && NBIsGitHubURL(base))
        for (NSString *p in NBProxyPrefixes()) [a addObject:[p stringByAppendingString:base]];
    return a;
}
static NSArray<NSString *> *NBSourceCandidates(void) {
    NSString *b = NBSourceURL();
    NSMutableArray *a = [NSMutableArray arrayWithArray:NBExpandProxies(b)];
    [a addObjectsFromArray:NBMirrors(b)];
    return a;
}

static BOOL NBSourceLike(id j) {
    if (![j isKindOfClass:NSDictionary.class]) return NO;
    id a = [(NSDictionary *)j objectForKey:@"apps"];
    if ([a isKindOfClass:NSArray.class] && [(NSArray *)a count]) return YES;
    id v = [(NSDictionary *)j objectForKey:@"version"];
    if ([v isKindOfClass:NSString.class] && [(NSString *)v length]) return YES;
    return NO;
}

// 并发竞速：直连和所有反代同时发，谁先回合法 JSON 用谁；limit 秒内全失败就交给 onLose
static void NBRace(NSArray<NSString *> *urls, NSTimeInterval limit, NSMutableArray<NSString *> *errs,
                   void (^onWin)(NSDictionary *src), void (^onLose)(void)) {
    NSObject *lock = [NSObject new];
    __block BOOL ended = NO;
    NSInteger fired = 0;
    for (NSString *u in urls) {
        NSURL *x = [NSURL URLWithString:u];
        if (!x.host.length) continue;
        fired++;
        NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:x];
        r.timeoutInterval = limit;
        r.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        [[[NSURLSession sharedSession] dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
            id j = (d.length && !e) ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
            if (NBSourceLike(j)) {
                @synchronized (lock) { if (ended) return; ended = YES; }
                onWin((NSDictionary *)j);
                return;
            }
            NSString *why = e.localizedDescription.length ? e.localizedDescription
                          : ([j isKindOfClass:NSDictionary.class]
                             ? [NSString stringWithFormat:@"不是源文件：%@", [[(NSDictionary *)j allKeys] componentsJoinedByString:@","]]
                             : @"返回内容不是有效的源文件");
            @synchronized (lock) { if (errs) [errs addObject:[NSString stringWithFormat:@"%@ · %@", x.host, why]]; }
        }] resume];
    }
    if (!fired) { onLose(); return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(limit * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        @synchronized (lock) { if (ended) return; ended = YES; }
        onLose();
    });
}

static void NBLoadSource(void (^done)(NSDictionary *src, NSString *detail)) {
    NSString *base = NBSourceURL();
    NSMutableArray<NSString *> *errs = [NSMutableArray array];
    __block BOOL finished = NO;
    void (^fin)(NSDictionary *, NSString *) = ^(NSDictionary *s, NSString *d) {
        if (finished) return;
        finished = YES;
        dispatch_async(dispatch_get_main_queue(), ^{ if (done) done(s, d); });
    };
    if (!base.length) { fin(nil, @"更新源地址无效"); return; }
    // 第一梯队：直连 + 反代前缀（快、实时）；第二梯队：jsDelivr 等镜像（稳，但可能被缓存几小时）
    NBRace(NBExpandProxies(base), 6.0, errs, ^(NSDictionary *j) {
        fin(j, nil);
    }, ^{
        NSArray<NSString *> *m = NBMirrors(base);
        if (!m.count) { fin(nil, [errs componentsJoinedByString:@"\n"]); return; }
        NBRace(m, 8.0, errs, ^(NSDictionary *j) {
            fin(j, nil);
        }, ^{
            NSString *d = errs.count ? [errs componentsJoinedByString:@"\n"] : @"所有线路都没有响应";
            fin(nil, d);
        });
    });
}

static NSString *NBSourceHost(void) {
    // 代理地址形如 https://cdn.gh-proxy.org/https://raw.githubusercontent.com/...，
    // 出现两个 https 时取第二个（也就是真实源）来做展示与解析
    NSString *raw = NBSourceURL();
    NSString *real = raw;
    NSRange r1 = [raw rangeOfString:@"https://" options:NSCaseInsensitiveSearch];
    if (r1.location != NSNotFound) {
        NSUInteger st = NSMaxRange(r1);
        NSRange r2 = [raw rangeOfString:@"https://" options:NSCaseInsensitiveSearch range:NSMakeRange(st, raw.length - st)];
        if (r2.location != NSNotFound) real = [raw substringFromIndex:r2.location];
    }
    NSURL *u = [NSURL URLWithString:real];
    NSString *host = u.host.lowercaseString;
    if (host.length) {
        NSMutableArray *seg = [NSMutableArray array];
        for (NSString *x in [u.path componentsSeparatedByString:@"/"]) if (x.length) [seg addObject:x];
        // GitHub 标准仓库地址 / raw 地址：直接显示 用户名/仓库名
        if (([host isEqualToString:@"github.com"] || [host hasSuffix:@"githubusercontent.com"]) && seg.count >= 2) {
            return [NSString stringWithFormat:@"%@/%@", seg[0], seg[1]];
        }
        return [host stringByAppendingString:(u.path.length ? u.path : @"")];
    }
    return real.length > 8 ? [real substringFromIndex:8] : raw;
}

#define RGB(r,g,b) [UIColor colorWithRed:(r)/255.0 green:(g)/255.0 blue:(b)/255.0 alpha:1]
// 深浅色双值：同一支颜色在浅色/深色模式下各取一套，切换系统外观时自动刷新
static UIColor *DY(CGFloat lr, CGFloat lg, CGFloat lb, CGFloat dr, CGFloat dg, CGFloat db) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) {
        if (t.userInterfaceStyle == UIUserInterfaceStyleDark)
            return [UIColor colorWithRed:dr/255.0 green:dg/255.0 blue:db/255.0 alpha:1];
        return [UIColor colorWithRed:lr/255.0 green:lg/255.0 blue:lb/255.0 alpha:1];
    }];
}
static UIColor *CBlue(void){ return DY(10,132,255, 10,132,255); }
static UIColor *CLabel(void){ return DY(28,28,30, 235,235,240); }
static UIColor *CLabel2(void){ return DY(110,110,117, 152,152,159); }
static UIColor *CLabel3(void){ return DY(160,160,167, 108,108,116); }
static UIColor *CGroupBG(void){ return DY(242,242,247, 0,0,0); }
static UIColor *CSep(void){ return DY(229,229,234, 56,56,58); }
static UIColor *CGreen(void){ return DY(28,175,90, 48,209,110); }
static UIColor *COrange(void){ return DY(232,140,20, 255,159,10); }
// 卡片/输入框底色：浅色纯白，深色 #1C1C1E
static UIColor *CCell(void){ return DY(255,255,255, 28,28,30); }
// 分组页里更浅的一层（工具条、浅灰块）
static UIColor *CPanel(void){ return DY(247,247,249, 28,28,30); }
// 标签底色
static UIColor *CTagBlue(void){ return DY(232,242,255, 26,52,84); }
static UIColor *CTagGreen(void){ return DY(232,247,238, 22,54,38); }
static UIColor *CTagGray(void){ return DY(240,240,243, 44,44,46); }
static UIColor *CField(void){ return DY(236,236,241, 44,44,46); }
static UIColor *CTagRed(void){ return DY(253,236,236, 66,30,30); }
// 出处/栏目标签：紫色系，和蓝（未完成）、绿（已完成）区分开
static UIColor *CPurple(void){ return DY(112,82,196, 178,152,248); }
static UIColor *CTagPurple(void){ return DY(243,238,255, 48,38,74); }

// 原生液态玻璃按钮：内部放一个透明工具栏，胶囊外形、玻璃材质、按压缩放回弹全部由系统渲染，
// 与系统导航栏上的返回/分享按钮是同一套控件，不自绘任何形状。
@interface NBGlassButton : UIView
@property (nonatomic, assign, getter=isEnabled) BOOL enabled;
- (instancetype)initWithTitle:(NSString *)t primary:(BOOL)p target:(id)tg action:(SEL)sel;
@end


static UIFont *F(CGFloat s, UIFontWeight w){ return [UIFont systemFontOfSize:s weight:w]; }

#pragma mark - 工具

static NSString *MD5Hex(NSString *s){
    const char *c = [s UTF8String];
    unsigned char d[CC_MD5_DIGEST_LENGTH];
    CC_MD5(c, (CC_LONG)strlen(c), d);
    NSMutableString *o = [NSMutableString stringWithCapacity:32];
    for (int i = 0; i < CC_MD5_DIGEST_LENGTH; i++) [o appendFormat:@"%02x", d[i]];
    return o;
}

static NSString *RandStr(NSUInteger n){
    NSString *a = @"abcdefghijklmnopqrstuvwxyz0123456789";
    NSMutableString *o = [NSMutableString string];
    for (NSUInteger i = 0; i < n; i++) [o appendFormat:@"%C", [a characterAtIndex:(NSUInteger)arc4random_uniform((uint32_t)a.length)]];
    return o;
}

// 资源地址签名（图片等）
static NSString *SignedURL(NSString *path){
    if (![path hasPrefix:@"/"]) return path;
    int64_t ts = (int64_t)[[NSDate date] timeIntervalSince1970];
    NSString *rnd = RandStr(8);
    NSString *sig = MD5Hex([NSString stringWithFormat:@"%@-%lld-%@-0-%@", path, (long long)ts, rnd, kCDNKey]);
    return [NSString stringWithFormat:@"%@%@?auth_key=%lld-%@-0-%@", kHost, path, (long long)ts, rnd, sig];
}

static NSString *RSAEncrypt(NSString *text){
    if (!text.length) return @"";
    NSData *der = [[NSData alloc] initWithBase64EncodedString:kPubB64 options:0];
    if (!der) return @"";
    NSDictionary *attrs = @{ (id)kSecAttrKeyType:(id)kSecAttrKeyTypeRSA,
                             (id)kSecAttrKeyClass:(id)kSecAttrKeyClassPublic,
                             (id)kSecAttrKeySizeInBits:@1024 };
    CFErrorRef err = NULL;
    SecKeyRef key = SecKeyCreateWithData((__bridge CFDataRef)der, (__bridge CFDictionaryRef)attrs, &err);
    if (!key) return @"";
    NSData *in = [text dataUsingEncoding:NSUTF8StringEncoding];
    CFDataRef out = SecKeyCreateEncryptedData(key, kSecKeyAlgorithmRSAEncryptionPKCS1, (__bridge CFDataRef)in, &err);
    NSString *b64 = out ? [(__bridge NSData *)out base64EncodedStringWithOptions:0] : @"";
    if (out) CFRelease(out);
    CFRelease(key);
    return b64 ?: @"";
}

static UIWindow *NBKeyWindow(void);
static UIVisualEffectView *NBCard(void);
static BOOL NBGlassOK(void);
static void NBCorners(UIView *v, CGFloat r);
static void NBCapsule(UIView *v);

// 轻提示：同款磨砂卡片，底部浮起
static void NTToast(NSString *msg){
    if (!msg.length) return;
    UIWindow *w = NBKeyWindow();
    if (!w) return;
    UILabel *l = [UILabel new];
    l.text = msg;
    l.font = F(15, UIFontWeightMedium);
    l.textColor = CLabel();
    l.textAlignment = NSTextAlignmentCenter;
    l.numberOfLines = 0;
    CGSize sz = [msg boundingRectWithSize:CGSizeMake(280, 999) options:NSStringDrawingUsesLineFragmentOrigin
                               attributes:@{NSFontAttributeName:l.font} context:nil].size;
    CGFloat bw = sz.width + 40, bh = sz.height + 26;
    UIVisualEffectView *card = NBCard();
    card.frame = CGRectMake((w.bounds.size.width - bw) / 2, w.bounds.size.height - 140 - bh / 2, bw, bh);
    NBCapsule(card);
    l.frame = CGRectMake(20, 13, sz.width, sz.height);
    [card.contentView addSubview:l];
    card.alpha = 0;
    [w addSubview:card];
    [UIView animateWithDuration:0.18 animations:^{ card.alpha = 1; } completion:^(BOOL f){
        [UIView animateWithDuration:0.3 delay:1.2 options:0 animations:^{ card.alpha = 0; } completion:^(BOOL f2){ [card removeFromSuperview]; }];
    }];
}

// 统一确认框：居中系统弹窗（与「版本更新」完全同一套渲染），一律走这里
static void NBConfirm(NSString *title, NSString *msg, NSString *okTitle, BOOL destructive, void (^handler)(void)) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *w = NBKeyWindow();
        UIViewController *host = w.rootViewController;
        while (host.presentedViewController) host = host.presentedViewController;
        if (!host) return;
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:okTitle style:(destructive ? UIAlertActionStyleDestructive : UIAlertActionStyleDefault) handler:^(UIAlertAction *a){ if (handler) handler(); }]];
        [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
        [host presentViewController:ac animated:YES completion:nil];
    });
}

#pragma mark - 账号密码（App 私有钥匙串，仅本机、不上传）

static NSString *KcService(void) { return @"com.fuzhou.news.notepad.native.pwd"; }

static NSMutableDictionary *KcQuery(NSString *acct) {
    NSMutableDictionary *q = [@{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
                                (__bridge id)kSecAttrService: KcService()} mutableCopy];
    if (acct.length) q[(__bridge id)kSecAttrAccount] = acct;
    return q;
}

static void KcSave(NSString *acct, NSString *pwd) {
    if (!acct.length || !pwd.length) return;
    SecItemDelete((__bridge CFDictionaryRef)KcQuery(acct));
    NSMutableDictionary *q = KcQuery(acct);
    q[(__bridge id)kSecValueData] = [pwd dataUsingEncoding:NSUTF8StringEncoding];
    q[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlock;
    SecItemAdd((__bridge CFDictionaryRef)q, NULL);
}

static NSString *KcGet(NSString *acct) {
    if (!acct.length) return nil;
    NSMutableDictionary *q = KcQuery(acct);
    q[(__bridge id)kSecReturnData] = @YES;
    q[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef out = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &out) != errSecSuccess || !out) return nil;
    NSData *d = (__bridge_transfer NSData *)out;
    return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
}

static void KcDel(NSString *acct) {
    if (!acct.length) return;
    SecItemDelete((__bridge CFDictionaryRef)KcQuery(acct));
}

static NSArray *KcAccounts(void) {
    NSMutableDictionary *q = KcQuery(nil);
    q[(__bridge id)kSecReturnAttributes] = @YES;
    q[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitAll;
    CFTypeRef out = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &out) != errSecSuccess || !out) return @[];
    NSArray *arr = (__bridge_transfer NSArray *)out;
    NSMutableArray *r = [NSMutableArray array];
    for (NSDictionary *d in arr) {
        NSString *a = d[(__bridge id)kSecAttrAccount];
        if (a.length) [r addObject:a];
    }
    return r;
}

static NSDictionary *UserInfo(void){
    NSData *d = [[NSUserDefaults standardUserDefaults] dataForKey:@"nb.user"];
    if (!d) return @{};
    id j = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
    return [j isKindOfClass:NSDictionary.class] ? j : @{};
}
static void NBPhoneSave(NSString *p);
static NSString *PhoneShow(void);
static void SetUserInfo(NSDictionary *u){
    NSData *d = u ? [NSJSONSerialization dataWithJSONObject:u options:0 error:nil] : nil;
    [[NSUserDefaults standardUserDefaults] setObject:d forKey:@"nb.user"];
}

// 账号信息与 token 必须同一原子写入，否则会出现「我的显示 A、数据用 B」
static void SetSession(NSDictionary *u, NSString *tk) {
    NSMutableDictionary *m = u ? [u mutableCopy] : [NSMutableDictionary dictionary];
    if (tk.length) m[@"token"] = tk;
    SetUserInfo(m);
    NSUserDefaults *df = [NSUserDefaults standardUserDefaults];
    if (tk.length) [df setObject:tk forKey:@"nb.token"];
    else [df removeObjectForKey:@"nb.token"];
    [df synchronize];
}

#pragma mark - 接口

// 图片地址：服务端返回站内相对路径（/jsb-files/...），拼 host 直取即可
static NSString *NBImageURL(NSString *p) {
    if (!p.length) return @"";
    if ([p hasPrefix:@"http"]) return p;
    if ([p hasPrefix:@"/"]) return [kHost stringByAppendingString:p];
    return [NSString stringWithFormat:@"%@/%@", kHost, p];
}

static NSCache *NBImgCache(void) {
    static NSCache *c;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ c = [NSCache new]; c.countLimit = 200; });
    return c;
}

// 异步取图，回调在主线程；命中缓存时同步回调
static void NBLoadImage(NSString *p, void (^done)(UIImage *img)) {
    NSString *u = NBImageURL(p);
    if (!u.length) { if (done) done(nil); return; }
    UIImage *hit = [NBImgCache() objectForKey:u];
    if (hit) { if (done) done(hit); return; }
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        NSData *d = [NSData dataWithContentsOfURL:[NSURL URLWithString:u]];
        UIImage *img = d.length ? [UIImage imageWithData:d] : nil;
        if (img) [NBImgCache() setObject:img forKey:u];
        dispatch_async(dispatch_get_main_queue(), ^{ if (done) done(img); });
    });
}

// iOS 26 起系统自带液态玻璃材质 UIGlassEffect（默认胶囊形状、自动明暗、自动通透）
static BOOL NBGlassOK(void) {
    static BOOL ok; static dispatch_once_t once;
    dispatch_once(&once, ^{ ok = (NSClassFromString(@"UIGlassEffect") != Nil); });
    return ok;
}

// 统一浮层卡片：有系统玻璃就直接用系统玻璃，一点不加料；老系统退回薄磨砂
static UIVisualEffectView *NBCard(void) {
    UIVisualEffectView *v = [[UIVisualEffectView alloc] initWithFrame:CGRectZero];
    if (NBGlassOK()) {
        Class gc = NSClassFromString(@"UIGlassEffect");
        UIVisualEffect *e = (UIVisualEffect *)[(id)[gc alloc] init];
        v.effect = e;                       // 系统玻璃自带形状与反光，不再设圆角/描边/底色
        return v;
    }
    v.effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial];
    v.layer.cornerRadius = 22;
    v.layer.cornerCurve = kCACornerCurveContinuous;
    v.layer.masksToBounds = YES;
    v.contentView.backgroundColor = [UIColor colorWithWhite:1 alpha:0.11];
    return v;
}

#pragma mark - iOS 26 系统圆角配置（UICornerConfiguration）

// 反射取类方法：名字含 kw、且参数个数刚好是 1 个（self、_cmd、arg）
static int gNBSelArity = 3;
static SEL NBClassSel(Class c, NSString *kw) {
    if (!c) return NULL;
    unsigned int n = 0;
    Method *ms = class_copyMethodList(object_getClass(c), &n);
    SEL hit = NULL;
    for (unsigned int i = 0; i < n; i++) {
        SEL s = method_getName(ms[i]);
        NSString *nm = NSStringFromSelector(s).lowercaseString;
        if (![nm containsString:kw]) continue;
        NSMethodSignature *sig = [c methodSignatureForSelector:s];
        if (sig && (sig.numberOfArguments == 2 || sig.numberOfArguments == 3)) {
            gNBSelArity = (int)sig.numberOfArguments;
            hit = s; break;
        }
    }
    free(ms);
    return hit;
}

static id NBInvoke1(Class c, SEL s, BOOL objArg, CGFloat num) {
    NSMethodSignature *sig = [c methodSignatureForSelector:s];
    if (!sig) return nil;
    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
    inv.target = c; inv.selector = s;
    if (sig.numberOfArguments == 2) {
        [inv invoke];
        __unsafe_unretained id out0 = nil;
        [inv getReturnValue:&out0];
        return out0;
    }
    if (objArg) {
        Class R = NSClassFromString(@"UICornerRadius");
        SEL fs = NBClassSel(R, @"fixed");
        id rad = nil;
        if (fs) {
            NSMethodSignature *rs = [R methodSignatureForSelector:fs];
            NSInvocation *ri = [NSInvocation invocationWithMethodSignature:rs];
            ri.target = R; ri.selector = fs;
            double d = num;
            if (rs.numberOfArguments >= 3) [ri setArgument:&d atIndex:2];
            [ri invoke];
            __unsafe_unretained id tmp = nil;
            [ri getReturnValue:&tmp];
            rad = tmp;
        }
        if (!rad) return nil;
        [inv setArgument:&rad atIndex:2];
    } else {
        double d = num;
        [inv setArgument:&d atIndex:2];
    }
    [inv invoke];
    __unsafe_unretained id out = nil;
    [inv getReturnValue:&out];
    return out;
}

static void NBApplyConfig(UIView *v, id cfg) {
    SEL set = NSSelectorFromString(@"setCornerConfiguration:");
    if (!v || !cfg || ![v respondsToSelector:set]) return;
    ((void (*)(id, SEL, id))objc_msgSend)(v, set, cfg);
}

// 固定半径圆角：有系统兜底
static void NBCorners(UIView *v, CGFloat r) {
    if (!v) return;
    @try {
        Class C = NSClassFromString(@"UICornerConfiguration");
        SEL s = NBClassSel(C, @"corners");
        if (s) {
            NSMethodSignature *sig = [C methodSignatureForSelector:s];
            const char *t = [sig getArgumentTypeAtIndex:2];
            id cfg = NBInvoke1(C, s, (t[0] == '@'), r);
            if (cfg && [v respondsToSelector:NSSelectorFromString(@"setCornerConfiguration:")]) {
                NBApplyConfig(v, cfg);
                return;
            }
        }
    } @catch (__unused NSException *e) {}
    v.layer.cornerRadius = r;
    v.layer.cornerCurve = kCACornerCurveContinuous;
    v.clipsToBounds = YES;
}

// 胶囊：玻璃浮窗与图片块的系统形状
static void NBCapsule(UIView *v) {
    if (!v) return;
    @try {
        Class C = NSClassFromString(@"UICornerConfiguration");
        SEL s = NBClassSel(C, @"capsule");
        if (s) {
            NSMethodSignature *sig = [C methodSignatureForSelector:s];
            NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
            inv.target = C; inv.selector = s;
            if (sig.numberOfArguments == 3) {
                const char *t = [sig getArgumentTypeAtIndex:2];
                if (t[0] == '@') { id none = nil; [inv setArgument:&none atIndex:2]; }
                else { double big = 1e9; [inv setArgument:&big atIndex:2]; }
            }
            [inv invoke];
            __unsafe_unretained id cfg = nil;
            [inv getReturnValue:&cfg];
            if (cfg && [v respondsToSelector:NSSelectorFromString(@"setCornerConfiguration:")]) {
                NBApplyConfig(v, cfg);
                return;
            }
        }
    } @catch (__unused NSException *e) {}
    v.layer.cornerRadius = v.bounds.size.height / 2;
    v.layer.cornerCurve = kCACornerCurveContinuous;
    v.clipsToBounds = YES;
}

// 统计页首卡：蓝色渐变（深色模式压暗，浅色模式更亮），圆角由系统形状裁剪
static void NBBlueGradientIn(UIView *card) {
    BOOL dark = (card.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
    UIColor *top = dark ? [UIColor colorWithRed:18/255.0 green:52/255.0 blue:94/255.0 alpha:1]
                        : [UIColor colorWithRed:44/255.0 green:116/255.0 blue:245/255.0 alpha:1];
    UIColor *bot = dark ? [UIColor colorWithRed:26/255.0 green:72/255.0 blue:124/255.0 alpha:1]
                        : [UIColor colorWithRed:102/255.0 green:168/255.0 blue:255/255.0 alpha:1];
    UIView *gv = [[UIView alloc] initWithFrame:card.bounds];
    gv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    gv.userInteractionEnabled = NO;
    NBCorners(gv, 12);
    gv.layer.masksToBounds = YES;
    CAGradientLayer *g = [CAGradientLayer layer];
    g.frame = gv.bounds;
    g.colors = @[(id)top.CGColor, (id)bot.CGColor];
    g.startPoint = CGPointMake(0, 0);
    g.endPoint = CGPointMake(1, 1);
    [gv.layer addSublayer:g];
    [card addSubview:gv];
    [card sendSubviewToBack:gv];
}

static UIWindow *NBKeyWindow(void) {
    for (UIWindowScene *sc in UIApplication.sharedApplication.connectedScenes)
        for (UIWindow *x in sc.windows) if (x.isKeyWindow) return x;
    return UIApplication.sharedApplication.windows.firstObject;
}

static UIView *gHUD = nil;
static UILabel *gHUDLabel = nil;
static UIActivityIndicatorView *gHUDSpin = nil;
static UIButton *gHUDCancel = nil;
static void (^gHUDCancelBlock)(void) = nil;

static void NBLayoutHUD(UIVisualEffectView *card, UIActivityIndicatorView *sp, UILabel *l, UIButton *btn);

// 取消按钮的点击目标（HUD 是 C 函数建的，用单例对象接 SEL）
@interface NBHUDTapper : NSObject
+ (instancetype)shared;
- (void)tap;
@end

@implementation NBHUDTapper
+ (instancetype)shared {
    static NBHUDTapper *o = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ o = [NBHUDTapper new]; });
    return o;
}
- (void)tap {
    void (^cb)(void) = gHUDCancelBlock;
    gHUDCancelBlock = nil;
    if (gHUDCancel) { [gHUDCancel removeFromSuperview]; gHUDCancel = nil; }
    if (gHUD) {
        UIVisualEffectView *c = (UIVisualEffectView *)gHUD;
        NBLayoutHUD(c, gHUDSpin, gHUDLabel, nil);
        c.center = c.superview.center;
    }
    if (cb) cb();
}
@end

static UIButton *NBHUDActionButton(void) {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *c = [UIButtonConfiguration grayButtonConfiguration];
    c.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    c.title = @"取消";
    c.baseForegroundColor = UIColor.labelColor;
    c.contentInsets = NSDirectionalEdgeInsetsMake(7, 16, 7, 16);
    c.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *in) {
        NSMutableDictionary *o = [in mutableCopy];
        o[NSFontAttributeName] = F(15, UIFontWeightSemibold);
        return o;
    };
    [b addTarget:[NBHUDTapper shared] action:@selector(tap) forControlEvents:UIControlEventTouchUpInside];
    return b;
}

// 胶囊尺寸：菊花 + 文案（+ 可选「取消」按钮），多行自动变高、圆角随之收成圆角矩形
static void NBLayoutHUD(UIVisualEffectView *card, UIActivityIndicatorView *sp, UILabel *l, UIButton *btn) {
    CGFloat padH = 24, gap = 12, spW = 24, padV = 19;
    l.numberOfLines = 0;
    l.textAlignment = NSTextAlignmentLeft;
    CGFloat maxW = btn ? 176 : 250;
    CGSize sz = [l sizeThatFits:CGSizeMake(maxW, 400)];
    CGFloat txtW = MAX(30, ceil(sz.width));
    CGFloat bw = padH * 2 + spW + gap + txtW;
    CGFloat bh = MAX(62, padV * 2 + ceil(sz.height));
    CGSize bs = CGSizeZero;
    if (btn) {
        bs = [btn sizeThatFits:CGSizeMake(140, 44)];
        bs.width = ceil(bs.width);
        bs.height = ceil(bs.height);
        bw += 12 + bs.width;
        bh = MAX(bh, bs.height + padV * 2);
    }
    card.bounds = CGRectMake(0, 0, bw, bh);
    NBCapsule(card);
    sp.frame = CGRectMake(padH, (bh - spW) / 2, spW, spW);
    l.frame = CGRectMake(padH + spW + gap, padV, txtW, bh - padV * 2);
    if (btn) btn.frame = CGRectMake(bw - padH - bs.width, (bh - bs.height) / 2, bs.width, bs.height);
}

// 加载浮层：液态玻璃胶囊（菊花 + 文案），居中悬浮，不压暗背景；传 onCancel 就带「取消」
static void NBHUD2(NSString *text, void (^onCancel)(void)) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *t = text.length ? text : @"处理中…";
        gHUDCancelBlock = [onCancel copy];
        if (gHUD) {
            gHUDLabel.text = t;
            if (onCancel) {
                if (!gHUDCancel) {
                    gHUDCancel = NBHUDActionButton();
                    [((UIVisualEffectView *)gHUD).contentView addSubview:gHUDCancel];
                }
            } else if (gHUDCancel) {
                [gHUDCancel removeFromSuperview];
                gHUDCancel = nil;
            }
            NBLayoutHUD((UIVisualEffectView *)gHUD, gHUDSpin, gHUDLabel, gHUDCancel);
            gHUD.center = gHUD.superview.center;
            return;
        }
        UIWindow *w = NBKeyWindow();
        if (!w) return;
        UIView *mask = [[UIView alloc] initWithFrame:w.bounds];
        mask.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        mask.backgroundColor = UIColor.clearColor;   // 只挡点击，不压暗、不做黑底
        [w addSubview:mask];

        UILabel *l = [UILabel new];
        l.text = t;
        l.font = F(17, UIFontWeightMedium);
        l.textColor = UIColor.labelColor;

        UIActivityIndicatorView *sp = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        sp.color = UIColor.labelColor;
        [sp startAnimating];

        UIVisualEffectView *card = NBCard();
        [card.contentView addSubview:sp];
        [card.contentView addSubview:l];
        UIButton *btn = nil;
        if (onCancel) {
            btn = NBHUDActionButton();
            [card.contentView addSubview:btn];
        }
        [mask addSubview:card];
        NBLayoutHUD(card, sp, l, btn);
        card.center = CGPointMake(CGRectGetMidX(w.bounds), CGRectGetMidY(w.bounds));
        card.alpha = 0;

        gHUD = card;
        gHUDLabel = l;
        gHUDSpin = sp;
        gHUDCancel = btn;
        [UIView animateWithDuration:0.15 animations:^{ card.alpha = 1; }];
    });
}

static void NBHUD(NSString *text) { NBHUD2(text, nil); }

static void NBHUDHide(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *b = gHUD;
        gHUD = nil;
        gHUDLabel = nil;
        gHUDSpin = nil;
        gHUDCancel = nil;
        gHUDCancelBlock = nil;
        if (!b) return;
        UIView *mask = b.superview;
        [UIView animateWithDuration:0.16 animations:^{ b.alpha = 0; mask.alpha = 0; } completion:^(BOOL f) { [mask removeFromSuperview]; }];
    });
}

@interface API : NSObject
+ (void)verify:(NSString *)tk done:(void (^)(BOOL ok, NSString *owner))done;
@end

#pragma mark - 安全取值（服务端常回 null）

static inline id NBV(id d, NSString *k) {
    if (![d isKindOfClass:NSDictionary.class]) return nil;
    id v = [(NSDictionary *)d objectForKey:k];
    return (v == NSNull.null) ? nil : v;
}
static inline NSString *NBS(id d, NSString *k) {
    id v = NBV(d, k);
    if ([v isKindOfClass:NSString.class]) return v;
    if ([v isKindOfClass:NSNumber.class]) return [(NSNumber *)v stringValue];
    return @"";
}
static inline NSInteger NBI(id d, NSString *k) {
    id v = NBV(d, k);
    return [v respondsToSelector:@selector(integerValue)] ? [v integerValue] : 0;
}
static NSDictionary *NBD(id d) {
    return [d isKindOfClass:NSDictionary.class] ? d : @{};
}
static NSArray *NBA(id d) {
    return [d isKindOfClass:NSArray.class] ? d : @[];
}

static NSString *const kAcctStore = @"nb.accounts";       // 旧版单键数组，仅用于迁移
static NSString *const kAcctOrder = @"nb.acctorder";       // 账号顺序（存 key）

// 每个账号单独一个 key：任何一次写入只动自己那一格，物理上不可能把别的账号覆盖掉
static NSString *AcctKeyFor(NSString *k) { return [@"nb.acc." stringByAppendingString:k]; }

static NSMutableArray *AcctOrder(void) {
    NSArray *a = [[NSUserDefaults standardUserDefaults] arrayForKey:kAcctOrder];
    return a ? [a mutableCopy] : [NSMutableArray array];
}

static void AcctSetOrder(NSArray *a) {
    NSUserDefaults *df = [NSUserDefaults standardUserDefaults];
    [df setObject:a forKey:kAcctOrder];
    [df synchronize];
}

static NSString *AcctUserName(NSDictionary *d) {
    NSString *v = NBS(d, @"username");
    if (!v.length) v = NBS(d, @"userName");
    if (!v.length) v = NBS(d, @"account");
    if (!v.length) v = NBS(d, @"telephone");
    if (!v.length) v = NBS(d, @"phone");
    if (!v.length) v = NBS(d, @"phoneNum");
    return v;
}

// 一条账号记录的存取键：userId 优先，其次用户名，最后 token
static NSString *AcctKeyOf(NSDictionary *r) {
    NSString *uid = NBS(r, @"userId");
    if (uid.length) return uid;
    NSString *un = AcctUserName(r);
    if (un.length) return [@"u:" stringByAppendingString:un];
    NSString *tk = NBS(r, @"token");
    if (tk.length) return [@"t:" stringByAppendingString:tk];
    return @"";
}

static NSDictionary *AcctGet(NSString *key) {
    if (!key.length) return nil;
    id d = [[NSUserDefaults standardUserDefaults] dictionaryForKey:AcctKeyFor(key)];
    return [d isKindOfClass:NSDictionary.class] ? d : nil;
}


// 旧版把全部账号塞在一个数组里，先搬过来；搬完就删旧键，之后永不再写数组
static void AcctMigrate(void) {
    NSUserDefaults *df = [NSUserDefaults standardUserDefaults];
    id old = [df arrayForKey:kAcctStore];
    if (![old isKindOfClass:NSArray.class]) return;
    NSMutableArray *o = AcctOrder();
    for (id x in old) {
        if (![x isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *r = x;
        NSString *k = AcctKeyOf(r);
        if (!k.length) continue;
        if (AcctGet(k)) continue;
        [df setObject:r forKey:AcctKeyFor(k)];
        if (![o containsObject:k]) [o addObject:k];
    }
    AcctSetOrder(o);
    [df removeObjectForKey:kAcctStore];
    [df synchronize];
}

static NSMutableArray *AcctList(void) {
    NSDictionary *all = [[NSUserDefaults standardUserDefaults] dictionaryRepresentation];
    NSMutableArray *out = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (NSString *k in AcctOrder()) {
        id d = all[AcctKeyFor(k)];
        if (![d isKindOfClass:NSDictionary.class]) continue;
        [out addObject:d];
        [seen addObject:k];
    }
    // 顺序表写坏、迁移漏项都不怕：直接扫存储，凡是存着的账号都补进来
    NSMutableArray *extra = [NSMutableArray array];
    for (NSString *key in all) {
        if (![key hasPrefix:@"nb.acc."]) continue;
        id d = all[key];
        if (![d isKindOfClass:NSDictionary.class]) continue;
        NSString *k = [key substringFromIndex:7];
        if ([seen containsObject:k]) continue;
        [out addObject:d];
        [extra addObject:k];
    }
    if (extra.count) {
        NSMutableArray *o = AcctOrder();
        for (NSString *k in extra) if (![o containsObject:k]) [o insertObject:k atIndex:0];
        AcctSetOrder(o);
    }
    NSMutableArray *dump = [NSMutableArray array];
    NSArray *ord = AcctOrder();
    for (NSString *k in ord) {
        NSDictionary *d = all[AcctKeyFor(k)];
        if (![d isKindOfClass:NSDictionary.class]) continue;
        [dump addObject:[NSString stringWithFormat:@"%@{%@/%@/%@}", k, NBS(d, @"userId"), AcctUserName(d), NBS(d, @"name")]];
    }
    return out;
}

// 写入/更新一个账号：只写自己这一格，绝不删除别人的记录
static void AcctSync(NSDictionary *u) {
    NSString *tk = NBS(u, @"token");
    if (!tk.length) return;
    NSString *uid = NBS(u, @"userId");
    NSString *un = AcctUserName(u);
    if (!uid.length && !un.length) return;
    NSMutableDictionary *rec = [NSMutableDictionary dictionary];
    if (uid.length) rec[@"userId"] = uid;
    rec[@"token"] = tk;
    rec[@"username"] = un;
    rec[@"name"] = NBS(u, @"name");
    rec[@"telephone"] = NBS(u, @"telephone");
    NSString *key = AcctKeyOf(rec);
    NSUserDefaults *df = [NSUserDefaults standardUserDefaults];
    [df setObject:rec forKey:AcctKeyFor(key)];
    // 老版本「用户名当键」留下的同一格，按明确映射搬走（只认 u:<同名>，不猜别的账号）
    if (uid.length && un.length) {
        NSString *legacy = [@"u:" stringByAppendingString:un];
        if (![legacy isEqualToString:key] && [df dictionaryForKey:AcctKeyFor(legacy)]) {
            [df removeObjectForKey:AcctKeyFor(legacy)];
            NSMutableArray *o0 = AcctOrder();
            [o0 removeObject:legacy];
            AcctSetOrder(o0);
        }
    }
    NSMutableArray *o = AcctOrder();
    if ([o containsObject:key]) [o removeObject:key];
    [o insertObject:key atIndex:0];
    AcctSetOrder(o);
    [df synchronize];
}

static void AcctDrop(NSString *key) {
    if (!key.length) return;
    NSUserDefaults *df = [NSUserDefaults standardUserDefaults];
    NSMutableArray *o = AcctOrder();
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *k in o) {
        NSDictionary *r = AcctGet(k);
        BOOL hit = [k isEqualToString:key];
        if (!hit && r) hit = [NBS(r, @"userId") isEqualToString:key] || [AcctUserName(r) isEqualToString:key];
        if (hit) [df removeObjectForKey:AcctKeyFor(k)];
        else [out addObject:k];
    }
    AcctSetOrder(out);
    [df synchronize];
}

// userId -> {u:用户名, n:昵称} 的映射：登录/切换时写入，是「这个 uid 到底是谁」的权威记录
static NSDictionary *AcctIdent(NSString *uid) {
    if (!uid.length) return @{};
    NSDictionary *m = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"nb.idmap"];
    id v = m[uid];
    if ([v isKindOfClass:NSDictionary.class]) return v;
    if ([v isKindOfClass:NSString.class]) return @{@"u": v};
    return @{};
}


static void AcctMapIdN(NSString *uid, NSString *username, NSString *name) {
    if (!uid.length) return;
    NSMutableDictionary *m = [[[NSUserDefaults standardUserDefaults] dictionaryForKey:@"nb.idmap"] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSMutableDictionary *e = [AcctIdent(uid) mutableCopy] ?: [NSMutableDictionary dictionary];
    if (username.length) e[@"u"] = username;
    if (name.length) e[@"n"] = name;
    if (!e.count) return;
    m[uid] = e;
    [[NSUserDefaults standardUserDefaults] setObject:m forKey:@"nb.idmap"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

static void AcctMapId(NSString *uid, NSString *username) { AcctMapIdN(uid, username, @""); }

// 结构上已不可能重复，保留空实现给老调用点
static void AcctDedupe(void) { }

// 自愈：只做迁移和「把当前登录账号写进去」，绝不删除任何一条
static void AcctRepair(void) {
    AcctMigrate();
    {
        NSDictionary *m = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"nb.idmap"];
        NSMutableDictionary *byName = [NSMutableDictionary dictionary];
        for (NSString *uid in m) {
            NSString *un3 = NBS(AcctIdent(uid), @"u");
            if (!un3.length) continue;
            NSMutableArray *a = byName[un3];
            if (!a) { a = [NSMutableArray array]; byName[un3] = a; }
            [a addObject:uid];
        }
        NSMutableDictionary *mm = [m mutableCopy];
        BOOL dirty = NO;
        for (NSString *un3 in byName) {
            NSArray *a = byName[un3];
            if (a.count < 2) continue;
            for (NSString *uid in a) [mm removeObjectForKey:uid];
            dirty = YES;
        }
        if (dirty) {
            [[NSUserDefaults standardUserDefaults] setObject:mm forKey:@"nb.idmap"];
            [[NSUserDefaults standardUserDefaults] synchronize];
        }
    }
    // 自愈：记录的 uid 决定了它到底是谁，用户名/昵称一律以 idmap 为准
    for (NSString *k in AcctOrder()) {
        NSMutableDictionary *r = [AcctGet(k) mutableCopy];
        NSString *uid = NBS(r, @"userId");
        if (!uid.length) continue;
        NSDictionary *idn = AcctIdent(uid);
        NSString *un2 = NBS(idn, @"u"), *nm2 = NBS(idn, @"n");
        if ((un2.length && ![NBS(r, @"username") isEqualToString:un2]) || (nm2.length && ![NBS(r, @"name") isEqualToString:nm2])) {
            if (un2.length) r[@"username"] = un2;
            if (nm2.length) r[@"name"] = nm2;
            AcctSync(r);
        }
    }
    NSDictionary *cu = UserInfo();
    NSString *tk = NBS(cu, @"token") ?: [[NSUserDefaults standardUserDefaults] stringForKey:@"nb.token"];
    if (!tk.length) return;
    NSMutableDictionary *u = [cu mutableCopy] ?: [NSMutableDictionary dictionary];
    u[@"token"] = tk;
    if (!NBS(u, @"userId").length && !AcctUserName(u).length) return;
    AcctMapIdN(NBS(u, @"userId"), AcctUserName(u), NBS(u, @"name"));
    AcctSync(u);
}


// token 属主（owner）是否就是这条记录对应的账号
static BOOL AcctMatchOwner(NSString *username, NSString *wantId, NSString *owner) {
    (void)username;
    if (!wantId.length || !owner.length) return YES;
    return [wantId isEqualToString:owner];
}

static BOOL gQuietAuth = NO;

// 无 cookie 的独立会话。系统共享会话会把服务端 Set-Cookie 的登录态自动带回，
// 服务端在缺 token 头时就靠这个 cookie 认人 —— 于是「取验证码」拿回的验证码 token
// 其实是当前会话 token，新登录必然被绑到旧账号上。登录链路的请求一律走这里。
static NSURLSession *NBCleanSession(void) {
    static NSURLSession *sess;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *c = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        c.HTTPCookieStorage = nil;
        c.HTTPShouldSetCookies = NO;
        c.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        c.timeoutIntervalForRequest = 25;
        sess = [NSURLSession sessionWithConfiguration:c];
    });
    return sess;
}

@implementation API

+ (NSString *)token {
    NSUserDefaults *df = [NSUserDefaults standardUserDefaults];
    NSString *t = NBS(UserInfo(), @"token");
    if (t.length) return t;
    return [df stringForKey:@"nb.token"] ?: @"";
}

+ (void)setToken:(NSString *)t {
    NSMutableDictionary *m = [UserInfo() mutableCopy] ?: [NSMutableDictionary dictionary];
    if (t.length) m[@"token"] = t; else [m removeObjectForKey:@"token"];
    SetUserInfo(m);
    NSUserDefaults *df = [NSUserDefaults standardUserDefaults];
    if (t.length) [df setObject:t forKey:@"nb.token"]; else [df removeObjectForKey:@"nb.token"];
    [df synchronize];
}

+ (void)req:(NSString *)path method:(NSString *)method body:(id)body done:(void (^)(id json, NSError *err))done {
    [self req:path method:method body:body token:nil done:done];
}

+ (void)req:(NSString *)path method:(NSString *)method body:(id)body token:(NSString *)tkOverride done:(void (^)(id json, NSError *err))done {
    [self req:path method:method body:body token:tkOverride clean:NO done:done];
}

// clean=YES：不读也不写系统 cookie，登录链路专用
+ (void)req:(NSString *)path method:(NSString *)method body:(id)body token:(NSString *)tkOverride clean:(BOOL)clean done:(void (^)(id json, NSError *err))done {
    NSString *full = [path hasPrefix:@"http"] ? path : [kApiBase stringByAppendingString:path];
    NSURL *u = [NSURL URLWithString:full];
    if (!u) { if (done) done(nil, [NSError errorWithDomain:@"api" code:-1 userInfo:@{NSLocalizedDescriptionKey:@"地址错误"}]); return; }
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:u];
    r.HTTPMethod = method ?: @"GET";
    r.timeoutInterval = 25;
    [r setValue:kProject forHTTPHeaderField:@"project"];
    [r setValue:[[NSUUID UUID] UUIDString] forHTTPHeaderField:@"ReqId"];
    // 登录类请求必须显式给 token（图形验证码 token）；给 kNoToken 就完全不带头，
    // 绝不能回退到当前会话 token，否则服务端会把新登录绑到旧会话上（串号根因）
    NSString *tk = [tkOverride isEqualToString:@"__none__"] ? @"" : (tkOverride.length ? tkOverride : [self token]);
    NSString *usedTk = [tk copy];
    if (tk.length) [r setValue:tk forHTTPHeaderField:@"token"];
    if (body) {
        r.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
        [r setValue:@"application/json;charset=UTF-8" forHTTPHeaderField:@"Content-Type"];
    }
    NSURLSessionDataTask *t = [NBCleanSession() dataTaskWithRequest:r
        completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (e) { if (done) done(nil, e); return; }
            id j = d.length ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
            if (![j isKindOfClass:NSDictionary.class]) {
                if (done) done(nil, [NSError errorWithDomain:@"api" code:-1 userInfo:@{NSLocalizedDescriptionKey:@"返回异常"}]);
                return;
            }
            if (NBI(j,@"code") == -2) {
                // 只有「当前 token」被判失效才登出：切换账号时旧 token 的 -2 不能把人踢下线
                BOOL cur = [usedTk isEqualToString:[self token]];
                if (cur && !gQuietAuth) [[NSNotificationCenter defaultCenter] postNotificationName:@"NBLogout" object:nil];
                if (done) done(j, nil);
                return;
            }
            if (done) done(j, nil);
        });
    }];
    [t resume];
}

+ (void)get:(NSString *)p done:(void (^)(id, NSError *))done { [self req:p method:@"GET" body:nil done:done]; }
// 完全不带 token 的 GET：图形验证码专用，避免服务端把当前会话 token 当成验证码 token 回吐
+ (void)getFresh:(NSString *)p done:(void (^)(id, NSError *))done { [self req:p method:@"GET" body:nil token:@"__none__" clean:YES done:done]; }

// 静默请求：即使掉登录也不触发全局登出，用于后台保活
+ (void)silentPost:(NSString *)p body:(id)b done:(void (^)(id, NSError *))done {
    BOOL o = gQuietAuth;
    gQuietAuth = YES;
    [self post:p body:b done:^(id j, NSError *e) { gQuietAuth = o; if (done) done(j, e); }];
}
+ (void)post:(NSString *)p body:(id)b done:(void (^)(id, NSError *))done { [self req:p method:@"POST" body:b done:done]; }
+ (void)post:(NSString *)p body:(id)b token:(NSString *)tk done:(void (^)(id, NSError *))done { [self req:p method:@"POST" body:b token:tk done:done]; }
// 登录链路专用：不带 cookie，绝不把新登录绑到旧会话上
+ (void)postLogin:(NSString *)p body:(id)b token:(NSString *)tk done:(void (^)(id, NSError *))done {
    [self req:p method:@"POST" body:b token:(tk.length ? tk : @"__none__") clean:YES done:done];
}
+ (void)postLogin:(NSString *)p body:(id)b done:(void (^)(id, NSError *))done {
    [self postLogin:p body:b token:nil done:done];
}

// 表单提交（部分老接口只吃 x-www-form-urlencoded）
// 校验 token 属于哪个用户：ok=token 有效，owner=该 token 的用户 id（无流水时为空串）
+ (void)verify:(NSString *)tk done:(void (^)(BOOL ok, NSString *owner))done {
    if (!tk.length) { if (done) done(NO, @""); return; }
    // 先按 curl 的方式（只带 token 头、不带 cookie）校验；拿不到结果再退回带 cookie 的老路子
    [self verifyTry:tk attempt:0 clean:YES done:^(BOOL ok, NSString *owner) {
        if (ok) { if (done) done(YES, owner); return; }
        [self verifyTry:tk attempt:0 clean:NO done:done];
    }];
}

+ (void)verifyTry:(NSString *)tk attempt:(NSInteger)n clean:(BOOL)clean done:(void (^)(BOOL ok, NSString *owner))done {
    BOOL oldQuiet = gQuietAuth;
    gQuietAuth = YES;
    [self req:@"integralController/wapreq/myIntegralRecords" method:@"POST" body:@{@"pageNo": @1, @"pageSize": @1} token:tk clean:clean done:^(id json, NSError *e) {
        gQuietAuth = oldQuiet;
        if (NBI(json, @"code") == 1) {
            NSArray *l = NBA(NBV(NBV(json, @"data"), @"list"));
            NSString *owner = l.count ? NBS(l[0], @"userId") : @"";
            if (done) done(YES, owner);
            return;
        }
        if (n < 1) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [self verifyTry:tk attempt:n + 1 clean:clean done:done];
            });
            return;
        }
        if (done) done(NO, @"");
    }];
}

+ (void)postForm:(NSString *)p body:(NSDictionary *)b done:(void (^)(id, NSError *))done {
    NSString *full = [kApiBase stringByAppendingString:p];
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:full]];
    r.HTTPMethod = @"POST";
    r.timeoutInterval = 25;
    [r setValue:kProject forHTTPHeaderField:@"project"];
    [r setValue:[[NSUUID UUID] UUIDString] forHTTPHeaderField:@"ReqId"];
    NSString *tk = [self token];
    if (tk.length) [r setValue:tk forHTTPHeaderField:@"token"];
    [r setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
    NSMutableArray *pairs = [NSMutableArray array];
    for (NSString *k in b) {
        id v = b[k];
        NSString *s = [v isKindOfClass:NSString.class] ? v : [v description];
        [pairs addObject:[NSString stringWithFormat:@"%@=%@", k, [s stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"]]]];
    }
    r.HTTPBody = [[pairs componentsJoinedByString:@"&"] dataUsingEncoding:NSUTF8StringEncoding];
    NSURLSessionDataTask *t = [NBCleanSession() dataTaskWithRequest:r
        completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (e) { if (done) done(nil, e); return; }
            id j = d.length ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
            if (![j isKindOfClass:NSDictionary.class]) {
                if (done) done(nil, [NSError errorWithDomain:@"api" code:-1 userInfo:@{NSLocalizedDescriptionKey:@"返回异常"}]);
                return;
            }
            if (NBI(j, @"code") == -2) {
                [[NSNotificationCenter defaultCenter] postNotificationName:@"NBLogout" object:nil];
                if (done) done(j, nil);
                return;
            }
            if (done) done(j, nil);
        });
    }];
    [t resume];
}

@end

#pragma mark - 会话指纹

// 当前「谁登录着」的唯一指纹：token + userId。请求回来若指纹变了，说明期间切过号，旧响应必须丢弃
static NSString *SessKey(void) {
    return [NSString stringWithFormat:@"%@|%@", API.token, NBS(UserInfo(), @"userId")];
}

#pragma mark - 登录

static void ShowLoginPwdSheet(UIViewController *from, NSInteger mode, NSString *acct, void (^onDone)(NSString *, NSString *));

@interface LoginVC : UIViewController <UITextFieldDelegate>
@property (nonatomic, assign) NSInteger mode; // 0 短信 1 密码
@property (nonatomic, assign) BOOL modalMode;  // 从切换账号处弹起，可取消
@end

@implementation LoginVC {
    UIScrollView *_sv;
    UISegmentedControl *_seg;
    UITextField *_phone, *_code, *_acct, *_pwd, *_imgCode;
    UILabel *_pwdMask;
    UIButton *_eye;
    BOOL _pwdShown;
    UIButton *_sendBtn;
    NBGlassButton *_loginBtn;
    UIImageView *_captcha;
    UILabel *_tip;
    UIView *_smsBox, *_pwdBox;
    NSInteger _count;
    NSTimer *_timer;
    UIButton *_pickBtn;
    UIButton *_forgotBtn;
    NSString *_captchaURL, *_captchaToken, *_prevToken;
    BOOL _capRetry;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = _modalMode ? CPanel() : CGroupBG();
    _mode = 0;

    _sv = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    _sv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _sv.alwaysBounceVertical = YES;
    [self.view addSubview:_sv];

    CGFloat w = UIScreen.mainScreen.bounds.size.width;

    UIImageView *logo = [[UIImageView alloc] initWithFrame:CGRectMake((w - 76) / 2, 94, 76, 76)];
    logo.image = [UIImage imageNamed:@"logo256"];
    logo.contentMode = UIViewContentModeScaleAspectFit;
    logo.layer.shadowColor = UIColor.blackColor.CGColor;
    logo.layer.shadowOpacity = 0.10;
    logo.layer.shadowRadius = 10;
    logo.layer.shadowOffset = CGSizeMake(0, 5);
    [_sv addSubview:logo];

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(0, 182, w, 34)];
    title.text = @"记事本助手";
    title.font = F(28, UIFontWeightBold);
    title.textAlignment = NSTextAlignmentCenter;
    title.textColor = CLabel();
    [_sv addSubview:title];

    _seg = [[UISegmentedControl alloc] initWithItems:@[@"短信登录", @"密码登录"]];
    _seg.frame = CGRectMake(24, 246, w - 48, 34);
    _seg.selectedSegmentIndex = 0;
    [_seg addTarget:self action:@selector(segChanged) forControlEvents:UIControlEventValueChanged];
    [_sv addSubview:_seg];

    _smsBox = [self box:CGRectMake(24, 300, w - 48, 108)];
    _phone = [self fieldIn:_smsBox y:6 placeholder:@"手机号" keyboard:UIKeyboardTypeNumberPad];
    _phone.frame = CGRectMake(16, 6, w - 48 - 32, 44);
    _phone.keyboardType = UIKeyboardTypeNumberPad;
    _phone.textContentType = UITextContentTypeTelephoneNumber;

    _code = [self fieldIn:_smsBox y:58 placeholder:@"短信验证码" keyboard:UIKeyboardTypeNumberPad];
    _code.frame = CGRectMake(16, 58, w - 48 - 140, 44);
    _code.textContentType = UITextContentTypeOneTimeCode;

    _sendBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    _sendBtn.frame = CGRectMake(w - 48 - 132, 58, 116, 44);
    [_sendBtn setTitle:@"获取验证码" forState:UIControlStateNormal];
    _sendBtn.titleLabel.font = F(14, UIFontWeightSemibold);
    [_sendBtn setTitleColor:CBlue() forState:UIControlStateNormal];
    [_sendBtn addTarget:self action:@selector(sendCode) forControlEvents:UIControlEventTouchUpInside];
    [_smsBox addSubview:_sendBtn];
    [self hair:_smsBox y:52 width:w - 48];

    _pwdBox = [self box:CGRectMake(24, 300, w - 48, 168)];
    _pwdBox.hidden = YES;
    _acct = [[UITextField alloc] initWithFrame:CGRectMake(16, 6, w - 80, 44)];
    _acct.placeholder = @"账号";
    _acct.font = F(16, UIFontWeightRegular);
    _acct.keyboardType = UIKeyboardTypeNumberPad;
    _acct.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _acct.autocorrectionType = UITextAutocorrectionTypeNo;
    _acct.spellCheckingType = UITextSpellCheckingTypeNo;
    _acct.textContentType = UITextContentTypeUsername;
    NSString *pf = [[NSUserDefaults standardUserDefaults] stringForKey:@"nb.prefill"];
    BOOL pfPwd = NO;
    if (pf.length) {
        _acct.text = pf;
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"nb.prefill"];
        pfPwd = YES;
    }
    [_pwdBox addSubview:_acct];
    [self hair:_pwdBox y:52 width:w - 48];

    UIFont *mf = [UIFont monospacedSystemFontOfSize:16 weight:UIFontWeightRegular];
    _pwdMask = [[UILabel alloc] initWithFrame:CGRectMake(16, 58, w - 80, 44)];
    _pwdMask.font = mf;
    _pwdMask.textColor = UIColor.labelColor;
    _pwdMask.userInteractionEnabled = NO;
    _pwdMask.hidden = YES;
    [_pwdBox addSubview:_pwdMask];
    _pwd = [[UITextField alloc] initWithFrame:CGRectMake(16, 58, w - 124, 44)];
    _pwd.attributedPlaceholder = [[NSAttributedString alloc] initWithString:@"密码" attributes:@{NSForegroundColorAttributeName: CLabel3(), NSFontAttributeName: mf}];
    _pwd.font = mf;
    _pwd.textColor = UIColor.labelColor;
    _pwd.secureTextEntry = YES;
    _pwd.keyboardType = UIKeyboardTypeASCIICapable;
    _pwd.backgroundColor = UIColor.clearColor;
    _pwd.tintColor = CBlue();
    _pwd.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _pwd.autocorrectionType = UITextAutocorrectionTypeNo;
    _pwd.spellCheckingType = UITextSpellCheckingTypeNo;
    _pwd.textContentType = UITextContentTypePassword;
    [_pwd addTarget:self action:@selector(pwdChanged) forControlEvents:UIControlEventEditingChanged];
    [_pwdBox addSubview:_pwd];

    _eye = [UIButton buttonWithType:UIButtonTypeSystem];
    _eye.frame = CGRectMake(w - 48 - 54, 58, 44, 44);
    _eye.tintColor = CLabel2();
    _eye.hidden = YES;
    [_eye setImage:[UIImage systemImageNamed:@"eye"] forState:UIControlStateNormal];
    [_eye addTarget:self action:@selector(toggleEye) forControlEvents:UIControlEventTouchUpInside];
    [_pwdBox addSubview:_eye];
    [self hair:_pwdBox y:104 width:w - 48];

    _imgCode = [[UITextField alloc] initWithFrame:CGRectMake(16, 112, w - 48 - 200, 44)];
    _imgCode.placeholder = @"图形验证码";
    _imgCode.font = F(16, UIFontWeightRegular);
    // 验证码永远是英文字母+数字：直接拉英文键盘，并关掉联想、自动更正、智能标点
    _imgCode.keyboardType = UIKeyboardTypeASCIICapable;
    _imgCode.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _imgCode.autocorrectionType = UITextAutocorrectionTypeNo;
    _imgCode.spellCheckingType = UITextSpellCheckingTypeNo;
    _imgCode.smartQuotesType = UITextSmartQuotesTypeNo;
    _imgCode.smartDashesType = UITextSmartDashesTypeNo;
    _imgCode.smartInsertDeleteType = UITextSmartInsertDeleteTypeNo;
    _imgCode.textContentType = @"";
    [_pwdBox addSubview:_imgCode];

    _captcha = [[UIImageView alloc] initWithFrame:CGRectMake(w - 48 - 180, 108, 168, 56)];
    _captcha.contentMode = UIViewContentModeScaleAspectFit;
    _captcha.backgroundColor = CPanel();
    _captcha.layer.cornerRadius = 8;
    _captcha.layer.masksToBounds = YES;
    _captcha.userInteractionEnabled = YES;
    [_captcha addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(loadCaptcha)]];
    [_pwdBox addSubview:_captcha];

    [_sv addSubview:_smsBox];
    [_sv addSubview:_pwdBox];

    _loginBtn = [[NBGlassButton alloc] initWithTitle:@"登录" primary:YES target:self action:@selector(doLogin)];
    _loginBtn.frame = CGRectMake(24, 430, w - 48, 50);
    [_sv addSubview:_loginBtn];

    _forgotBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [_forgotBtn setTitle:@"忘记登录密码？" forState:UIControlStateNormal];
    [_forgotBtn setTitleColor:CBlue() forState:UIControlStateNormal];
    _forgotBtn.titleLabel.font = F(13, UIFontWeightRegular);
    _forgotBtn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentRight;
    [_forgotBtn addTarget:self action:@selector(forgotPwd) forControlEvents:UIControlEventTouchUpInside];
    _forgotBtn.hidden = YES;
    [_sv addSubview:_forgotBtn];

    _tip = [[UILabel alloc] initWithFrame:CGRectMake(24, 494, w - 48, 40)];
    _tip.font = F(13, UIFontWeightRegular);
    _tip.textColor = DY(200,60,60, 255,110,110);
    _tip.numberOfLines = 0;
    _tip.textAlignment = NSTextAlignmentCenter;
    [_sv addSubview:_tip];

    _pickBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [_pickBtn setTitle:@"选择已登录账号" forState:UIControlStateNormal];
    [_pickBtn setTitleColor:CLabel2() forState:UIControlStateNormal];
    _pickBtn.titleLabel.font = F(13, UIFontWeightRegular);
    [_pickBtn addTarget:self action:@selector(pickSaved) forControlEvents:UIControlEventTouchUpInside];
    [_sv addSubview:_pickBtn];

    for (UITextField *f in @[_phone, _code, _acct, _pwd, _imgCode]) f.delegate = self;
    _sv.contentSize = CGSizeMake(w, 640);
    if (!pfPwd && !_modalMode) {
        // 优先带出最近用过的那个账号的密码
        NSString *want = nil;
        for (NSString *k in AcctOrder()) {
            NSString *u = AcctUserName(AcctGet(k));
            if (u.length && KcGet(u).length) { want = u; break; }
        }
        if (!want.length) for (NSString *a in KcAccounts()) if (KcGet(a).length) { want = a; break; }
        if (want.length) {
            _acct.text = want;
            _pwd.text = KcGet(want) ?: @"";
            _seg.selectedSegmentIndex = 1;
            [self segChanged];
            [self pwdChanged];
        }
    }
    if (pfPwd) { _seg.selectedSegmentIndex = 1; [self segChanged]; }
    [self loadCaptcha];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(kbChange:) name:UIKeyboardWillChangeFrameNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(kbHide:) name:UIKeyboardWillHideNotification object:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)kbChange:(NSNotification *)n {
    UIWindow *win = self.view.window;
    if (!win) return;
    CGRect fr = [n.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect me = [self.view.superview convertRect:self.view.frame toView:win];
    CGFloat overlap = MAX(0, CGRectGetMaxY(me) - fr.origin.y);
    _sv.contentInset = UIEdgeInsetsMake(0, 0, overlap, 0);
    _sv.scrollIndicatorInsets = _sv.contentInset;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.06 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self scrollActive];
    });
}

- (void)kbHide:(NSNotification *)n {
    _sv.contentInset = UIEdgeInsetsZero;
    _sv.scrollIndicatorInsets = UIEdgeInsetsZero;
}

- (BOOL)textFieldShouldReturn:(UITextField *)f {
    if (_mode == 1 && f == _acct) { [_pwd becomeFirstResponder]; return YES; }
    [f resignFirstResponder];
    [self doLogin];
    return YES;
}

- (void)scrollActive {
    UITextField *f = nil;
    for (UITextField *x in @[_phone, _code, _acct, _pwd, _imgCode]) if (x.isFirstResponder) { f = x; break; }
    if (!f) return;
    CGRect r = [f convertRect:f.bounds toView:_sv];
    r = CGRectInset(r, 0, -16);
    [_sv scrollRectToVisible:r animated:YES];
}

- (UIView *)box:(CGRect)r {
    UIView *v = [[UIView alloc] initWithFrame:r];
    v.backgroundColor = CField();
    v.layer.cornerRadius = 14;
    v.layer.cornerCurve = kCACornerCurveContinuous;
    return v;
}

- (UITextField *)fieldIn:(UIView *)box y:(CGFloat)y placeholder:(NSString *)p keyboard:(UIKeyboardType)kb {
    UITextField *t = [[UITextField alloc] initWithFrame:CGRectMake(16, y, box.bounds.size.width - 32, 44)];
    t.placeholder = p;
    t.font = F(16, UIFontWeightRegular);
    t.keyboardType = kb;
    t.autocorrectionType = UITextAutocorrectionTypeNo;
    [box addSubview:t];
    return t;
}

- (void)hair:(UIView *)box y:(CGFloat)y width:(CGFloat)w {
    UIView *l = [[UIView alloc] initWithFrame:CGRectMake(16, y, w - 32, 0.5)];
    l.backgroundColor = [UIColor colorWithWhite:1 alpha:0.10];
    [box addSubview:l];
}

- (void)pwdChanged {
    NSUInteger n = _pwd.text.length;
    _pwdMask.hidden = YES;
    _eye.hidden = n == 0;
}

- (void)toggleEye {
    _pwdShown = !_pwdShown;
    NSString *keep = _pwd.text;
    _pwd.secureTextEntry = !_pwdShown;
    _pwd.text = keep;
    _pwd.font = [UIFont monospacedSystemFontOfSize:16 weight:UIFontWeightRegular];
    [_eye setImage:[UIImage systemImageNamed:(_pwdShown ? @"eye.slash" : @"eye")] forState:UIControlStateNormal];
    [self pwdChanged];
    [_pwd becomeFirstResponder];
    UITextPosition *end = _pwd.endOfDocument;
    _pwd.selectedTextRange = [_pwd textRangeFromPosition:end toPosition:end];
}

- (UIViewController *)sheetRoot {
    UIViewController *r = self;
    while (r.parentViewController) r = r.parentViewController;
    return r;
}

- (void)closeModal {
    UIViewController *r = [self sheetRoot];
    UIViewController *p = r.presentingViewController;
    if (p) [p dismissViewControllerAnimated:YES completion:nil];
}

- (void)segChanged {
    _mode = _seg.selectedSegmentIndex;
    CGFloat w = UIScreen.mainScreen.bounds.size.width;
    CGFloat h = (_mode == 1) ? 168 : 108;
    _smsBox.hidden = _mode != 0;
    _pwdBox.hidden = _mode != 1;
    _sendBtn.hidden = _mode != 0;
    _smsBox.frame = CGRectMake(24, 300, w - 48, 108);
    _pwdBox.frame = CGRectMake(24, 300, w - 48, 168);
    _loginBtn.frame = CGRectMake(24, 300 + h + 26, w - 48, 50);
    _forgotBtn.hidden = (_mode != 1);
    CGFloat tipY;
    if (_mode == 1) {
        _forgotBtn.frame = CGRectMake(24, CGRectGetMaxY(_loginBtn.frame) + 4, w - 48, 30);
        tipY = CGRectGetMaxY(_forgotBtn.frame) + 4;
    } else {
        tipY = CGRectGetMaxY(_loginBtn.frame) + 12;
    }
    _tip.frame = CGRectMake(24, tipY, w - 48, 40);
    _pickBtn.frame = CGRectMake(24, CGRectGetMaxY(_tip.frame) + 16, w - 48, 30);
    _sv.contentSize = CGSizeMake(w, CGRectGetMaxY(_pickBtn.frame) + 140);
    _tip.text = @"";
    _eye.hidden = (_mode != 1) || _pwd.text.length == 0;
}

- (void)forgotPwd {
    NSString *acc = [_acct.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] ?: @"";
    __weak typeof(self) ws = self;
    ShowLoginPwdSheet(self, 1, acc, ^(NSString *na, NSString *np) {
        LoginVC *s = ws;
        if (!s) return;
        if (na.length) s->_acct.text = na;
        s->_pwd.text = np ?: @"";
        s->_seg.selectedSegmentIndex = 1;
        [s segChanged];
        [s pwdChanged];
        s->_tip.textColor = CBlue();
        s->_tip.text = @"密码已重置，请用新密码登录";
        [s loadCaptcha];
        NTToast(@"密码已重置，请用新密码登录");
    });
}

- (void)pickSaved {
    NSArray *l = AcctList();
    if (!l.count) { NTToast(@"还没有保存过的账号"); return; }
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"选择已登录账号" message:@"点一下可直接进入，过期则需重输密码" preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSDictionary *it in l) {
        NSString *nm = NBS(it, @"name");
        if (!nm.length) nm = @"未命名";
        NSString *acc = NBS(it, @"username");
        if (!acc.length) acc = NBS(it, @"telephone");
        NSString *t = acc.length ? [NSString stringWithFormat:@"%@（%@）", nm, acc] : nm;
        [ac addAction:[UIAlertAction actionWithTitle:t style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){ [self useAccount:it]; }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    ac.popoverPresentationController.sourceView = _pickBtn;
    ac.popoverPresentationController.sourceRect = _pickBtn.bounds;
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)useAccount:(NSDictionary *)it {
    NSString *acc = NBS(it, @"username");
    if (!acc.length) acc = NBS(it, @"telephone");
    if (acc.length) _acct.text = acc;
    if (_seg.selectedSegmentIndex != 1) { _seg.selectedSegmentIndex = 1; [self segChanged]; }
    NSString *kp = KcGet(acc);
    if (kp.length) { _pwd.text = kp; [self pwdChanged]; }
    NSString *tk = NBS(it, @"token");
    if (!tk.length) { NTToast(@"请输入密码登录"); return; }
    NSString *un = NBS(it, @"username");
    NSString *want = NBS(it, @"userId");
    NSString *sk1 = SessKey();
    [API verify:tk done:^(BOOL ok, NSString *owner) {
        if (![sk1 isEqualToString:SessKey()]) return;
        if (!ok) { NTToast(@"该账号已过期，请输入密码"); return; }
        if (!AcctMatchOwner(un, want, owner)) {
            // 只提示，绝不再删记录：删一次就少一个号
            NTToast(@"该账号登录已失效，请重新登录");
            return;
        }
        NSMutableDictionary *u = [it mutableCopy];
        if (owner.length) u[@"userId"] = owner;
        u[@"username"] = un.length ? un : acc;
        SetSession(u, tk);
        AcctMapIdN(owner, u[@"username"], NBS(u, @"name"));
        AcctSync(u);
        [[NSUserDefaults standardUserDefaults] synchronize];
        [[NSURLCache sharedURLCache] removeAllCachedResponses];
        [[NSNotificationCenter defaultCenter] postNotificationName:@"NBLogin" object:nil];
    }];
}

- (void)loadCaptcha {
    [API getFresh:@"login/getImageCode" done:^(id json, NSError *e) {
        if (NBI(json,@"code") != 1) return;
        NSString *u = NBS(json[@"data"],@"url");
        if (!u.length) return;
        self->_captchaURL = u;
        self->_captchaToken = NBS(json[@"data"],@"token");
        if (self->_captchaToken.length && [self->_captchaToken isEqualToString:API.token] && !self->_capRetry) {
            self->_capRetry = YES;
            // 极端情况：验证码 token 和会话 token 撞了，这张验证码不能用，重取一次
            self->_captchaToken = nil;
            [self loadCaptcha];
            return;
        }
        NSString *full = [u hasPrefix:@"http"] ? u : SignedURL(u);
        dispatch_async(dispatch_get_global_queue(0, 0), ^{
            NSData *d = [NSData dataWithContentsOfURL:[NSURL URLWithString:full]];
            UIImage *img = d ? [UIImage imageWithData:d] : nil;
            dispatch_async(dispatch_get_main_queue(), ^{ self->_captcha.image = img; });
        });
    }];
}

- (void)sendCode {
    NSString *p = [_phone.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (p.length != 11) { _tip.text = @"请输入 11 位手机号"; return; }
    _sendBtn.enabled = NO;
    _tip.text = @"";
    [API postLogin:@"login/sendSmsCode" body:@{@"phoneNum": RSAEncrypt(p)} done:^(id json, NSError *e) {
        NSInteger code = NBI(json,@"code");
        if (code == 1) {
            NTToast(@"验证码已发送");
            self->_count = 60;
            self->_timer = [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *t){
                self->_count--;
                [self->_sendBtn setTitle:[NSString stringWithFormat:@"%ldS", (long)self->_count] forState:UIControlStateNormal];
                if (self->_count <= 0) { [t invalidate]; [self->_sendBtn setTitle:@"获取验证码" forState:UIControlStateNormal]; self->_sendBtn.enabled = YES; }
            }];
        } else {
            self->_sendBtn.enabled = YES;
            self->_tip.text = NBS(json,@"message").length ? NBS(json,@"message") : @"发送失败";
        }
    }];
}

- (void)doLogin {
    _tip.text = @"";
    _loginBtn.enabled = NO;
    if (_mode == 0) {
        NSString *p = [_phone.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        NSString *c = [_code.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (p.length != 11) { _tip.text = @"请输入 11 位手机号"; _loginBtn.enabled = YES; return; }
        if (c.length < 4) { _tip.text = @"请输入短信验证码"; _loginBtn.enabled = YES; return; }
        [API postLogin:@"login/wapLogin" body:@{@"encType":@2, @"phoneNum": RSAEncrypt(p), @"smsCode": c} token:nil done:^(id json, NSError *e){ [self finish:json error:e]; }];
    } else {
        NSString *a = [_acct.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        NSString *pw = _pwd.text ?: @"";
        NSString *ic = [_imgCode.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!a.length) { _tip.text = @"请输入账号"; _loginBtn.enabled = YES; return; }
        if (!pw.length) { _tip.text = @"请输入密码"; _loginBtn.enabled = YES; return; }
        if (!ic.length) { _tip.text = @"请输入图形验证码"; _loginBtn.enabled = YES; return; }
        if (!_captchaToken.length) {
            _imgCode.text = @"";
            [self loadCaptcha];
            _tip.text = @"验证码已刷新，请重新输入";
            _loginBtn.enabled = YES;
            return;
        }
        [API postLogin:@"login/wapLogin" body:@{@"encType":@2, @"username": RSAEncrypt(a), @"password": RSAEncrypt(pw), @"imageCode": ic} token:_captchaToken done:^(id json, NSError *e){ [self finish:json error:e]; }];
    }
}

- (void)finish:(id)json error:(NSError *)e {
    _loginBtn.enabled = YES;
    if (e) { _tip.text = e.localizedDescription; return; }
    if (NBI(json,@"code") != 1) {
        _tip.text = NBS(json,@"message").length ? NBS(json,@"message") : @"登录失败";
        if (_mode == 1) {
            _imgCode.text = @"";
            [self loadCaptcha];
        }
        return;
    }
    NSDictionary *d = NBD(json[@"data"]);
    if (![d isKindOfClass:NSDictionary.class]) { _tip.text = @"返回异常"; return; }
    NSString *tk = NBS(d, @"token");
    if (!tk.length) { _tip.text = @"登录返回异常"; return; }
    NSMutableDictionary *su = [d mutableCopy];
    su[@"token"] = tk;
    NSString *un = AcctUserName(su);
    if (un.length && !NBS(su, @"username").length) su[@"username"] = un;
    NSString *respUid = NBS(su, @"userId");
    // 落库前先用 token 反查属主：服务端如果把这个 token 认成别人，说明这次登录根本没换成号，
    // 直接中止，绝不写进任何账号格子里（串号 + 覆盖别人记录的唯一来源）
    [API verify:tk done:^(BOOL ok, NSString *owner) {
        if (owner.length && respUid.length && ![owner isEqualToString:respUid]) {
            self->_imgCode.text = @"";
            [self loadCaptcha];
            self->_tip.text = @"登录状态异常，请重新输入验证码";
            return;
        }
        [self commitLogin:su tk:tk];
    }];
}

- (void)commitLogin:(NSDictionary *)su tk:(NSString *)tk {
    // 换号成功：把旧会话留下的 cookie 全部清掉，避免下次请求又被系统会话带回旧身份
    NSHTTPCookieStorage *cs = [NSHTTPCookieStorage sharedHTTPCookieStorage];
    for (NSHTTPCookie *ck in cs.cookies.copy) [cs deleteCookie:ck];
    if (_mode == 1) {
        NSString *acc = AcctUserName(su);
        if (!acc.length) acc = [_acct.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        KcSave(acc, _pwd.text);
    }
    SetSession(su, tk);
    // 短信登录用的就是用户亲手输的完整号，先把这份真号记下来，后面界面不用再看服务端的脱敏串
    NSString *typed = _mode == 0 ? _phone.text : @"";   // 只认短信登录：密码登录的工号也常是 11 位，不能当手机号
    typed = [typed stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (typed.length == 11) NBPhoneSave(typed);
    AcctMapIdN(NBS(su, @"userId"), AcctUserName(su), NBS(su, @"name"));
    AcctSync(su);
    [[NSUserDefaults standardUserDefaults] synchronize];
    if (_modalMode) {
        UIViewController *r = [self sheetRoot];
        UIViewController *p = r.presentingViewController;
        if (p) [p dismissViewControllerAnimated:NO completion:nil];
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:@"NBLogin" object:nil];
}

@end

// 登录浮窗：从底部上浮的面板，没有下拉手势，只能点左上角圆形 × 关闭
@interface LoginSheet : UIViewController
@end

@implementation LoginSheet {
    LoginVC *_login;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        self.modalPresentationStyle = UIModalPresentationPageSheet;
        self.modalTransitionStyle = UIModalTransitionStyleCoverVertical;
        UISheetPresentationController *sc = self.sheetPresentationController;
        CGFloat h = MIN(760.0, UIScreen.mainScreen.bounds.size.height - 80);
        if (@available(iOS 16.0, *)) {
            sc.detents = @[[UISheetPresentationControllerDetent customDetentWithIdentifier:@"nbLogin"
                resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> ctx) { return h; }]];
        } else {
            sc.detents = @[UISheetPresentationControllerDetent.largeDetent];
        }
        sc.prefersGrabberVisible = YES;
        sc.preferredCornerRadius = 24;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = CPanel();

    _login = [LoginVC new];
    _login.modalMode = YES;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:_login];
    nav.view.frame = self.view.bounds;
    nav.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    nav.view.backgroundColor = UIColor.clearColor;
    UINavigationBarAppearance *ap = [[UINavigationBarAppearance alloc] init];
    [ap configureWithTransparentBackground];
    nav.navigationBar.standardAppearance = ap;
    nav.navigationBar.scrollEdgeAppearance = ap;
    nav.navigationBar.compactAppearance = ap;
    _login.navigationItem.title = @"";
    _login.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
        initWithImage:[UIImage systemImageNamed:@"xmark"]
                style:UIBarButtonItemStylePlain
               target:_login
               action:@selector(closeModal)];
    [self addChildViewController:nav];
    [self.view addSubview:nav.view];
    [nav didMoveToParentViewController:self];
}

@end

static void ShowLoginSheet(UIViewController *from) {
    if (!from) return;
    LoginSheet *sh = [LoginSheet new];
    [from presentViewController:sh animated:YES completion:nil];
}


#pragma mark - 头条通用

static NSString *TypeName(NSInteger t) {
    switch (t) {
        case 1: return @"评论";
        case 2: return @"点赞";
        case 4: return @"分享";
        case 8: return @"评中评";
        case 16: return @"评中赞";
    }
    return @"头条";
}

static NSArray *TypeBits(NSInteger isType) {
    NSMutableArray *a = [NSMutableArray array];
    NSInteger all[5] = {1, 2, 4, 8, 16};
    for (int i = 0; i < 5; i++) if (isType & all[i]) [a addObject:@(all[i])];
    return a;
}

static BOOL DoneForType(NSDictionary *it, NSInteger t) {
    if (t == 1) return NBI(it, @"commentStatus") > 0;
    if (t == 2) return NBI(it, @"likeStatus") > 0;
    if (t == 4) return NBI(it, @"shareStatus") > 0;
    if (t == 8) return NBI(it, @"cincStatus") > 0;
    if (t == 16) return NBI(it, @"lincStatus") > 0;
    return NO;
}

static BOOL TaskAllDone(NSDictionary *it) {
    NSArray *b = TypeBits(NBI(it, @"isType"));
    if (!b.count) return NBI(it, @"finishFlag") == 1;
    for (NSNumber *n in b) if (!DoneForType(it, n.integerValue)) return NO;
    return YES;
}

static NSArray *PendingTypes(NSDictionary *it) {
    NSMutableArray *a = [NSMutableArray array];
    for (NSNumber *n in TypeBits(NBI(it, @"isType")))
        if (!DoneForType(it, n.integerValue)) [a addObject:n];
    return a;
}

static NSString *TaskTitle(NSDictionary *it) {
    NSString *s = NBS(it, @"shortTitle");
    if (s.length && NBI(it, @"releaseType") == 1) return s;
    s = NBS(it, @"title");
    return s.length ? s : @"未命名头条";
}

static NSString *Day10(NSString *s) { return s.length >= 10 ? [s substringToIndex:10] : @""; }

// 出处：优先看是不是专栏任务（subjectFlag==1，专栏名在 subjectName），
// 其余按 serviceId 区分 头条/主场/时事/视频，头条默认就是「推荐」栏目
static NSString *TaskPlaceName(NSDictionary *it) {
    if (NBI(it, @"subjectFlag") == 1) {
        NSString *s = NBS(it, @"subjectName");
        if (!s.length) s = NBS(it, @"columnName");
        return s.length ? [@"专栏 · " stringByAppendingString:s] : @"专栏";
    }
    NSString *col = NBS(it, @"columnName");
    if (!col.length) col = NBS(it, @"twoName");
    if (col.length) return col;
    NSString *sid = NBS(it, @"serviceId");
    if ([sid containsString:@"2"]) return @"主场";
    if ([sid containsString:@"3"]) return @"时事";
    if ([sid containsString:@"4"]) return @"视频";
    return @"推荐";
}

static NSString *FmtDay(NSDate *d) {
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"yyyy-MM-dd";
    return [f stringFromDate:d];
}

static NSArray *RangeTimes(NSString *filter, NSString *cs, NSString *ce) {
    NSDate *now = [NSDate date];
    if ([filter isEqualToString:@"custom"] && cs.length && ce.length)
        return @[[cs stringByAppendingString:@" 00:00:00"], [ce stringByAppendingString:@" 23:59:59"]];
    NSInteger n = 1;
    if ([filter isEqualToString:@"3"]) n = 3;
    else if ([filter isEqualToString:@"7"]) n = 7;
    else if ([filter isEqualToString:@"30"]) n = 30;
    NSDate *st = [now dateByAddingTimeInterval:-(n - 1) * 86400.0];
    return @[[FmtDay(st) stringByAppendingString:@" 00:00:00"], [FmtDay(now) stringByAppendingString:@" 23:59:59"]];
}

// 去标签取纯文本（列表摘要用）
static NSString *StripHTML(NSString *h) {
    if (!h.length) return @"";
    NSMutableString *s = [h mutableCopy];
    NSArray *rep = @[@[@"<br/>", @"\n"], @[@"<br>", @"\n"], @[@"<br />", @"\n"], @[@"</p>", @"\n"], @[@"</div>", @"\n"],
                     @[@"&nbsp;", @" "], @[@"&amp;", @"&"], @[@"&lt;", @"<"], @[@"&gt;", @">"], @[@"&quot;", @"\""]];
    for (NSArray *r in rep) [s replaceOccurrencesOfString:r[0] withString:r[1] options:0 range:NSMakeRange(0, s.length)];
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"<[^>]*>" options:0 error:nil];
    s = [[re stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:@" "] mutableCopy];
    while ([s containsString:@"\n\n"]) [s replaceOccurrencesOfString:@"\n\n" withString:@"\n" options:0 range:NSMakeRange(0, s.length)];
    while ([s containsString:@"  "]) [s replaceOccurrencesOfString:@"  " withString:@" " options:0 range:NSMakeRange(0, s.length)];
    return [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

// 只取日期部分
static NSString *DayPart(NSString *t) {
    if (![t isKindOfClass:NSString.class]) return @"";
    NSRange sp = [t rangeOfString:@" "];
    return sp.location == NSNotFound ? t : [t substringToIndex:sp.location];
}

// 标签匹配：头条项 tagIds/tagNames 与所选标签求交
static BOOL TagMatch(NSDictionary *it, NSSet *ids, NSSet *names) {
    if (!ids.count && !names.count) return YES;
    NSString *raw = @"";
    id v = NBV(it, @"tagIds");
    if ([v isKindOfClass:NSString.class]) raw = v;
    else if ([v isKindOfClass:NSArray.class]) raw = [v componentsJoinedByString:@","];
    NSString *nm = @"";
    id v2 = NBV(it, @"tagNames");
    if ([v2 isKindOfClass:NSString.class]) nm = v2;
    else if ([v2 isKindOfClass:NSArray.class]) nm = [v2 componentsJoinedByString:@","];
    for (NSString *i2 in ids) if (i2.length && [raw containsString:i2]) return YES;
    for (NSString *n2 in names) if (n2.length && [nm containsString:n2]) return YES;
    return NO;
}

static NSString *FilterName(NSString *f, NSString *cs, NSString *ce) {
    if ([f isEqualToString:@"live"]) return @"进行中";
    if ([f isEqualToString:@"expired"]) return @"已过期";
    if ([f isEqualToString:@"today"]) return @"今天";
    if ([f isEqualToString:@"3"]) return @"近3天";
    if ([f isEqualToString:@"7"]) return @"近7天";
    if ([f isEqualToString:@"30"]) return @"近30天";
    if ([f isEqualToString:@"custom"] && cs.length >= 5 && ce.length >= 5)
        return [NSString stringWithFormat:@"%@ ~ %@", [cs substringFromIndex:5], [ce substringFromIndex:5]];
    return @"进行中";
}

// 是否已过期：服务端 isExpire=1 或截止时间已过
static BOOL NBExpired(NSDictionary *it) {
    if (![it isKindOfClass:NSDictionary.class]) return NO;
    if (NBI(it, @"isExpire") == 1) return YES;
    NSString *ea = NBS(it, @"expireAt");
    if (ea.length < 10) return NO;
    static NSDateFormatter *df = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        df = [NSDateFormatter new];
        df.dateFormat = @"yyyy-MM-dd HH:mm:ss";
        df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    });
    NSDate *d = [df dateFromString:ea];
    if (!d) return NO;
    return [d timeIntervalSinceNow] < 0;
}

// 服务端只会下发还没到期的头条，过期即从列表消失；这里把每次拉到的头条整条落盘，
// 过期后再从本地归档里翻出来，字段是完整的，操作（分享/上传截图/数据）都还能用。
static NSString *const kArchiveKey = @"nb_task_archive_v2";

static id NBSanitize(id v) {
    if (!v || v == [NSNull null]) return nil;
    if ([v isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *d = [NSMutableDictionary dictionary];
        [(NSDictionary *)v enumerateKeysAndObjectsUsingBlock:^(id k, id o, BOOL *st) {
            id c = NBSanitize(o);
            if (c) d[[k description]] = c;
        }];
        return d;
    }
    if ([v isKindOfClass:NSArray.class]) {
        NSMutableArray *a = [NSMutableArray array];
        for (id o in (NSArray *)v) {
            id c = NBSanitize(o);
            if (c) [a addObject:c];
        }
        return a;
    }
    if ([v isKindOfClass:NSString.class] || [v isKindOfClass:NSNumber.class] || [v isKindOfClass:NSDate.class]) return v;
    return [v description];
}

static NSMutableDictionary *NBArchiveMap(void) {
    id raw = [[NSUserDefaults standardUserDefaults] objectForKey:kArchiveKey];
    NSMutableDictionary *m = [NSMutableDictionary dictionary];
    if ([raw isKindOfClass:NSDictionary.class]) {
        [(NSDictionary *)raw enumerateKeysAndObjectsUsingBlock:^(id k, id o, BOOL *st) {
            if ([o isKindOfClass:NSDictionary.class] && NBS(o, @"id").length) m[NBS(o, @"id")] = o;
        }];
    }
    return m;
}

static void NBArchiveMerge(NSArray *list) {
    if (!list.count) return;
    NSMutableDictionary *m = NBArchiveMap();
    NSInteger added = 0;
    for (NSDictionary *it in list) {
        if (![it isKindOfClass:NSDictionary.class]) continue;
        NSString *tid = NBS(it, @"id");
        if (!tid.length) continue;
        id s = NBSanitize(it);
        if (![s isKindOfClass:NSDictionary.class]) continue;
        m[tid] = s;
        added++;
    }
    if (!added) return;
    if (m.count > 3000) {
        NSArray *keys = [m keysSortedByValueUsingComparator:^NSComparisonResult(id a, id b) {
            return [NBS(b, @"createTime") compare:NBS(a, @"createTime")];
        }];
        for (NSInteger i = 3000; i < (NSInteger)keys.count; i++) [m removeObjectForKey:keys[i]];
    }
    [[NSUserDefaults standardUserDefaults] setObject:m forKey:kArchiveKey];
}

// 归档/流水里翻出来的旧头条没有封面字段，按 id 现取一次落地页补封面，取到就写回归档
static NSMutableDictionary *gCoverCache;
static NSMutableDictionary *gCoverWait;
static NSMutableSet *gCoverBusy;

static void NBEnsureCover(NSString *tid, void (^cb)(NSString *path)) {
    if (!tid.length) { if (cb) cb(nil); return; }
    if (!gCoverCache) gCoverCache = [NSMutableDictionary dictionary];
    if (!gCoverWait) gCoverWait = [NSMutableDictionary dictionary];
    if (!gCoverBusy) gCoverBusy = [NSMutableSet set];
    id hit = gCoverCache[tid];
    if (hit) {
        NSString *p = ([hit isKindOfClass:NSString.class] && [hit length]) ? hit : nil;
        if (cb) cb(p);
        return;
    }
    NSMutableArray *w = gCoverWait[tid];
    if (!w) { w = [NSMutableArray array]; gCoverWait[tid] = w; }
    if (cb) [w addObject:[cb copy]];
    if ([gCoverBusy containsObject:tid]) return;
    if (gCoverBusy.count > 6) return;   // 滚动太快时先放过，等 cell 复用时再取
    [gCoverBusy addObject:tid];
    NSString *uid = NBS(UserInfo(), @"userId");
    [API post:@"wechatShareTask/getShareInfo" body:@{@"wechat_share_task_id": tid, @"user_id": uid ?: @""} done:^(id json, NSError *e) {
        NSDictionary *d = NBV(json, @"data");
        NSString *cov = NBS(d, @"coverImg");
        if (!cov.length) cov = NBS(d, @"coverImage");
        gCoverCache[tid] = cov.length ? cov : @"";
        NSMutableArray *waiting = gCoverWait[tid];
        [gCoverWait removeObjectForKey:tid];
        [gCoverBusy removeObject:tid];
        for (void (^b)(NSString *) in waiting) b(cov.length ? cov : nil);
        if (!cov.length) return;
        NSMutableDictionary *m = NBArchiveMap();
        NSMutableDictionary *rec = m[tid];
        if (![rec isKindOfClass:NSMutableDictionary.class]) return;
        rec[@"coverImg"] = cov;
        [[NSUserDefaults standardUserDefaults] setObject:m forKey:kArchiveKey];
    }];
}

static UIButtonConfiguration *NBPillConfig(NSString *t);

static UIButton *PillBtn(NSString *t, UIColor *bg, UIColor *fg) {
    (void)bg;
    UIButtonConfiguration *cfg = NBPillConfig(t);
    if (fg) cfg.baseForegroundColor = fg;
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.configuration = cfg;
    return b;
}

static BOOL Expired(NSDictionary *it) {
    NSString *ex = NBS(it, @"expireAt");
    if (!ex.length) return NO;
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    NSDate *d = [f dateFromString:ex];
    return d ? [d timeIntervalSinceNow] < 0 : NO;
}

static NSString *SourceName(NSInteger t) {
    switch (t) {
        case 1: return @"微信"; case 2: return @"微博"; case 3: return @"今日头条"; case 4: return @"学习强国";
        case 7: return @"知乎"; case 8: return @"搜狐新闻"; case 9: return @"网易新闻"; case 10: return @"凤凰新闻";
        case 11: return @"腾讯新闻"; case 12: return @"新浪新闻"; case 13: return @"一点资讯"; case 14: return @"百度";
        case 15: return @"人民网"; case 16: return @"新华社"; case 17: return @"央视新闻"; case 18: return @"中国网信";
        case 19: return @"新华网"; case 20: return @"人民日报"; case 21: return @"央视网"; case 22: return @"快手";
        case 23: return @"抖音"; case 24: return @"B站"; case 25: return @"中新网"; case 26: return @"湖北日报";
        case 27: return @"长江云"; case 28: return @"草原全媒"; case 29: return @"奔腾全媒"; case 99: return @"其他";
    }
    return @"";
}

static UIViewController *TopVC(void) {
    UIWindow *w = nil;
    for (UIWindowScene *sc in UIApplication.sharedApplication.connectedScenes) {
        for (UIWindow *x in sc.windows) { if (x.isKeyWindow) { w = x; break; } }
        if (w) break;
    }
    UIViewController *vc = w.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}


// 主容器是 UITabBarController，本身没有 navigationController；
// 要 push 页面必须落到当前 tab 的导航控制器上（TopVC().navigationController 恒为 nil）
static UINavigationController *NBMainNav(void) {
    UIViewController *root = NBKeyWindow().rootViewController;
    if ([root isKindOfClass:UITabBarController.class]) {
        UIViewController *sel = ((UITabBarController *)root).selectedViewController;
        if ([sel isKindOfClass:UINavigationController.class]) return (UINavigationController *)sel;
        return sel.navigationController;
    }
    if ([root isKindOfClass:UINavigationController.class]) return (UINavigationController *)root;
    return root.navigationController;
}

// 实测确认（2026-12-14，账号 12401209207，云端直接打接口验证）：
// 分享分三条：560 微信、561 微博、565 其他渠道，各 1 分，上限 3 分。
// ① 微信 UA 打开 getShareInfo 给出的 readArticle 落地页 → 560（全新文章也能拿到，不需要真的分享进微信）；
// ② 微博 UA 打开同一个落地页 → 561；
// ③ GET wechatShareTask/share?wechatShareId=xx 这次调用本身补记 565。
// QQ/钉钉/飞书/浏览器 UA 一律不记分，不必轮询。
static NSString *const kShareWechatUA = @"Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 MicroMessenger/8.0.50";
static NSString *const kShareWeiboUA = @"Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 Weibo (iPhone13,2__weibo__14.1.0__iphone__os18.0)";

// 用指定 UA 打开落地页，完成后延迟 1.2s 交给下一步（给服务端记分留时间）
static void ShareOpenURL(NSString *u, NSString *ua, void (^next)(void)) {
    NSURL *nu = u.length ? [NSURL URLWithString:u] : nil;
    if (!nu) { if (next) next(); return; }
    NSMutableURLRequest *rq = [NSMutableURLRequest requestWithURL:nu];
    [rq setValue:ua forHTTPHeaderField:@"User-Agent"];
    [rq setValue:@"https://ndst.tmsweb.cn/jsb-wap/" forHTTPHeaderField:@"Referer"];
    rq.timeoutInterval = 20;
    [[NBCleanSession() dataTaskWithRequest:rq completionHandler:^(NSData *d, NSURLResponse *r, NSError *er) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (next) next();
        });
    }] resume];
}

// 官方 share 接口 → 565（其他渠道）
static void ShareOtherChannel(NSString *sid, void (^next)(void)) {
    NSString *enc = [sid stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet] ?: sid;
    NSString *p = [NSString stringWithFormat:@"wechatShareTask/share?wechatShareId=%@&isLoad=false", enc];
    [API get:p done:^(id j3, NSError *e3) {
        if (next) next();
    }];
}

static BOOL ShareFull(NSSet *have) {
    return [have containsObject:@560] && [have containsObject:@561] && [have containsObject:@565];
}
static NSArray<NSNumber *> *ShareMissingTypes(NSSet *have) {
    NSMutableArray<NSNumber *> *a = [NSMutableArray array];
    if (![have containsObject:@560]) [a addObject:@560];
    if (![have containsObject:@561]) [a addObject:@561];
    if (![have containsObject:@565]) [a addObject:@565];
    return a;
}
static NSString *ShareChannelName(NSInteger t) {
    if (t == 560) return @"微信";
    if (t == 561) return @"微博";
    if (t == 565) return @"其他渠道";
    return @"";
}
static NSString *ShareMissingText(NSArray<NSNumber *> *miss) {
    NSMutableArray<NSString *> *ns = [NSMutableArray array];
    for (NSNumber *n in miss) {
        NSString *s = ShareChannelName(n.integerValue);
        if (s.length) [ns addObject:s];
    }
    return [ns componentsJoinedByString:@"、"];
}

// 查这一篇已经拿到哪些分享分（560 微信 / 561 微博 / 565 其他）。
// 流水按时间倒序；命中后若本页最后一条还是这篇文章，继续翻下一页，避免三条记录跨页漏读。
static void ShareTypesFor(NSString *sid, void (^cb)(NSSet *have)) {
    NSMutableSet *have = [NSMutableSet set];
    __block NSInteger pg = 1;
    __block NSInteger guard = 0;
    __block BOOL found = NO;
    __block void (^step)(void);
    step = ^{
        if (guard++ > 15) { if (cb) cb(have); return; }
        NSInteger cur = pg;
        [API post:@"integralController/wapreq/myIntegralRecords"
             body:@{@"pageNo": @(cur), @"pageSize": @200}
             done:^(id json, NSError *e) {
            if (e || NBI(json, @"code") != 1) { if (cb) cb(have); return; }
            NSArray *list = NBA(NBV(json[@"data"], @"list"));
            if (!list.count) { if (cb) cb(have); return; }
            NSString *lastSid = @"";
            for (NSDictionary *r in list) {
                if (![r isKindOfClass:NSDictionary.class]) continue;
                NSString *rs = NBS(r, @"wechatShareTaskId");
                lastSid = rs ?: @"";
                if (![rs isEqualToString:sid]) continue;
                NSInteger t = NBI(r, @"integralSourceType");
                if (t >= 560 && t <= 565) { [have addObject:@(t)]; found = YES; }
            }
            NSInteger total = NBI(json[@"data"], @"total");
            if ((found && ![lastSid isEqualToString:sid]) || (NSInteger)list.count < 200 || (total > 0 && cur * 200 >= total)) {
                if (cb) cb(have);
                return;
            }
            pg = cur + 1;
            step();
        }];
    };
    step();
}

// 按单一渠道打一枪，绝不连带其它渠道
static void ShareHitChannel(NSString *sid, NSString *u, NSInteger t, void (^next)(void)) {
    if (t == 560) { ShareOpenURL(u, kShareWechatUA, next); return; }
    if (t == 561) { ShareOpenURL(u, kShareWeiboUA, next); return; }
    if (t == 565) { ShareOtherChannel(sid, next); return; }
    if (next) next();
}

// 依次打 types 里的渠道（每次之间留 0.8s，ShareOpenURL 自身还带 1.2s）
static void ShareSendTypes(NSString *sid, NSString *u, NSArray<NSNumber *> *types, void (^next)(void)) {
    if (!types.count) { if (next) next(); return; }
    NSMutableArray<NSNumber *> *rest = [types mutableCopy];
    NSNumber *t = rest.firstObject;
    [rest removeObjectAtIndex:0];
    ShareHitChannel(sid, u, t.integerValue, ^{
        if (!rest.count) { if (next) next(); return; }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            ShareSendTypes(sid, u, rest, next);
        });
    });
}

// 只补缺的：已有渠道一个都不碰；一条都没有（首次）才按 微信→微博→其他 依次打一遍。
static void SharePushMissing(NSString *sid, NSString *u, NSSet *have, void (^next)(NSSet *after)) {
    NSSet *h0 = have ?: [NSSet set];
    NSArray<NSNumber *> *types = ShareMissingTypes(h0);
    if (!types.count) { if (next) next(h0); return; }
    ShareSendTypes(sid, u, types, ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            ShareTypesFor(sid, ^(NSSet *h2) {
                if (next) next(h2 ?: [NSSet set]);
            });
        });
    });
}

// 取这篇的落地页地址 + 已获得的渠道（560/561/565）；失败时 u/have 传 nil
static void ShareFetchState(NSString *sid, void (^done)(NSString *u, NSSet *have)) {
    if (!sid.length) { if (done) done(nil, nil); return; }
    NSDictionary *b = @{@"wechat_share_task_id": sid, @"user_id": NBS(UserInfo(), @"userId")};
    [API post:@"wechatShareTask/getShareInfo" body:b done:^(id json, NSError *e) {
        NSString *u = NBS(json[@"data"], @"shareUrl");
        if (!u.length) { if (done) done(nil, nil); return; }
        ShareTypesFor(sid, ^(NSSet *have) {
            if (done) done(u, have ?: [NSSet set]);
        });
    }];
}

// 已知已得渠道时，只补缺失渠道（一键分享/弹窗动作共用）
static void ScoreShareWithHave(NSString *sid, NSSet *have, void (^done)(BOOL full)) {
    if (!sid.length) { if (done) done(NO); return; }
    NSDictionary *b = @{@"wechat_share_task_id": sid, @"user_id": NBS(UserInfo(), @"userId")};
    [API post:@"wechatShareTask/getShareInfo" body:b done:^(id json, NSError *e) {
        NSString *u = NBS(json[@"data"], @"shareUrl");
        if (!u.length) { if (done) done(NO); return; }
        SharePushMissing(sid, u, have, ^(NSSet *after) {
            if (done) done(ShareFull(after));
        });
    }];
}

// 拉积分流水，一次性算出每篇文章「560 微信 / 561 微博 / 565 其他」已获得的渠道。
// 一键分享先用它做全量状态检测，再只给缺失的渠道补分
static void FetchShareStateMap(void (^cb)(NSDictionary<NSString *, NSSet *> *map)) {
    NSMutableDictionary<NSString *, NSMutableSet *> *m = [NSMutableDictionary dictionary];
    __block NSInteger page = 1;
    __block NSInteger guard = 0;
    void (^report)(void) = ^{
        NSMutableDictionary<NSString *, NSSet *> *out = [NSMutableDictionary dictionary];
        for (NSString *k in m) out[k] = [m[k] copy];
        if (cb) cb(out);
    };
    __block void (^step)(void);
    step = ^{
        if (guard++ > 12) { report(); return; }
        [API post:@"integralController/wapreq/myIntegralRecords"
             body:@{@"pageNo": @(page), @"pageSize": @200}
             done:^(id json, NSError *e) {
            if (e || NBI(json, @"code") != 1) { report(); return; }
            NSArray *list = NBA(NBV(json[@"data"], @"list"));
            for (NSDictionary *r in list) {
                if (![r isKindOfClass:NSDictionary.class]) continue;
                NSString *tid = NBS(r, @"wechatShareTaskId");
                NSInteger t = NBI(r, @"integralSourceType");
                if (!tid.length || t < 560 || t > 565) continue;
                NSMutableSet *s = m[tid];
                if (!s) { s = [NSMutableSet set]; m[tid] = s; }
                [s addObject:@(t)];
            }
            NSInteger total = NBI(json[@"data"], @"total");
            if (list.count < 200 || (total > 0 && page * 200 >= total)) { report(); return; }
            page++;
            step();
        }];
    };
    step();
}

static NSInteger gFetchErr = 0;

static void FetchAllTasks(NSString *q, NSString *filter, NSString *cs, NSString *ce, void (^cb)(NSArray *all, BOOL failed)) {
    __block BOOL failed = NO;
    NSMutableArray *all = [NSMutableArray array];
    __block NSInteger page = 1;
    __block NSInteger guard = 0;
    __block void (^step)(void);
    step = ^{
        if (guard++ > 8) { gFetchErr = failed ? 1 : 0; if (cb) cb(all, failed); return; }
        NSMutableDictionary *b = [NSMutableDictionary dictionary];
        b[@"title"] = q ?: @"";
        b[@"pageNo"] = @(page);
        b[@"pageSize"] = @50;
        if ([filter isEqualToString:@"live"]) {
            b[@"serviceId"] = @"1";
        } else {
            b[@"serviceId"] = @"";
            NSArray *r = RangeTimes(filter, cs, ce);
            b[@"start_time"] = r[0];
            b[@"end_time"] = r[1];
        }
        [API post:@"wechatShareTask/wapreq/list" body:b done:^(id json, NSError *e) {
            if (e || !json || NBI(json, @"code") != 1) failed = YES;
            NSArray *list = NBA(NBV(json[@"data"], @"list"));
            [all addObjectsFromArray:list];
            page++;
            if (list.count < 50) { gFetchErr = failed ? 1 : 0; if (cb) cb(all, failed); }
            else step();
        }];
    };
    step();
}


static void UploadImageData(NSData *data, void (^cb)(NSString *path, NSString *msg)) {
    NSString *boundary = [NSString stringWithFormat:@"----nb%@", RandStr(16)];
    NSMutableData *body = [NSMutableData data];
    void (^field)(NSString *, NSString *) = ^(NSString *n, NSString *v) {
        [body appendData:[[NSString stringWithFormat:@"--%@\r\nContent-Disposition: form-data; name=\"%@\"\r\n\r\n%@\r\n", boundary, n, v] dataUsingEncoding:NSUTF8StringEncoding]];
    };
    [body appendData:[[NSString stringWithFormat:@"--%@\r\nContent-Disposition: form-data; name=\"file\"; filename=\"image.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n", boundary] dataUsingEncoding:NSUTF8StringEncoding]];
    [body appendData:data];
    [body appendData:[@"\r\n" dataUsingEncoding:NSUTF8StringEncoding]];
    field(@"type", @"img");
    field(@"formSource", @"1");
    [body appendData:[[NSString stringWithFormat:@"--%@--\r\n", boundary] dataUsingEncoding:NSUTF8StringEncoding]];

    NSURL *u = [NSURL URLWithString:[kHost stringByAppendingString:@"/jsb-api/upload/file"]];
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:u];
    r.HTTPMethod = @"POST";
    r.timeoutInterval = 120;
    [r setValue:[NSString stringWithFormat:@"multipart/form-data; boundary=%@", boundary] forHTTPHeaderField:@"Content-Type"];
    [r setValue:kProject forHTTPHeaderField:@"project"];
    [r setValue:[[NSUUID UUID] UUIDString] forHTTPHeaderField:@"ReqId"];
    if (API.token.length) [r setValue:API.token forHTTPHeaderField:@"token"];
    r.HTTPBody = body;
    [[[NSURLSession sharedSession] dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
        dispatch_async(dispatch_get_main_queue(), ^{
            id j = d.length ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
            NSString *p = NBS(j[@"data"], @"filePath");
            if (!p.length) p = NBS(j[@"data"], @"url");
            if (NBI(j, @"code") == 1 && p.length) cb(p, nil);
            else cb(nil, (NBS(j, @"message").length ? NBS(j, @"message") : (e.localizedDescription ?: @"上传失败")));
        });
    }] resume];
}

#pragma mark - 头条单元格

static NSDateFormatter *NBExpireDateFormatter(void) {
    static NSDateFormatter *df = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        df = [NSDateFormatter new];
        df.dateFormat = @"yyyy-MM-dd HH:mm:ss";
        df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    });
    return df;
}

static NSString *NBCountdownRemain(NSTimeInterval sec) {
    if (sec <= 0) return @"已过期";
    long long s = (long long)sec;
    long long d = s / 86400; s %= 86400;
    long long h = s / 3600; s %= 3600;
    long long m = s / 60; s %= 60;
    if (d > 0) return [NSString stringWithFormat:@"剩余 %lld天 %02lld:%02lld:%02lld", d, h, m, s];
    return [NSString stringWithFormat:@"剩余 %02lld:%02lld:%02lld", h, m, s];
}

@interface TaskCell : UITableViewCell
@property (nonatomic, strong) UIImageView *thumb;
@property (nonatomic, strong) UILabel *title;
@property (nonatomic, strong) UILabel *time;
@property (nonatomic, strong) UILabel *expiry;
@property (nonatomic, strong) NSDate *expDate;
@property (nonatomic, copy) NSString *expRaw;
@property (nonatomic, strong) UIButton *act;
@property (nonatomic, strong) NSArray *chips;
- (void)config:(NSDictionary *)it index:(NSInteger)idx target:(id)tgt action:(SEL)sel;
- (void)tickCountdown;
@end

@implementation TaskCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (!self) return nil;
    self.selectionStyle = UITableViewCellSelectionStyleNone;

    _thumb = [UIImageView new];
    _thumb.backgroundColor = CPanel();
    _thumb.layer.cornerRadius = 10;
    _thumb.layer.masksToBounds = YES;
    _thumb.contentMode = UIViewContentModeScaleAspectFill;
    [self.contentView addSubview:_thumb];

    _title = [UILabel new];
    _title.font = F(15, UIFontWeightRegular);
    _title.textColor = CLabel();
    _title.numberOfLines = 2;
    [self.contentView addSubview:_title];

    _expiry = [UILabel new];
    _expiry.font = F(11, UIFontWeightMedium);
    _expiry.textColor = CLabel2();
    _expiry.numberOfLines = 1;
    _expiry.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.contentView addSubview:_expiry];

    _time = [UILabel new];
    _time.font = F(11, UIFontWeightRegular);
    _time.textColor = CLabel3();
    [self.contentView addSubview:_time];

    _act = [UIButton buttonWithType:UIButtonTypeSystem];
    _act.titleLabel.font = F(13, UIFontWeightSemibold);
    [_act setTitleColor:CBlue() forState:UIControlStateNormal];
    [self.contentView addSubview:_act];

    _chips = @[];
    return self;
}

- (void)config:(NSDictionary *)it index:(NSInteger)idx target:(id)tgt action:(SEL)sel {
    _title.text = TaskTitle(it);
    _title.textColor = TaskAllDone(it) ? CLabel3() : CLabel();
    _time.text = Day10(NBS(it, @"createTime"));
    _expRaw = [NBS(it, @"expireAt") copy] ?: @"";
    _expDate = _expRaw.length ? [NBExpireDateFormatter() dateFromString:_expRaw] : nil;
    [self tickCountdown];

    for (NSDictionary *d in _chips) [(UIView *)d[@"v"] removeFromSuperview];
    NSMutableArray *cs = [NSMutableArray array];
    for (NSNumber *n in TypeBits(NBI(it, @"isType"))) {
        NSInteger t = n.integerValue;
        BOOL ok = DoneForType(it, t);
        UILabel *l = [UILabel new];
        l.text = TypeName(t);
        l.font = F(11, UIFontWeightMedium);
        l.textAlignment = NSTextAlignmentCenter;
        l.textColor = ok ? CGreen() : CBlue();
        l.backgroundColor = ok ? CTagGreen() : CTagBlue();
        l.layer.cornerRadius = 4;
        l.layer.masksToBounds = YES;
        [self.contentView addSubview:l];
        [cs addObject:@{@"v": l, @"w": @(TypeName(t).length > 2 ? 46 : 36)}];
    }
    _chips = cs;

    // 出处标签：与上面几个类型标签同一套样式，排在它们后面
    NSString *place = TaskPlaceName(it);
    if (place.length) {
        UILabel *l = [UILabel new];
        l.text = place;
        l.font = F(11, UIFontWeightMedium);
        l.textAlignment = NSTextAlignmentCenter;
        l.textColor = CPurple();
        l.backgroundColor = CTagPurple();
        l.layer.cornerRadius = 4;
        l.layer.masksToBounds = YES;
        l.lineBreakMode = NSLineBreakByTruncatingTail;
        [self.contentView addSubview:l];
        CGFloat tw = [place sizeWithAttributes:@{NSFontAttributeName : F(11, UIFontWeightMedium)}].width + 14;
        if (tw > 160) tw = 160;
        cs = [cs arrayByAddingObject:@{@"v": l, @"w": @(tw), @"place": @YES}];
    }
    _chips = cs;

    _act.hidden = YES;
    [_act setTitle:@"" forState:UIControlStateNormal];
    _act.tag = idx;
    [_act removeTarget:nil action:NULL forControlEvents:UIControlEventAllEvents];
    if (tgt && sel) [_act addTarget:tgt action:sel forControlEvents:UIControlEventTouchUpInside];
    [self setNeedsLayout];
}

- (void)tickCountdown {
    if (!_expDate) {
        _expiry.text = _expRaw.length ? [NSString stringWithFormat:@"到期 %@", _expRaw] : @"到期时间未知";
        _expiry.textColor = CLabel3();
        return;
    }
    NSTimeInterval iv = [_expDate timeIntervalSinceNow];
    NSString *remain = NBCountdownRemain(iv);
    _expiry.text = [NSString stringWithFormat:@"到期 %@ · %@", _expRaw, remain];
    if (iv <= 3600) _expiry.textColor = DY(210,45,45, 255,110,110);
    else if (iv <= 6 * 3600) _expiry.textColor = COrange();
    else _expiry.textColor = CLabel2();
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.contentView.bounds.size.width;
    CGFloat h = self.contentView.bounds.size.height;
    _expiry.frame = CGRectMake(16, 7, w - 32, 16);
    _thumb.frame = CGRectMake(16, 28, 56, 56);
    CGFloat right = 16;
    _title.frame = CGRectMake(84, 26, w - 84 - right, 38);
    CGFloat y = h - 30;
    CGFloat x = 84;
    CGFloat limit = w - 16 - 78;   // 右侧给日期留 78
    for (NSDictionary *d in _chips) {
        UILabel *l = d[@"v"];
        CGFloat cw = [d[@"w"] floatValue];
        if ([d[@"place"] boolValue]) {
            CGFloat rem = limit - x;
            if (rem < 30) { l.hidden = YES; continue; }
            l.hidden = NO;
            if (cw > rem) cw = rem;
        }
        l.frame = CGRectMake(x, y, cw, 18);
        x += cw + 6;
    }
    _time.frame = CGRectMake(x, y, MAX(0, w - 16 - x), 18);
    _act.frame = CGRectMake(w - 70, (h - 30) / 2, 56, 30);
}

@end

#pragma mark - 筛选浮窗

@interface FilterVC : UIViewController
@property (nonatomic, copy) NSString *filter;
@property (nonatomic, copy) NSString *cStart;
@property (nonatomic, copy) NSString *cEnd;
@property (nonatomic, strong) NSArray *tags;
@property (nonatomic, strong) NSSet *selTagIds;
@property (nonatomic, strong) NSSet *selTagNames;
@property (nonatomic, copy) void (^onDone)(NSString *f, NSString *s, NSString *e, NSSet *ids, NSSet *names);
@property (nonatomic, copy) void (^onFix)(void);
@end

#pragma mark - 流式胶囊容器（按宽度自动换行，不做任何绘制）

@interface NBFlow : UIView
@property (nonatomic, assign) CGFloat gapX, gapY, rowH;
@property (nonatomic, strong) NSMutableArray<UIView *> *items;
- (CGFloat)fitWidth:(CGFloat)w;
@end

@implementation NBFlow
- (NSMutableArray<UIView *> *)items { if (!_items) _items = [NSMutableArray array]; return _items; }
- (CGFloat)fitWidth:(CGFloat)w {
    CGFloat x = 0, y = 0;
    for (UIView *v in self.items) {
        if (v.hidden) continue;
        CGSize sz = [v sizeThatFits:CGSizeMake(w, self.rowH)];
        CGFloat bw = MIN(ceil(sz.width), w);
        if (x > 0 && x + bw > w) { x = 0; y += self.rowH + self.gapY; }
        v.frame = CGRectMake(x, y, bw, self.rowH);
        x += bw + self.gapX;
    }
    CGFloat h = self.items.count ? y + self.rowH : 0;
    self.frame = CGRectMake(self.frame.origin.x, self.frame.origin.y, w, h);
    return h;
}
@end

// 胶囊外观：选中＝系统实心胶囊，未选中＝系统 glass/浅灰胶囊
static UIButtonConfiguration *NBChipConfig(NSString *title, BOOL on) {
    UIButtonConfiguration *cfg;
    if (on) {
        cfg = [UIButtonConfiguration filledButtonConfiguration];
        cfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        cfg.baseBackgroundColor = CBlue();
        cfg.baseForegroundColor = UIColor.whiteColor;
        cfg.contentInsets = NSDirectionalEdgeInsetsMake(7, 16, 7, 16);
        cfg.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *in) {
            NSMutableDictionary *o = [in mutableCopy];
            o[NSFontAttributeName] = F(14, UIFontWeightSemibold);
            return o;
        };
        cfg.title = title;
    } else {
        cfg = NBPillConfig(title);
        cfg.contentInsets = NSDirectionalEdgeInsetsMake(7, 16, 7, 16);
        cfg.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *in) {
            NSMutableDictionary *o = [in mutableCopy];
            o[NSFontAttributeName] = F(14, UIFontWeightMedium);
            return o;
        };
    }
    return cfg;
}

@implementation FilterVC {
    UIScrollView *_sv;
    UILabel *_timeCap;
    UILabel *_tagCap;
    NBFlow *_timeFlow;
    NBFlow *_tagFlow;
    UIView *_dateBox;
    UILabel *_d1Cap;
    UILabel *_d2Cap;
    UIDatePicker *_dp1;
    UIDatePicker *_dp2;
    NSArray *_rangeNames;
    NSArray *_rangeVals;
    NSMutableArray<UIButton *> *_timeChips;
    NSMutableSet *_selIds;
    NSMutableSet *_selNames;
    BOOL _custom;
    BOOL _closing;
}

- (UILabel *)capLabel:(NSString *)t {
    UILabel *l = [UILabel new];
    l.text = t;
    l.font = F(13, UIFontWeightSemibold);
    l.textColor = CLabel3();
    return l;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.title = @"筛选";
    _rangeNames = @[@"进行中", @"已过期", @"今天", @"近3天", @"近7天", @"近30天", @"自定义"];
    _rangeVals = @[@"live", @"expired", @"today", @"3", @"7", @"30", @"custom"];
    if (!self.filter.length) self.filter = @"live";
    _custom = [self.filter isEqualToString:@"custom"];
    _selIds = [NSMutableSet setWithSet:self.selTagIds ?: [NSSet set]];
    _selNames = [NSMutableSet setWithSet:self.selTagNames ?: [NSSet set]];
    [self fillDates];

    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"历史补录" style:UIBarButtonItemStylePlain target:self action:@selector(openFix)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"确定" style:UIBarButtonItemStyleDone target:self action:@selector(confirm)];

    _sv = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    _sv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _sv.alwaysBounceVertical = YES;
    _sv.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentAutomatic;
    [self.view addSubview:_sv];

    _timeCap = [self capLabel:@"时间范围"];
    _tagCap = [self capLabel:@"标签（点选，可多选）"];
    [_sv addSubview:_timeCap];
    [_sv addSubview:_tagCap];

    _timeFlow = [NBFlow new];
    _timeFlow.gapX = 8;
    _timeFlow.gapY = 10;
    _timeFlow.rowH = 36;
    [_sv addSubview:_timeFlow];
    _timeChips = [NSMutableArray array];
    for (NSInteger i = 0; i < (NSInteger)_rangeNames.count; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        b.tag = 500 + i;
        b.configuration = NBChipConfig(_rangeNames[i], [_rangeVals[i] isEqualToString:self.filter]);
        [b addTarget:self action:@selector(timeTap:) forControlEvents:UIControlEventTouchUpInside];
        [_timeFlow.items addObject:b];
        [_timeFlow addSubview:b];
        [_timeChips addObject:b];
    }

    _dateBox = [UIView new];
    _dateBox.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    NBCorners(_dateBox, 12);
    _dateBox.hidden = !_custom;
    [_sv addSubview:_dateBox];

    _d1Cap = [self capLabel:@"开始日期"];
    _d1Cap.font = F(15, UIFontWeightRegular);
    _d1Cap.textColor = CLabel();
    _d2Cap = [self capLabel:@"结束日期"];
    _d2Cap.font = F(15, UIFontWeightRegular);
    _d2Cap.textColor = CLabel();
    [_dateBox addSubview:_d1Cap];
    [_dateBox addSubview:_d2Cap];

    _dp1 = [self datePicker:801];
    _dp2 = [self datePicker:802];
    [_dateBox addSubview:_dp1];
    [_dateBox addSubview:_dp2];
    [self syncPickers];

    _tagFlow = [NBFlow new];
    _tagFlow.gapX = 8;
    _tagFlow.gapY = 10;
    _tagFlow.rowH = 36;
    [_sv addSubview:_tagFlow];
    for (NSInteger i = 0; i < (NSInteger)self.tags.count; i++) {
        NSDictionary *tg = self.tags[i];
        NSString *nm = NBS(tg, @"tagName");
        if (!nm.length) nm = @"—";
        BOOL on = [_selIds containsObject:NBS(tg, @"id")];
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        b.tag = 700 + i;
        b.configuration = NBChipConfig(nm, on);
        [b addTarget:self action:@selector(tagTap:) forControlEvents:UIControlEventTouchUpInside];
        [_tagFlow.items addObject:b];
        [_tagFlow addSubview:b];
    }
}

- (UIDatePicker *)datePicker:(NSInteger)tag {
    UIDatePicker *p = [UIDatePicker new];
    p.datePickerMode = UIDatePickerModeDate;
    p.preferredDatePickerStyle = UIDatePickerStyleCompact;
    p.maximumDate = [NSDate date];
    p.locale = [NSLocale localeWithLocaleIdentifier:@"zh_CN"];
    p.tag = tag;
    [p addTarget:self action:@selector(dateChanged:) forControlEvents:UIControlEventValueChanged];
    return p;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = self.view.bounds.size.width;
    CGFloat pad = 20, cw = MAX(120, w - pad * 2);
    CGFloat y = 18;

    _timeCap.frame = CGRectMake(pad, y, cw, 18);
    y += 26;
    _timeFlow.frame = CGRectMake(pad, y, cw, 0);
    y += [_timeFlow fitWidth:cw] + 20;

    if (_custom) {
        CGFloat boxH = 96;
        _dateBox.frame = CGRectMake(pad - 4, y, cw + 8, boxH);
        CGFloat rowH = 44;
        _d1Cap.frame = CGRectMake(16, 8 + 12, 110, 20);
        _dp1.frame = CGRectMake(cw + 8 - 16 - 150, 8 + 4, 150, 36);
        _d2Cap.frame = CGRectMake(16, 8 + rowH + 12, 110, 20);
        _dp2.frame = CGRectMake(cw + 8 - 16 - 150, 8 + rowH + 4, 150, 36);
        y += boxH + 20;
    }

    _tagCap.frame = CGRectMake(pad, y, cw, 18);
    y += 26;
    _tagFlow.frame = CGRectMake(pad, y, cw, 0);
    y += [_tagFlow fitWidth:cw];

    _sv.contentSize = CGSizeMake(w, y + 48);
}

- (void)fillDates {
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"yyyy-MM-dd";
    if (!self.cStart.length) self.cStart = [f stringFromDate:[NSDate dateWithTimeIntervalSinceNow:-6 * 86400]];
    if (!self.cEnd.length) self.cEnd = [f stringFromDate:[NSDate date]];
    if ([self.cEnd compare:self.cStart] == NSOrderedAscending) self.cEnd = self.cStart;
}

- (void)syncPickers {
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"yyyy-MM-dd";
    NSDate *s1 = self.cStart.length ? [f dateFromString:self.cStart] : nil;
    NSDate *e1 = self.cEnd.length ? [f dateFromString:self.cEnd] : nil;
    _dp1.date = s1 ?: [NSDate date];
    _dp2.date = e1 ?: [NSDate date];
}

- (void)timeTap:(UIButton *)b {
    NSInteger i = b.tag - 500;
    if (i < 0 || i >= (NSInteger)_rangeVals.count) return;
    self.filter = _rangeVals[i];
    BOOL was = _custom;
    _custom = [self.filter isEqualToString:@"custom"];
    if (_custom) [self fillDates];
    for (NSInteger k = 0; k < (NSInteger)_timeChips.count; k++)
        _timeChips[k].configuration = NBChipConfig(_rangeNames[k], [_rangeVals[k] isEqualToString:self.filter]);
    _dateBox.hidden = !_custom;
    if (_custom) [self syncPickers];
    if (was != _custom) [self.view setNeedsLayout];
}

- (void)tagTap:(UIButton *)b {
    NSInteger i = b.tag - 700;
    if (i < 0 || i >= (NSInteger)self.tags.count) return;
    NSDictionary *tg = self.tags[i];
    NSString *tid = NBS(tg, @"id");
    NSString *nm = NBS(tg, @"tagName");
    BOOL on = [_selIds containsObject:tid];
    if (on) {
        [_selIds removeObject:tid];
        if (nm.length) [_selNames removeObject:nm];
    } else {
        if (tid.length) [_selIds addObject:tid];
        if (nm.length) [_selNames addObject:nm];
    }
    b.configuration = NBChipConfig([nm length] ? nm : @"—", !on);
}

- (void)dateChanged:(UIDatePicker *)p {
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"yyyy-MM-dd";
    NSString *d = [f stringFromDate:p.date];
    if (p.tag == 801) {
        self.cStart = d;
        if ([self.cEnd compare:d] == NSOrderedAscending) { self.cEnd = d; _dp2.date = p.date; }
    } else {
        self.cEnd = d;
        if ([self.cStart compare:d] == NSOrderedDescending) { self.cStart = d; _dp1.date = p.date; }
    }
}

- (void)openFix {
    void (^f)(void) = self.onFix;
    [self dismissSelf:^{ if (f) f(); }];
}

- (void)confirm {
    NSString *fv = self.filter ?: @"live";
    NSString *s2 = self.cStart ?: @"";
    NSString *e2 = self.cEnd ?: @"";
    NSSet *ids = [_selIds copy] ?: [NSSet set];
    NSSet *nms = [_selNames copy] ?: [NSSet set];
    void (^d)(NSString *, NSString *, NSString *, NSSet *, NSSet *) = self.onDone;
    [self dismissSelf:^{ if (d) d(fv, s2, e2, ids, nms); }];
}

- (void)dismissSelf:(void (^)(void))done {
    if (_closing) return;
    _closing = YES;
    UIViewController *p = self.presentingViewController;
    void (^fin)(void) = ^{ if (done) done(); };
    if (p) { [p dismissViewControllerAnimated:YES completion:fin]; return; }
    [self dismissViewControllerAnimated:YES completion:fin];
}

@end

#pragma mark - 上传截图

@interface ImageViewerVC : UIViewController <UIScrollViewDelegate>
@property (nonatomic, strong) UIImage *img;
@end

@implementation ImageViewerVC {
    UIScrollView *_sv;
    UIImageView *_iv;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    _sv = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    _sv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _sv.delegate = self;
    _sv.minimumZoomScale = 1;
    _sv.maximumZoomScale = 4;
    _sv.showsVerticalScrollIndicator = NO;
    _sv.showsHorizontalScrollIndicator = NO;
    [self.view addSubview:_sv];

    _iv = [[UIImageView alloc] initWithImage:_img];
    _iv.contentMode = UIViewContentModeScaleAspectFit;
    _iv.frame = _sv.bounds;
    _iv.userInteractionEnabled = YES;
    [_sv addSubview:_iv];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(close)];
    [_iv addGestureRecognizer:tap];

    UIButton *x = [UIButton buttonWithType:UIButtonTypeSystem];
    x.frame = CGRectMake(self.view.bounds.size.width - 54, 54, 38, 38);
    x.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    UIImage *xi = [UIImage systemImageNamed:@"xmark" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIFontWeightSemibold]];
    [x setImage:xi forState:UIControlStateNormal];
    x.tintColor = UIColor.whiteColor;
    x.backgroundColor = [UIColor colorWithWhite:1 alpha:0.16];
    x.layer.cornerRadius = 19;
    [x addTarget:self action:@selector(close) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:x];
}

- (UIView *)viewForZoomingInScrollView:(UIScrollView *)sv { return _iv; }

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end

@interface UpCell : UICollectionViewCell
@property (nonatomic, strong) UIImageView *img;
@property (nonatomic, strong) UILabel *ty;
@end

@implementation UpCell

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.contentView.backgroundColor = UIColor.tertiarySystemFillColor;
    NBCorners(self.contentView, 10);
    self.contentView.layer.masksToBounds = YES;
    _img = [[UIImageView alloc] initWithFrame:self.contentView.bounds];
    _img.contentMode = UIViewContentModeScaleAspectFill;
    _img.clipsToBounds = YES;
    _img.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.contentView addSubview:_img];
    _ty = [[UILabel alloc] initWithFrame:CGRectMake(4, self.contentView.bounds.size.height - 20, 44, 16)];
    _ty.font = F(10, UIFontWeightMedium);
    _ty.textColor = UIColor.whiteColor;
    _ty.backgroundColor = [UIColor colorWithWhite:0 alpha:0.55];
    _ty.textAlignment = NSTextAlignmentCenter;
    _ty.layer.cornerRadius = 4;
    _ty.layer.masksToBounds = YES;
    _ty.autoresizingMask = UIViewAutoresizingFlexibleTopMargin;
    [self.contentView addSubview:_ty];
    return self;
}

@end

#pragma mark - 系统照片选择器（PHPicker：独立进程，点开即出，支持多选）

static char kNBPickKeep;

@interface NBPick : NSObject <PHPickerViewControllerDelegate>
@property (nonatomic, copy) void (^done)(NSArray<UIImage *> *imgs);
@end

@implementation NBPick
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:^{
        if (!results.count) { if (self.done) self.done(@[]); return; }
        NSMutableArray *slot = [NSMutableArray array];
        NSLock *lk = [NSLock new];
        dispatch_group_t g = dispatch_group_create();
        for (PHPickerResult *r in results) {
            NSItemProvider *ip = r.itemProvider;
            if (![ip canLoadObjectOfClass:UIImage.class]) continue;
            [lk lock]; NSUInteger idx = slot.count; [slot addObject:NSNull.null]; [lk unlock];
            dispatch_group_enter(g);
            [ip loadObjectOfClass:UIImage.class completionHandler:^(UIImage *obj, NSError *err) {
                if (obj) { [lk lock]; if (idx < slot.count) slot[idx] = obj; [lk unlock]; }
                dispatch_group_leave(g);
            }];
        }
        dispatch_group_notify(g, dispatch_get_main_queue(), ^{
            NSMutableArray *out = [NSMutableArray array];
            for (id o in slot) if ([o isKindOfClass:UIImage.class]) [out addObject:o];
            if (self.done) self.done(out);
        });
    }];
}
@end

static void NBPickImages(UIViewController *host, NSInteger limit, void (^done)(NSArray<UIImage *> *imgs)) {
    if (!host) return;
    PHPickerConfiguration *cfg = [PHPickerConfiguration new];
    cfg.filter = PHPickerFilter.imagesFilter;
    cfg.selectionLimit = limit > 0 ? limit : 0;
    cfg.preferredAssetRepresentationMode = PHPickerConfigurationAssetRepresentationModeCurrent;
    PHPickerViewController *pv = [[PHPickerViewController alloc] initWithConfiguration:cfg];
    NBPick *dp = [NBPick new];
    dp.done = done;
    pv.delegate = dp;
    objc_setAssociatedObject(pv, &kNBPickKeep, dp, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [host presentViewController:pv animated:YES completion:nil];
}

@interface UploadVC : UIViewController <UICollectionViewDataSource, UICollectionViewDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate>
@property (nonatomic, assign) BOOL modalMode;
- (instancetype)initWithTask:(NSDictionary *)it;
@end

@implementation UploadVC {
    NSDictionary *_it;
    UICollectionView *_cv;
    NSMutableArray *_items;
    UIButton *_addBtn;
    BOOL _busy;
}

- (instancetype)initWithTask:(NSDictionary *)it {
    self = [super init];
    if (self) _it = it;
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"上传截图";
    self.view.backgroundColor = CGroupBG();
    _items = [NSMutableArray array];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"提交" style:UIBarButtonItemStyleDone target:self action:@selector(submit)];
    if (_modalMode) self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"关闭" style:UIBarButtonItemStylePlain target:self action:@selector(closeModal)];

    UIView *hc = [UIView new];
    hc.tag = 88;
    hc.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    [self.view addSubview:hc];

    UILabel *ht = [UILabel new];
    ht.tag = 89;
    ht.numberOfLines = 2;
    ht.font = F(15, UIFontWeightSemibold);
    ht.textColor = CLabel();
    ht.text = TaskTitle(_it);
    [hc addSubview:ht];

    UILabel *hs2 = [UILabel new];
    hs2.tag = 90;
    hs2.numberOfLines = 1;
    hs2.font = F(12, UIFontWeightRegular);
    hs2.textColor = CLabel3();
    NSMutableArray *pn = [NSMutableArray array];
    for (NSNumber *n in PendingTypes(_it)) [pn addObject:TypeName(n.integerValue)];
    NSString *srcT = SourceName(NBI(_it, @"urlType"));
    hs2.text = [NSString stringWithFormat:@"%@ · %@ · 待补 %@", Day10(NBS(_it, @"createTime")), srcT.length ? srcT : @"未知来源", pn.count ? [pn componentsJoinedByString:@"/"] : @"无"];
    [hc addSubview:hs2];

    UICollectionViewFlowLayout *fl = [UICollectionViewFlowLayout new];
    CGFloat side = 12;
    CGFloat wcell = (self.view.bounds.size.width - side * 4) / 3;
    fl.itemSize = CGSizeMake(wcell, wcell);
    fl.minimumInteritemSpacing = side;
    fl.minimumLineSpacing = side;
    fl.sectionInset = UIEdgeInsetsMake(side, side, side, side);

    _cv = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:fl];
    _cv.backgroundColor = CCell();
    _cv.dataSource = self;
    _cv.delegate = self;
    [_cv registerClass:UpCell.class forCellWithReuseIdentifier:@"up"];
    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(longPress:)];
    lp.minimumPressDuration = 0.35;
    [_cv addGestureRecognizer:lp];
    [self.view addSubview:_cv];

    _addBtn = PillBtn(@"添加图片", CTagBlue(), CBlue());
    _addBtn.titleLabel.font = F(15, UIFontWeightSemibold);
    [_addBtn addTarget:self action:@selector(pickImage) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_addBtn];

    UILabel *empty2 = [UILabel new];
    empty2.tag = 98;
    empty2.numberOfLines = 0;
    empty2.textAlignment = NSTextAlignmentCenter;
    empty2.font = F(14, UIFontWeightRegular);
    empty2.textColor = CLabel3();
    empty2.text = @"还没有截图\n点下方「添加图片」上传";
    [self.view addSubview:empty2];

    UILabel *tip = [UILabel new];
    tip.text = @"点图片看大图；长按可切换「评论 / 点赞」或删除。";
    tip.font = F(12, UIFontWeightRegular);
    tip.textColor = CLabel3();
    tip.numberOfLines = 0;
    tip.tag = 99;
    [self.view addSubview:tip];

    [self refreshEmpty];
    [self loadDetail];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIEdgeInsets in = self.view.safeAreaInsets;
    CGFloat w = self.view.bounds.size.width;
    CGFloat h = self.view.bounds.size.height;
    UIView *tip = [self.view viewWithTag:99];
    tip.frame = CGRectMake(16, h - in.bottom - 92, w - 32, 32);
    _addBtn.frame = CGRectMake(16, h - in.bottom - 52, w - 32, 44);

    UIView *hc = [self.view viewWithTag:88];
    CGFloat hh = 76;
    hc.frame = CGRectMake(12, in.top + 6, w - 24, hh);
    NBCorners(hc, 12);
    UIView *htv = [self.view viewWithTag:89];
    htv.frame = CGRectMake(14, 10, w - 52, 38);
    UIView *hsv = [self.view viewWithTag:90];
    hsv.frame = CGRectMake(14, 50, w - 52, 18);
    _cv.frame = CGRectMake(0, in.top + hh + 12, w, h - in.top - hh - 12 - in.bottom - 100);
    UIView *em = [self.view viewWithTag:98];
    em.frame = CGRectMake(16, CGRectGetMidY(_cv.frame) - 30, w - 32, 60);
}

- (void)loadDetail {
    typeof(self) s = self;
    [API post:@"wechatShareTaskSupply/detail" body:@{@"id": NBS(_it, @"id")} done:^(id json, NSError *e) {
        NSArray *arr = NBA(NBV(json, @"data"));
        [s->_items removeAllObjects];
        for (NSDictionary *x in arr) {
            if (![x isKindOfClass:NSDictionary.class]) continue;
            [s->_items addObject:[@{
                @"path": NBS(x, @"path"),
                @"reducePath": NBS(x, @"reducePath"),
                @"id": NBS(x, @"id"),
                @"type": @(NBI(x, @"type") ?: 1),
                @"operateType": @2
            } mutableCopy]];
        }
        [s->_cv reloadData];
        [s refreshEmpty];
    }];
}

- (void)refreshEmpty {
    UIView *em = [self.view viewWithTag:98];
    if (em) em.hidden = _items.count > 0;
}

- (NSInteger)collectionView:(UICollectionView *)cv numberOfItemsInSection:(NSInteger)section {
    return _items.count;
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)cv cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    UpCell *c = [cv dequeueReusableCellWithReuseIdentifier:@"up" forIndexPath:indexPath];
    NSMutableDictionary *x = _items[indexPath.item];
    NSInteger op = [x[@"operateType"] integerValue];
    c.ty.text = op == 3 ? @"已删" : TypeName([x[@"type"] integerValue]);
    c.alpha = op == 3 ? 0.35 : 1;
    UIImage *local = x[@"local"];
    c.img.image = local;
    if (!local) {
        NSString *p = NBS(x, @"reducePath");
        if (!p.length) p = NBS(x, @"path");
        if (p.length) {
            NSString *want = [p copy];
            c.accessibilityIdentifier = want;
            NBLoadImage(want, ^(UIImage *img) {
                BOOL live = [c.accessibilityIdentifier isEqualToString:want] && [cv indexPathForCell:c];
                if (img && live) { c.img.image = img; return; }
                if ([p hasPrefix:@"http"]) return;
                NSString *alt = SignedURL(p);
                if (!alt.length) return;
                NBLoadImage(alt, ^(UIImage *img2) {
                    if (img2 && [c.accessibilityIdentifier isEqualToString:want]) c.img.image = img2;
                });
            });
        }
    }
    return c;
}

- (void)collectionView:(UICollectionView *)cv didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    [cv deselectItemAtIndexPath:indexPath animated:NO];
    if (indexPath.item >= (NSInteger)_items.count) return;
    NSMutableDictionary *x = _items[indexPath.item];
    UIImage *local = x[@"local"];
    if (local) { [self showImage:local]; return; }
    NSString *p = NBS(x, @"reducePath");
    if (!p.length) p = NBS(x, @"path");
    if (!p.length) { NTToast(@"这张图没有地址"); return; }
    NBHUD(@"加载图片…");
    typeof(self) ws = self;
    NBLoadImage(p, ^(UIImage *img) {
        if (img) { NBHUDHide(); [ws showImage:img]; return; }
        if ([p hasPrefix:@"http"]) { NBHUDHide(); NTToast(@"图片加载失败"); return; }
        NBLoadImage(SignedURL(p), ^(UIImage *img2) {
            NBHUDHide();
            if (img2) [ws showImage:img2];
            else NTToast(@"图片加载失败");
        });
    });
}

- (void)showImage:(UIImage *)img {
    ImageViewerVC *v = [ImageViewerVC new];
    v.img = img;
    v.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:v animated:YES completion:nil];
}

- (void)longPress:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    CGPoint pt = [g locationInView:_cv];
    NSIndexPath *ip = [_cv indexPathForItemAtPoint:pt];
    if (!ip || ip.item >= (NSInteger)_items.count) return;
    [self menuFor:ip];
}

- (void)menuFor:(NSIndexPath *)indexPath {
    NSMutableDictionary *x = _items[indexPath.item];
    NSInteger op = [x[@"operateType"] integerValue];
    if (op == 3) { x[@"operateType"] = [x[@"id"] length] ? @2 : @0; [_cv reloadData]; [self refreshEmpty]; return; }
    NSInteger t = [x[@"type"] integerValue];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:nil message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:(t == 1 ? @"✓ 评论" : @"标为评论") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        x[@"type"] = @1; [self->_cv reloadData];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:(t == 2 ? @"✓ 点赞" : @"标为点赞") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        x[@"type"] = @2; [self->_cv reloadData];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        if ([x[@"id"] length]) { x[@"operateType"] = @3; [self->_cv reloadData]; [self refreshEmpty]; }
        else { [self->_items removeObjectAtIndex:indexPath.item]; [self->_cv reloadData]; [self refreshEmpty]; }
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)pickImage {
    if (_busy) { NTToast(@"上一张还在上传"); return; }
    NSInteger left = 9 - (NSInteger)_items.count;
    if (left <= 0) { NTToast(@"最多 9 张"); return; }
    __weak typeof(self) ws = self;
    NBPickImages(self, left, ^(NSArray<UIImage *> *imgs) { [ws addImages:imgs]; });
}

- (void)addImages:(NSArray<UIImage *> *)imgs {
    if (!imgs.count) return;
    NSMutableArray *q = [imgs mutableCopy];
    __block void (^next)(void);
    __weak typeof(self) ws = self;
    next = ^{
        UploadVC *me = ws; if (!me) return;
        if (!q.count) { [me->_cv reloadData]; NTToast(@"已添加"); return; }
        UIImage *img = q.firstObject; [q removeObjectAtIndex:0];
        NSData *d = UIImageJPEGRepresentation(img, 0.82);
        if (!d.length) { next(); return; }
        me->_busy = YES;
        NTToast([NSString stringWithFormat:@"上传中… %lu/%lu", (unsigned long)(imgs.count - q.count), (unsigned long)imgs.count]);
        UploadImageData(d, ^(NSString *path, NSString *msg) {
            me->_busy = NO;
            if (path.length) {
                [me->_items addObject:[@{@"path": path, @"id": @"", @"type": @1, @"operateType": @1} mutableCopy]];
                [me->_cv reloadData];
            } else {
                NTToast(msg ?: @"上传失败");
            }
            next();
        });
    };
    next();
}

- (void)closeModal {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)submit {
    NSMutableArray *list = [NSMutableArray array];
    for (NSDictionary *x in _items) {
        NSInteger op = [x[@"operateType"] integerValue];
        if (op == 0) continue;
        NSMutableDictionary *o = [NSMutableDictionary dictionary];
        o[@"path"] = NBS(x, @"path");
        o[@"wechatShareId"] = NBS(_it, @"id");
        o[@"operateType"] = @(op);
        o[@"type"] = @([x[@"type"] integerValue]);
        if ([NBS(x, @"id") length]) o[@"id"] = NBS(x, @"id");
        [list addObject:o];
    }
    if (!list.count) { NTToast(@"没有可提交的图片"); return; }
    self.navigationItem.rightBarButtonItem.enabled = NO;
    typeof(self) s = self;
    [API post:@"wechatShareTaskSupply/multiSubmit" body:@{@"list": list} done:^(id json, NSError *e) {
        s.navigationItem.rightBarButtonItem.enabled = YES;
        if (NBI(json, @"code") == 1) {
            NTToast(@"已提交");
            [[NSNotificationCenter defaultCenter] postNotificationName:@"NBRefresh" object:nil];
            if (s->_modalMode) [s dismissViewControllerAnimated:YES completion:nil];
            else [s.navigationController popViewControllerAnimated:YES];
        } else {
            NTToast(NBS(json, @"message").length ? NBS(json, @"message") : @"提交失败");
        }
    }];
}

@end

#pragma mark - 头条详情浮窗

#pragma mark - 液态玻璃材质


// 系统工具栏：透明背景，内含 bar button item，外观与按压缩放全部由系统渲染
static UIToolbar *NBGlassBar(NSArray *items, CGFloat w, CGFloat h) {
    UIToolbar *bar = [[UIToolbar alloc] initWithFrame:CGRectMake(0, 0, w, h)];
    bar.translucent = YES;
    bar.backgroundColor = UIColor.clearColor;
    bar.barTintColor = UIColor.clearColor;
    [bar setBackgroundImage:[UIImage new] forToolbarPosition:UIBarPositionAny barMetrics:UIBarMetricsDefault];
    [bar setShadowImage:[UIImage new] forToolbarPosition:UIBarPositionAny];
    bar.items = items;
    return bar;
}


#pragma mark - 液态玻璃胶囊按钮

// iOS 26 起 UIKit 给按钮加了真的液态玻璃样式：+prominentGlassButtonConfiguration / +glassButtonConfiguration。
// 本机 SDK 只有 16.5，头文件里没有这两个方法，所以按名字反射调用（系统有就用，没有退回老样式）。
static UIButtonConfiguration *NBButtonConfig(BOOL primary, NSString *title) {
    UIButtonConfiguration *cfg = nil;
    Class C = NSClassFromString(@"UIButtonConfiguration");
    SEL sel = NSSelectorFromString(primary ? @"prominentGlassButtonConfiguration" : @"glassButtonConfiguration");
    if (C && [C respondsToSelector:sel]) {
        IMP imp = [C methodForSelector:sel];
        id (*fn)(id, SEL) = (void *)imp;
        cfg = fn(C, sel);
    }
    if (!cfg) cfg = primary ? [UIButtonConfiguration filledButtonConfiguration]
                            : [UIButtonConfiguration grayButtonConfiguration];

    cfg.title = title;
    cfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    cfg.baseForegroundColor = primary ? UIColor.whiteColor : UIColor.labelColor;
    cfg.contentInsets = NSDirectionalEdgeInsetsMake(12, 20, 12, 20);
    cfg.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *in) {
        NSMutableDictionary *o = [in mutableCopy];
        o[NSFontAttributeName] = F(17, UIFontWeightSemibold);
        return o;
    };
    return cfg;
}

static UIButtonConfiguration *NBPillConfig(NSString *t) {
    UIButtonConfiguration *cfg = NBButtonConfig(NO, t);
    cfg.contentInsets = NSDirectionalEdgeInsetsMake(6, 14, 6, 14);
    cfg.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *in) {
        NSMutableDictionary *o = [in mutableCopy];
        o[NSFontAttributeName] = F(13, UIFontWeightMedium);
        return o;
    };
    return cfg;
}

@implementation NBGlassButton {
    UIButton *_btn;
}

- (instancetype)initWithTitle:(NSString *)t primary:(BOOL)p target:(id)tg action:(SEL)sel {
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    self.backgroundColor = UIColor.clearColor;

    _btn = [UIButton buttonWithType:UIButtonTypeSystem];
    _btn.tintColor = p ? CBlue() : UIColor.labelColor;
    _btn.configuration = NBButtonConfig(p, t);
    _btn.frame = self.bounds;
    _btn.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [_btn addTarget:tg action:sel forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_btn];
    return self;
}

- (void)setEnabled:(BOOL)e {
    _enabled = e;
    _btn.enabled = e;
    self.alpha = e ? 1.0 : 0.5;
}

@end

@interface TaskStatsVC : UITableViewController
- (instancetype)initWithTask:(NSDictionary *)it;
@end

@interface TaskSheetVC : UIViewController
@property (nonatomic, copy) void (^onChange)(void);
- (instancetype)initWithTask:(NSDictionary *)it;
@end

@implementation TaskSheetVC {
    NSDictionary *_it;
    UIScrollView *_scroll;
    CGFloat _contentH;
    NSString *_shareUrl;
    NSSet *_shareHave;
    BOOL _shareBusy;
}

- (instancetype)initWithTask:(NSDictionary *)it {
    self = [super init];
    if (self) {
        _it = it;
        _contentH = [self contentHeight];
        self.modalPresentationStyle = UIModalPresentationPageSheet;
        self.modalTransitionStyle = UIModalTransitionStyleCoverVertical;
        [self setupSheet];
    }
    return self;
}

// 交给系统：抓手横线、顶部圆角、下滑手势、背景材质全部原生
- (void)setupSheet {
    UISheetPresentationController *sc = self.sheetPresentationController;
    if (!sc) return;
    CGFloat maxH = UIScreen.mainScreen.bounds.size.height - 80;
    CGFloat h = _contentH;
    if (h < 260) h = 260;
    if (h > maxH) h = maxH;
    if (@available(iOS 16.0, *)) {
        sc.detents = @[[UISheetPresentationControllerDetent customDetentWithIdentifier:@"nb"
            resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> ctx) { return h; }]];
    } else {
        sc.detents = @[UISheetPresentationControllerDetent.mediumDetent];
    }
    sc.prefersGrabberVisible = YES;
    sc.preferredCornerRadius = 24;
    sc.prefersScrollingExpandsWhenScrolledToEdge = NO;
}

- (CGFloat)contentHeight {
    CGFloat w = UIScreen.mainScreen.bounds.size.width;
    UIFont *tf = F(16, UIFontWeightSemibold);
    NSString *title = TaskTitle(_it);
    CGRect tr = [title boundingRectWithSize:CGSizeMake(w - 36, MAXFLOAT) options:NSStringDrawingUsesLineFragmentOrigin attributes:@{NSFontAttributeName: tf} context:nil];
    CGFloat titleH = ceil(tr.size.height);
    if (titleH > 66) titleH = 66;
    NSArray *bits = TypeBits(NBI(_it, @"isType"));
    CGFloat rowsH = bits.count ? bits.count * 28 : 22;
    BOOL canUp = (NBI(_it, @"isType") & (1 | 2 | 8 | 16)) != 0;
    NSInteger btnN = 1 + 1 + (canUp ? 1 : 0) + 1;
    return 30 + titleH + 8 + 26 + rowsH + 18 + btnN * 60 - 10 + 30;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = CPanel();

    _scroll = [UIScrollView new];
    _scroll.frame = self.view.bounds;
    _scroll.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _scroll.showsVerticalScrollIndicator = NO;
    _scroll.alwaysBounceVertical = NO;
    [self.view addSubview:_scroll];

    [self build];
    [API post:@"wechatShareTaskReadLog/doRecord" body:@{@"readFrom": @4, @"wechatShareTaskId": NBS(_it, @"id")} done:^(id json, NSError *e) {}];
}

- (void)build {
    CGFloat w = self.view.bounds.size.width;

    UIFont *tf = F(16, UIFontWeightSemibold);
    NSString *title = TaskTitle(_it);
    CGRect tr = [title boundingRectWithSize:CGSizeMake(w - 36, MAXFLOAT) options:NSStringDrawingUsesLineFragmentOrigin attributes:@{NSFontAttributeName: tf} context:nil];
    CGFloat titleH = ceil(tr.size.height);
    if (titleH > 66) titleH = 66;

    NSArray *bits = TypeBits(NBI(_it, @"isType"));
    BOOL canShare = YES;
    BOOL canUp = (NBI(_it, @"isType") & (1 | 2 | 8 | 16)) != 0;

    CGFloat pad = 18;
    CGFloat y = 30;
    UILabel *tl = [UILabel new];
    tl.text = title;
    tl.font = tf;
    tl.textColor = CLabel();
    tl.numberOfLines = 3;
    tl.frame = CGRectMake(pad, y, w - pad * 2, titleH);
    [_scroll addSubview:tl];
    y += titleH + 8;

    BOOL all = TaskAllDone(_it);
    UILabel *ml = [UILabel new];
    NSString *src = SourceName(NBI(_it, @"urlType"));
    if (!src.length) src = NBS(_it, @"nbMedia");
    ml.text = [NSString stringWithFormat:@"%@ · %@ · %@", all ? @"已完成" : @"待完成", Day10(NBS(_it, @"createTime")), src.length ? src : @"未知来源"];
    if (NBExpired(_it)) ml.text = [ml.text stringByAppendingString:@" · 已过期"];
    ml.font = F(12, UIFontWeightRegular);
    ml.textColor = all ? CGreen() : COrange();
    ml.frame = CGRectMake(pad, y, w - pad * 2, 18);
    [_scroll addSubview:ml];
    y += 26;

    if (!bits.count) {
        UILabel *l = [UILabel new];
        l.text = @"该头条没有截图要求";
        l.font = F(13, UIFontWeightRegular);
        l.textColor = CLabel2();
        l.frame = CGRectMake(pad, y, w - pad * 2, 22);
        [_scroll addSubview:l];
    } else {
        for (NSNumber *n in bits) {
            BOOL ok = DoneForType(_it, n.integerValue);
            UILabel *l = [UILabel new];
            l.text = [NSString stringWithFormat:@"%@  %@", TypeName(n.integerValue), ok ? @"已完成" : @"待完成"];
            l.font = F(14, UIFontWeightRegular);
            l.textColor = ok ? CGreen() : CLabel();
            l.frame = CGRectMake(pad, y, w - pad * 2, 22);
            [_scroll addSubview:l];
            y += 28;
        }
    }
    y += 18;

    // 三个动作竖排，每个都是整宽的长条胶囊；需要截图的头条高亮「上传截图」，纯分享头条高亮「完成分享」
    NSMutableArray *tt = [NSMutableArray array];
    NSMutableArray *ss = [NSMutableArray array];
    NSMutableArray *pp = [NSMutableArray array];
    if (canUp) { [tt addObject:@"上传截图"]; [ss addObject:@"doUpload"]; [pp addObject:@(YES)]; }
    if (canShare) { [tt addObject:@"完成分享"]; [ss addObject:@"doShare"]; [pp addObject:@(canUp ? NO : YES)]; }
    [tt addObject:@"阅读原文"]; [ss addObject:@"openRead"]; [pp addObject:@(NO)];
    [tt addObject:@"头条数据"]; [ss addObject:@"openStats"]; [pp addObject:@(NO)];
    CGFloat by = y;
    for (NSInteger i = 0; i < (NSInteger)tt.count; i++) {
        NBGlassButton *btn = [[NBGlassButton alloc] initWithTitle:tt[i]
                                                        primary:[pp[i] boolValue]
                                                         target:self
                                                         action:NSSelectorFromString(ss[i])];
        btn.frame = CGRectMake(pad, by, w - pad * 2, 50);
        btn.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        [_scroll addSubview:btn];
        by += 60;
    }

    _scroll.contentSize = CGSizeMake(w, by + 30);
}

- (void)closeThen:(void (^)(void))done {
    [self dismissViewControllerAnimated:YES completion:done];
}

- (void)openStats {
    NSDictionary *t = _it;
    [self closeThen:^{
        UINavigationController *nav = NBMainNav();
        if (!nav) { NTToast(@"页面打开失败"); return; }
        [nav pushViewController:[[TaskStatsVC alloc] initWithTask:t] animated:YES];
    }];
}

- (void)openRead {
    NSString *u = NBS(_it, @"wechatArticleUrl");
    if (!u.length) {
        // 归档/流水里翻出来的旧头条没有原文地址，按 id 现取一次落地页
        NSString *sid = NBS(_it, @"id");
        if (!sid.length) { NTToast(@"没有原文链接"); return; }
        NSString *uid = NBS(UserInfo(), @"userId");
        NTToast(@"正在找原文…");
        [API post:@"wechatShareTask/getShareInfo" body:@{@"wechat_share_task_id": sid, @"user_id": uid ?: @""} done:^(id json, NSError *e) {
            NSString *url = NBS(NBV(json, @"data"), @"shareUrl");
            if (!url.length) { NTToast(@"没有原文链接"); return; }
            [[UIApplication sharedApplication] openURL:[NSURL URLWithString:url] options:@{} completionHandler:nil];
        }];
        return;
    }
    [self closeThen:^{
        [[UIApplication sharedApplication] openURL:[NSURL URLWithString:u] options:@{} completionHandler:nil];
    }];
}

// 点「完成分享」先查已获得渠道，再弹中央面板让用户选单个渠道或全部完成
- (void)doShare {
    if (_shareBusy) return;
    NSString *sid = NBS(_it, @"id");
    if (!sid.length) { NTToast(@"没有可分享的头条"); return; }
    _shareBusy = YES;
    typeof(self) w = self;
    NBHUD(@"正在检查已获得的分享分…");
    ShareFetchState(sid, ^(NSString *u, NSSet *have) {
        NBHUDHide();
        TaskSheetVC *ss = w;
        if (!ss) return;
        ss->_shareBusy = NO;
        if (!u.length || !have) { NTToast(@"查询分享分失败，稍后再试"); return; }
        ss->_shareUrl = u;
        ss->_shareHave = have;
        [ss showShareAlert];
    });
}

// 中央原生系统弹窗：三个渠道按钮（已得分的禁用不亮）+ 全部完成
- (void)showShareAlert {
    if (self.presentedViewController) {
        typeof(self) w = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            TaskSheetVC *ss = w;
            if (ss && ss.view.window) [ss showShareAlert];
        });
        return;
    }
    NSSet *have = _shareHave ?: [NSSet set];
    NSArray<NSNumber *> *miss = ShareMissingTypes(have);
    NSInteger got = 3 - (NSInteger)miss.count;
    NSString *msg = miss.count ? [NSString stringWithFormat:@"已得 %ld/3，还差：%@", (long)got, ShareMissingText(miss)] : @"分享分已满 3/3，不用再补";
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"完成分享" message:msg preferredStyle:UIAlertControllerStyleAlert];
    typeof(self) w = self;
    NSArray<NSNumber *> *allTypes = @[@560, @561, @565];
    for (NSNumber *n in allTypes) {
        NSInteger t = n.integerValue;
        BOOL ok = [have containsObject:n];
        NSString *name = ShareChannelName(t);
        NSString *tt = ok ? [NSString stringWithFormat:@"%@ · 已得 1 分", name] : [NSString stringWithFormat:@"%@ · +1 分", name];
        UIAlertAction *a = [UIAlertAction actionWithTitle:tt style:UIAlertActionStyleDefault handler:^(UIAlertAction *act) {
            TaskSheetVC *ss = w;
            if (ss) [ss shareSingleChannel:t];
        }];
        a.enabled = !ok;
        [ac addAction:a];
    }
    NSString *allTitle = miss.count ? [NSString stringWithFormat:@"全部完成（补 %ld 个）", (long)miss.count] : @"全部完成（已满）";
    UIAlertAction *all = [UIAlertAction actionWithTitle:allTitle style:UIAlertActionStyleDefault handler:^(UIAlertAction *act) {
        TaskSheetVC *ss = w;
        if (ss) [ss shareAllMissing];
    }];
    all.enabled = miss.count > 0;
    [ac addAction:all];
    [ac addAction:[UIAlertAction actionWithTitle:@"关闭" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

// 单个渠道按钮：只给这一个渠道发一次，不碰其它渠道
- (void)shareSingleChannel:(NSInteger)t {
    if (_shareBusy) return;
    NSString *sid = NBS(_it, @"id");
    NSString *u = _shareUrl;
    if (!sid.length || !u.length) { NTToast(@"分享链接还没取到，重新点一次完成分享"); return; }
    _shareBusy = YES;
    typeof(self) w = self;
    NBHUD([NSString stringWithFormat:@"正在发送%@分享加分…", ShareChannelName(t)]);
    ShareHitChannel(sid, u, t, ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            ShareTypesFor(sid, ^(NSSet *after) {
                NBHUDHide();
                TaskSheetVC *ss = w;
                if (!ss) return;
                ss->_shareBusy = NO;
                ss->_shareHave = after ?: [NSSet set];
                NSArray<NSNumber *> *miss = ShareMissingTypes(ss->_shareHave);
                if ([ss->_shareHave containsObject:@(t)]) {
                    if (!miss.count) NTToast(@"分享分已补满 3/3");
                    else NTToast([NSString stringWithFormat:@"%@分享分 +1（已得 %ld/3）", ShareChannelName(t), (long)(3 - (NSInteger)miss.count)]);
                    if (ss.onChange) ss.onChange();
                } else {
                    NTToast([NSString stringWithFormat:@"%@没记上，可能还在冷却期，稍后再点一次", ShareChannelName(t)]);
                }
                [ss showShareAlert];
            });
        });
    });
}

// 全部完成：只在缺失渠道里补齐，已得分的渠道一个都不重打
- (void)shareAllMissing {
    if (_shareBusy) return;
    NSString *sid = NBS(_it, @"id");
    NSString *u = _shareUrl;
    if (!sid.length || !u.length) { NTToast(@"分享链接还没取到，重新点一次完成分享"); return; }
    NSSet *have = _shareHave ?: [NSSet set];
    NSArray<NSNumber *> *miss0 = ShareMissingTypes(have);
    if (!miss0.count) { [self showShareAlert]; return; }
    NSInteger before = 3 - (NSInteger)miss0.count;
    _shareBusy = YES;
    typeof(self) w = self;
    NBHUD([NSString stringWithFormat:@"正在补齐%@…", ShareMissingText(miss0)]);
    SharePushMissing(sid, u, have, ^(NSSet *after) {
        NBHUDHide();
        TaskSheetVC *ss = w;
        if (!ss) return;
        ss->_shareBusy = NO;
        ss->_shareHave = after ?: [NSSet set];
        NSArray<NSNumber *> *miss = ShareMissingTypes(ss->_shareHave);
        NSInteger got = 3 - (NSInteger)miss.count;
        if (!miss.count) NTToast(@"分享分已补满 3/3");
        else if (got > before) NTToast([NSString stringWithFormat:@"已补到 %ld/3，还差%@", (long)got, ShareMissingText(miss)]);
        else NTToast([NSString stringWithFormat:@"这次没补上，还差%@，可能还在冷却期，稍后再试", ShareMissingText(miss)]);
        if (ss.onChange) ss.onChange();
        [ss showShareAlert];
    });
}

- (void)doUpload {
    NSDictionary *task = _it;
    [self closeThen:^{
        UploadVC *up = [[UploadVC alloc] initWithTask:task];
        up.modalMode = YES;
        UINavigationController *n2 = [[UINavigationController alloc] initWithRootViewController:up];
        n2.modalPresentationStyle = UIModalPresentationFullScreen;
        [TopVC() presentViewController:n2 animated:YES completion:nil];
    }];
}

@end

#pragma mark - 历史补录

@interface FixVC : UITableViewController
@end

@implementation FixVC {
    NSMutableArray *_rows;
    BOOL _busy;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"历史补录";
    _rows = [NSMutableArray array];
    self.tableView.rowHeight = 72;
    self.tableView.backgroundView = [self emptyView:@"暂无待补录头条"];
    self.tableView.backgroundView.hidden = YES;
    [self load];
}

- (void)load {
    if (_busy) return;
    _busy = YES;
    typeof(self) s = self;
    NSString *sk = SessKey();
    FetchAllTasks(nil, @"live", nil, nil, ^(NSArray *all, BOOL failed) {
        if (![sk isEqualToString:SessKey()]) return;
        s->_busy = NO;
        if (failed && s->_rows.count) { [s.tableView reloadData]; return; }
        [s->_rows removeAllObjects];
        for (NSDictionary *it in all) {
            if (![it isKindOfClass:NSDictionary.class]) continue;
            if (!TypeBits(NBI(it, @"isType")).count) continue;
            if (TaskAllDone(it)) continue;
            [s->_rows addObject:it];
        }
        [s.tableView reloadData];
        s.tableView.backgroundView.hidden = s->_rows.count > 0;
    });
}

- (UIView *)emptyView:(NSString *)t {
    UILabel *l = [UILabel new];
    l.text = t;
    l.font = F(14, UIFontWeightRegular);
    l.textColor = CLabel3();
    l.textAlignment = NSTextAlignmentCenter;
    l.numberOfLines = 0;
    return l;
}

- (void)refreshEmpty {
    self.tableView.backgroundView.hidden = _rows.count > 0;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return _rows.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *c = [tableView dequeueReusableCellWithIdentifier:@"fix"];
    if (!c) c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"fix"];
    NSDictionary *it = _rows[indexPath.row];
    c.textLabel.text = TaskTitle(it);
    c.textLabel.font = F(15, UIFontWeightRegular);
    c.textLabel.numberOfLines = 1;
    NSMutableArray *names = [NSMutableArray array];
    for (NSNumber *n in PendingTypes(it)) [names addObject:TypeName(n.integerValue)];
    NSString *sub = [NSString stringWithFormat:@"%@ · 待补 %@", Expired(it) ? @"已过期" : @"进行中", [names componentsJoinedByString:@"/"]];
    c.detailTextLabel.text = sub;
    c.detailTextLabel.font = F(12, UIFontWeightRegular);
    c.detailTextLabel.textColor = Expired(it) ? COrange() : CLabel2();
    c.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return c;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row >= (NSInteger)_rows.count) return;
    TaskSheetVC *s = [[TaskSheetVC alloc] initWithTask:_rows[indexPath.row]];
    s.onChange = ^{ [self load]; };
    [self presentViewController:s animated:YES completion:nil];
}

@end


// 打开苹果版最新安装包：优先取更新源 json 里的 url，失败回落内置地址
static void NBOpenLatestIPA(void) {
    NSURL *u0 = [NSURL URLWithString:kUpdateURL ?: @""];
    if (!u0.scheme.length || !u0.host.length) {
        [[UIApplication sharedApplication] openURL:[NSURL URLWithString:kPortIPA] options:@{} completionHandler:nil];
        return;
    }
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:u0];
    r.timeoutInterval = 10;
    r.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    [[[NSURLSession sharedSession] dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
        id j = (d.length && !e) ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        NSString *u = NBS(j, @"url");
        dispatch_async(dispatch_get_main_queue(), ^{
            NSString *go = u.length ? u : kPortIPA;
            [[UIApplication sharedApplication] openURL:[NSURL URLWithString:go] options:@{} completionHandler:nil];
        });
    }] resume];
}

static NSInteger VerCmp(NSString *a, NSString *b) {
    NSArray *x = [a length] ? [a componentsSeparatedByString:@"."] : @[];
    NSArray *y = [b length] ? [b componentsSeparatedByString:@"."] : @[];
    NSInteger n = MAX(x.count, y.count);
    for (NSInteger i = 0; i < n; i++) {
        NSInteger p = i < (NSInteger)x.count ? [x[i] integerValue] : 0;
        NSInteger q = i < (NSInteger)y.count ? [y[i] integerValue] : 0;
        if (p != q) return p > q ? 1 : -1;
    }
    return 0;
}

// 记事本最新版本：取更新源里的 appVersion，再扫官方公告（消息通知）正文里的版本号，取最高
static void NBAppVerRefresh(void (^done)(NSString *ver)) {
    dispatch_group_t g = dispatch_group_create();
    __block NSString *best = NBAppVer();
    dispatch_group_enter(g);
    [API postForm:@"notice/myList" body:@{@"pageNo": @1, @"pageSize": @20} done:^(id json, NSError *e) {
        NSArray *list = NBA(NBV(json[@"data"], @"list"));
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"(\\d{1,2}\\.\\d{1,2}\\.\\d{1,3}(?:\\.\\d{1,4})?)" options:0 error:nil];
        for (NSDictionary *it in list) {
            if (![it isKindOfClass:NSDictionary.class]) continue;
            NSString *txt = [NSString stringWithFormat:@"%@ %@", NBS(it, @"title"), StripHTML(NBS(it, @"content"))];
            [re enumerateMatchesInString:txt options:0 range:NSMakeRange(0, txt.length) usingBlock:^(NSTextCheckingResult *m, NSMatchingFlags fl, BOOL *stop) {
                NSString *v = [txt substringWithRange:m.range];
                if (VerCmp(v, best) > 0) best = v;
            }];
        }
        dispatch_group_leave(g);
    }];
    dispatch_group_notify(g, dispatch_get_main_queue(), ^{
        if (best.length) {
            NBAppVerStore(best);
            [[NSNotificationCenter defaultCenter] postNotificationName:NBAppVerChanged object:nil];
        }
        if (done) done(NBAppVer());
    });
}

#pragma mark - 锁屏

@interface LockVC : UIViewController
@end

@implementation LockVC

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = DY(18,18,20, 0,0,0);

    UILabel *ic = [[UILabel alloc] initWithFrame:CGRectMake(0, self.view.bounds.size.height / 2 - 130, self.view.bounds.size.width, 44)];
    ic.text = @"\U0001F512";
    ic.font = [UIFont systemFontOfSize:40];
    ic.textAlignment = NSTextAlignmentCenter;
    ic.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [self.view addSubview:ic];

    UILabel *nm = [[UILabel alloc] initWithFrame:CGRectMake(0, self.view.bounds.size.height / 2 - 76, self.view.bounds.size.width, 24)];
    nm.text = NBS(UserInfo(), @"name").length ? NBS(UserInfo(), @"name") : @"记事本助手";
    nm.font = F(18, UIFontWeightSemibold);
    nm.textColor = UIColor.whiteColor;
    nm.textAlignment = NSTextAlignmentCenter;
    nm.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [self.view addSubview:nm];

    UILabel *tip = [[UILabel alloc] initWithFrame:CGRectMake(0, self.view.bounds.size.height / 2 - 44, self.view.bounds.size.width, 20)];
    tip.text = @"已开启解锁保护";
    tip.font = F(13, UIFontWeightRegular);
    tip.textColor = [UIColor.whiteColor colorWithAlphaComponent:0.6];
    tip.textAlignment = NSTextAlignmentCenter;
    tip.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [self.view addSubview:tip];

    NBGlassButton *b = [[NBGlassButton alloc] initWithTitle:@"面容 ID 解锁" primary:YES target:self action:@selector(unlock)];
    b.frame = CGRectMake(40, self.view.bounds.size.height / 2 + 20, self.view.bounds.size.width - 80, 50);
    b.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleTopMargin;
    [self.view addSubview:b];

    NBGlassButton *out = [[NBGlassButton alloc] initWithTitle:@"退出登录" primary:NO target:self action:@selector(logout)];
    out.frame = CGRectMake(40, CGRectGetMaxY(b.frame) + 12, self.view.bounds.size.width - 80, 44);
    [self.view addSubview:out];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self unlock];
}

- (void)unlock {
    LAContext *ctx = [LAContext new];
    NSError *err = nil;
    if (![ctx canEvaluatePolicy:LAPolicyDeviceOwnerAuthentication error:&err]) {
        NTToast(@"请先在系统设置里录入面容 ID");
        return;
    }
    [ctx evaluatePolicy:LAPolicyDeviceOwnerAuthentication localizedReason:@"解锁记事本助手" reply:^(BOOL ok, NSError *e) {
        if (!ok) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            id d = UIApplication.sharedApplication.delegate;
            if ([d respondsToSelector:@selector(lockOff)]) [d performSelector:@selector(lockOff)];
        });
    }];
}

- (void)logout {
    id d = UIApplication.sharedApplication.delegate;
    if ([d respondsToSelector:@selector(lockOff)]) [d performSelector:@selector(lockOff)];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"NBLogout" object:nil];
}

@end

#pragma mark - 小工具


// 服务端下发的 telephone 是脱敏串，中间四位只有本机自己能记住：
// 短信登录时用的是用户亲手输入的完整号，改号成功后服务端也会回完整号，这两处各存一份。
static NSString *NBPhoneKey(void) {
    NSDictionary *u = UserInfo();
    NSString *k = NBS(u, @"userId");
    if (!k.length) k = NBS(u, @"userName");
    if (!k.length) k = NBS(u, @"username");
    return k.length ? [@"nb.phone." stringByAppendingString:k] : @"";
}
static void NBPhoneSave(NSString *p) {
    NSString *k = NBPhoneKey();
    if (!k.length || p.length != 11 || [p rangeOfString:@"*"].location != NSNotFound) return;
    [[NSUserDefaults standardUserDefaults] setObject:p forKey:k];
    [[NSUserDefaults standardUserDefaults] synchronize];
}
static NSString *NBPhoneFull(void) {
    NSString *k = NBPhoneKey();
    return k.length ? ([[NSUserDefaults standardUserDefaults] stringForKey:k] ?: @"") : @"";
}
// 展示用：完整号优先，本机没存过就照实显示服务端的脱敏值
static NSString *PhoneShow(void) {
    NSString *p = NBS(UserInfo(), @"telephone");
    if (p.length == 11 && [p rangeOfString:@"*"].location == NSNotFound) { NBPhoneSave(p); return p; }
    NSString *full = NBPhoneFull();
    if (full.length == 11) return full;
    return p.length ? p : @"—";
}

#pragma mark - 账号簿

// 服务端没有「按昵称查工号」的接口（org/loadOrgAndUserList 要管理员权限），
// 所以在本机攒一本小册子：凡是接口里带回 name + 工号的地方都收进来，另支持手动添加
static NSString *NBBookKey(void) {
    NSString *u = NBS(UserInfo(), @"userId");
    if (!u.length) u = NBS(UserInfo(), @"userName");
    return u.length ? [@"nb.book." stringByAppendingString:u] : @"nb.book";
}
static NSMutableArray *NBBookLoad(void) {
    NSArray *a = [[NSUserDefaults standardUserDefaults] arrayForKey:NBBookKey()];
    NSMutableArray *r = [NSMutableArray array];
    if ([a isKindOfClass:NSArray.class])
        for (id it in a) if ([it isKindOfClass:NSDictionary.class]) [r addObject:it];
    return r;
}
static void NBBookStore(NSArray *a) {
    [[NSUserDefaults standardUserDefaults] setObject:a forKey:NBBookKey()];
    [[NSUserDefaults standardUserDefaults] synchronize];
}
static NSString *NBTrim(NSString *s) {
    return [(s ?: @"") stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}
static void NBBookLearnFull(NSString *name, NSString *acct, NSString *uid) {
    name = NBTrim(name);
    acct = NBTrim(acct);
    uid = NBTrim(uid);
    if (!acct.length || acct.length > 24) return;
    if ([acct rangeOfString:@"*"].location != NSNotFound) return;
    if (name.length > 24) name = [name substringToIndex:24];
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    info[@"n"] = name.length ? name : acct;
    info[@"u"] = acct;
    info[@"t"] = @([[NSDate date] timeIntervalSince1970]);
    if (uid.length) info[@"id"] = uid;
    NSMutableArray *a = NBBookLoad();
    for (NSInteger i = 0; i < (NSInteger)a.count; i++) {
        NSDictionary *d = a[i];
        if (![NBS(d, @"u") isEqualToString:acct]) continue;
        if (!name.length || [name isEqualToString:NBS(d, @"n")]) {
            // 名字没变，但这次带来了 userId，补进去
            if (uid.length && !NBS(d, @"id").length) {
                NSMutableDictionary *m = [d mutableCopy];
                m[@"id"] = uid;
                a[i] = m;
                NBBookStore(a);
            }
            return;
        }
        a[i] = info;
        NBBookStore(a);
        return;
    }
    [a insertObject:info atIndex:0];
    if (a.count > 500) [a removeObjectsInRange:NSMakeRange(500, a.count - 500)];
    NBBookStore(a);
}

static void NBBookLearn(NSString *name, NSString *acct) { NBBookLearnFull(name, acct, nil); }

static BOOL LockOn(void) { return [[NSUserDefaults standardUserDefaults] boolForKey:@"nb.lock"]; }
static void SetLockOn(BOOL on) {
    [[NSUserDefaults standardUserDefaults] setBool:on forKey:@"nb.lock"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

#pragma mark - 网页文档

// 把服务端 HTML 片段包一层基础样式（跟随深浅色）
static NSString *NBDocHTML(NSString *body) {
    return [NSString stringWithFormat:@"<meta name='viewport' content='width=device-width,initial-scale=1,maximum-scale=3'><style>body{margin:0;padding:16px 16px 32px;font:16px/1.65 -apple-system;color:#1C1C1E;background:#fff;-webkit-text-size-adjust:100%%}p{margin:0 0 10px}img{max-width:100%%;height:auto;border-radius:8px;vertical-align:middle}a{color:#0A84FF}.nb-h{font-size:19px;font-weight:600;margin:0 0 12px}.nb-cap{font-size:12px;color:#8E8E93;margin:0 0 14px}.nb-q{font-size:12px;color:#8E8E93;margin:14px 0 6px}.nb-block{background:#F7F7F9;border-radius:12px;padding:12px 14px;margin:0 0 14px}.nb-off{color:#0A84FF;font-weight:600}.nb-me{color:#1C1C1E;font-weight:600}.nb-sep{height:1px;background:#E5E5EA;margin:16px 0}@media (prefers-color-scheme:dark){body{background:#000;color:#EDEDF0}.nb-block{background:#1C1C1E}.nb-me{color:#EDEDF0}.nb-sep{background:#38383A}}</style>%@", body ?: @"" ];
}

@interface WebDocVC : UIViewController
- (instancetype)initWithTitle:(NSString *)t url:(NSString *)u;
- (instancetype)initWithTitle:(NSString *)t html:(NSString *)h;
@end

@implementation WebDocVC {
    NSString *_t;
    NSString *_u;
    NSString *_h;
    WKWebView *_wv;
}

- (instancetype)initWithTitle:(NSString *)t url:(NSString *)u {
    self = [super init];
    if (self) { _t = [t copy]; _u = [u copy]; }
    return self;
}

- (instancetype)initWithTitle:(NSString *)t html:(NSString *)h {
    self = [super init];
    if (self) { _t = [t copy]; _h = [h copy]; }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = _t;
    self.view.backgroundColor = CGroupBG();
    NSString *js = @"(function(){if(document.getElementById('nbDark'))return;var s=document.createElement('style');s.id='nbDark';s.textContent=\"@media (prefers-color-scheme:dark){html{background:#000!important;color-scheme:dark}body{background:#000!important;color:#EDEDF0!important}body *:not(a):not(a *){color:#EDEDF0!important;background-color:transparent!important;border-color:#3A3A3C!important}a,a *{color:#0A84FF!important}}\";document.documentElement.appendChild(s);})()";
    WKUserContentController *uc = [WKUserContentController new];
    [uc addUserScript:[[WKUserScript alloc] initWithSource:js injectionTime:WKUserScriptInjectionTimeAtDocumentEnd forMainFrameOnly:YES]];
    WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
    cfg.userContentController = uc;
    _wv = [[WKWebView alloc] initWithFrame:self.view.bounds configuration:cfg];
    _wv.opaque = NO;
    _wv.backgroundColor = CGroupBG();
    _wv.scrollView.backgroundColor = CGroupBG();
    _wv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:_wv];
    if (_h.length) {
        [_wv loadHTMLString:NBDocHTML(_h) baseURL:[NSURL URLWithString:kHost]];
    } else {
        NSURL *uu = [NSURL URLWithString:_u];
        if (uu) [_wv loadRequest:[NSURLRequest requestWithURL:uu]];
    }
}

@end

#pragma mark - 修改密码

#pragma mark - 用户反馈

static void NBPreviewImage(UIViewController *from, UIImage *img);

@interface FeedbackVC : UIViewController <UITextViewDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate>
@end

@implementation FeedbackVC {
    UITextView *_tv;
    UILabel *_ph;
    NBGlassButton *_btn;
    UIScrollView *_sv;
    UIView *_strip;
    NSMutableArray *_imgs;
    NSMutableArray *_thumbs;
    BOOL _busy;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"用户反馈";
    self.view.backgroundColor = CGroupBG();
    _imgs = [NSMutableArray array];
    _thumbs = [NSMutableArray array];

    _sv = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    _sv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _sv.alwaysBounceVertical = YES;
    _sv.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    [self.view addSubview:_sv];

    CGFloat w = self.view.bounds.size.width;

    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(16, 16, w - 32, 200)];
    card.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    NBCorners(card, 12);
    card.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [_sv addSubview:card];

    _tv = [[UITextView alloc] initWithFrame:CGRectMake(12, 12, card.bounds.size.width - 24, 176)];
    _tv.font = F(15, UIFontWeightRegular);
    _tv.textColor = CLabel();
    _tv.backgroundColor = UIColor.clearColor;
    _tv.delegate = self;
    _tv.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [card addSubview:_tv];

    _ph = [[UILabel alloc] initWithFrame:CGRectMake(16, 20, card.bounds.size.width - 32, 20)];
    _ph.text = @"请描述你遇到的问题或建议";
    _ph.font = F(15, UIFontWeightRegular);
    _ph.textColor = CLabel3();
    [card addSubview:_ph];

    _strip = [[UIView alloc] initWithFrame:CGRectMake(0, 228, w, 72)];
    _strip.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [_sv addSubview:_strip];

    _btn = [[NBGlassButton alloc] initWithTitle:@"提交" primary:YES target:self action:@selector(submit)];
    _btn.frame = CGRectMake(16, 316, w - 32, 48);
    _btn.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [_sv addSubview:_btn];

    _sv.contentSize = CGSizeMake(w, CGRectGetMaxY(_btn.frame) + 40);
    [self rebuildStrip];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(kb:) name:UIKeyboardWillChangeFrameNotification object:nil];
}

- (void)dealloc { [[NSNotificationCenter defaultCenter] removeObserver:self]; }

- (void)kb:(NSNotification *)n {
    CGRect r = [n.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGFloat h = MAX(0, self.view.bounds.size.height - [self.view convertRect:r fromView:nil].origin.y);
    _sv.contentInset = UIEdgeInsetsMake(0, 0, h, 0);
    _sv.scrollIndicatorInsets = _sv.contentInset;
}

- (void)rebuildStrip {
    for (UIView *v in _strip.subviews) [v removeFromSuperview];
    CGFloat x = 16, s = 72, gap = 10;
    NSInteger n = _imgs.count;
    for (NSInteger i = 0; i < n; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(x + i * (s + gap), 0, s, s);
        b.tag = 900 + i;
        b.backgroundColor = UIColor.tertiarySystemFillColor;
        b.clipsToBounds = YES;
        NBCorners(b, 10);
        UIImage *im = i < (NSInteger)_thumbs.count ? _thumbs[i] : nil;
        [b setImage:im forState:UIControlStateNormal];
        b.imageView.contentMode = UIViewContentModeScaleAspectFill;
        b.imageView.clipsToBounds = YES;
        [b addTarget:self action:@selector(tapThumb:) forControlEvents:UIControlEventTouchUpInside];
        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(longThumb:)];
        lp.minimumPressDuration = 0.5;
        [b addGestureRecognizer:lp];
        [_strip addSubview:b];
    }
    if (n < 3) {
        UIButton *add = [UIButton buttonWithType:UIButtonTypeCustom];
        add.frame = CGRectMake(x + n * (s + gap), 0, s, s);
        add.backgroundColor = UIColor.secondarySystemFillColor;
        NBCorners(add, 10);
        [add setTitle:@"+" forState:UIControlStateNormal];
        [add setTitleColor:CLabel2() forState:UIControlStateNormal];
        add.titleLabel.font = F(30, UIFontWeightLight);
        [add addTarget:self action:@selector(addTapped) forControlEvents:UIControlEventTouchUpInside];
        [_strip addSubview:add];
    }
}

// 点按：全屏查看
- (void)tapThumb:(UIButton *)b {
    NSInteger i = b.tag - 900;
    if (i < 0 || i >= (NSInteger)_thumbs.count) return;
    UIImage *im = _thumbs[i];
    if (im) NBPreviewImage(self, im);
}

// 长按：确认后删除
- (void)longThumb:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    NSInteger i = g.view.tag - 900;
    if (i < 0 || i >= (NSInteger)_imgs.count) return;
    NBConfirm(@"删除这张图片？", @"长按删除，点按可放大查看", @"删除", YES, ^{
        FeedbackVC *me = self;
        if (!me) return;
        if (i >= (NSInteger)me->_imgs.count) return;
        [me->_imgs removeObjectAtIndex:i];
        if (i < (NSInteger)me->_thumbs.count) [me->_thumbs removeObjectAtIndex:i];
        [me rebuildStrip];
        NTToast(@"已删除");
    });
}

- (void)addTapped {
    if (_busy) { NTToast(@"图片还在上传"); return; }
    NSInteger left = 3 - (NSInteger)_imgs.count;
    if (left <= 0) { NTToast(@"最多 3 张图片"); return; }
    __weak typeof(self) ws = self;
    NBPickImages(self, left, ^(NSArray<UIImage *> *imgs) { [ws addImages:imgs]; });
}

- (void)addImages:(NSArray<UIImage *> *)imgs {
    if (!imgs.count) return;
    NSMutableArray *q = [imgs mutableCopy];
    __block void (^next)(void);
    __weak typeof(self) ws = self;
    next = ^{
        FeedbackVC *me = ws; if (!me) return;
        if (!q.count) { [me rebuildStrip]; NTToast(@"已添加"); return; }
        UIImage *img = q.firstObject; [q removeObjectAtIndex:0];
        NSData *d = UIImageJPEGRepresentation(img, 0.8);
        if (!d.length) { next(); return; }
        me->_busy = YES;
        NTToast([NSString stringWithFormat:@"上传中… %lu/%lu", (unsigned long)(imgs.count - q.count), (unsigned long)imgs.count]);
        UploadImageData(d, ^(NSString *path, NSString *msg) {
            me->_busy = NO;
            if (path.length) {
                [me->_imgs addObject:path];
                [me->_thumbs addObject:img];
                [me rebuildStrip];
            } else {
                NTToast(msg ?: @"上传失败");
            }
            next();
        });
    };
    next();
}

- (void)textViewDidChange:(UITextView *)textView { _ph.hidden = textView.text.length > 0; }

- (void)submit {
    NSString *t = [_tv.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!t.length && !_imgs.count) { NTToast(@"请填写反馈内容"); return; }
    if (_busy) { NTToast(@"图片还在上传"); return; }
    _btn.enabled = NO;
    NSDictionary *body;
    if (_imgs.count) {
        NSMutableString *h = [t mutableCopy];
        if (!h) h = [NSMutableString string];
        [h replaceOccurrencesOfString:@"&" withString:@"&amp;" options:0 range:NSMakeRange(0, h.length)];
        [h replaceOccurrencesOfString:@"<" withString:@"&lt;" options:0 range:NSMakeRange(0, h.length)];
        [h replaceOccurrencesOfString:@">" withString:@"&gt;" options:0 range:NSMakeRange(0, h.length)];
        [h replaceOccurrencesOfString:@"\n" withString:@"<br/>" options:0 range:NSMakeRange(0, h.length)];
        NSMutableString *html = [NSMutableString stringWithFormat:@"<p>%@</p>", h];
        for (NSString *p in _imgs) [html appendFormat:@"<p><img src=\"%@\"/></p>", p];
        body = @{@"feedback": html, @"questionType": @2};
    } else {
        body = @{@"feedback": t, @"questionType": @2};
    }
    [API post:@"wxbFeedback/insert" body:body done:^(id json, NSError *e) {
        self->_btn.enabled = YES;
        if (e) { NTToast(@"网络异常"); return; }
        if (NBI(json, @"code") != 1) { NTToast(NBS(json, @"message").length ? NBS(json, @"message") : @"提交失败"); return; }
        NTToast(@"已提交");
        self->_tv.text = @"";
        self->_ph.hidden = NO;
        [self->_imgs removeAllObjects];
        [self->_thumbs removeAllObjects];
        [self rebuildStrip];
        [self.view endEditing:YES];
    }];
}

@end


#pragma mark - 原生文档页（消息 / 公告 / 反馈详情，全部 UIKit 渲染）

static BOOL NBCSSNearlyBlack(UIColor *c) {
    if (!c || ![c isKindOfClass:UIColor.class]) return YES;
    CGFloat r = 0, g = 0, b = 0, a = 1;
    if (![c getRed:&r green:&g blue:&b alpha:&a]) return NO;
    return (r < 0.32 && g < 0.32 && b < 0.32);
}

// 服务端的 nb-* 类名换成 UIKit 富文本能认的内联样式
static NSString *NBInlineStyledHTML(NSString *html) {
    NSMutableString *s = [html mutableCopy];
    NSArray *map = @[
        @[@"class='nb-h'",   @"style=\"font-size:19px;font-weight:600;margin:0 0 8px\""],
        @[@"class=\"nb-h\"", @"style=\"font-size:19px;font-weight:600;margin:0 0 8px\""],
        @[@"class='nb-cap'",   @"style=\"font-size:12px;color:#8E8E93;margin:0 0 12px\""],
        @[@"class=\"nb-cap\"", @"style=\"font-size:12px;color:#8E8E93;margin:0 0 12px\""],
        @[@"class='nb-q'",   @"style=\"font-size:12px;color:#8E8E93;margin:12px 0 6px\""],
        @[@"class=\"nb-q\"", @"style=\"font-size:12px;color:#8E8E93;margin:12px 0 6px\""],
        @[@"class='nb-off'",   @"style=\"color:#0A84FF;font-weight:600\""],
        @[@"class=\"nb-off\"", @"style=\"color:#0A84FF;font-weight:600\""],
        @[@"class='nb-me'",   @"style=\"font-weight:600\""],
        @[@"class=\"nb-me\"", @"style=\"font-weight:600\""],
        @[@"class='nb-block'",   @"style=\"margin:0 0 12px\""],
        @[@"class=\"nb-block\"", @"style=\"margin:0 0 12px\""],
        @[@"class='nb-lead'",   @"style=\"font-size:17px;color:#3C3C43;margin:0 0 18px\""],
        @[@"class=\"nb-lead\"", @"style=\"font-size:17px;color:#3C3C43;margin:0 0 18px\""],
        @[@"class='nb-h2'",   @"style=\"font-size:15px;font-weight:600;margin:20px 0 8px\""],
        @[@"class=\"nb-h2\"", @"style=\"font-size:15px;font-weight:600;margin:20px 0 8px\""],
        @[@"class='nb-item'",   @"style=\"margin:0 0 8px\""],
        @[@"class=\"nb-item\"", @"style=\"margin:0 0 8px\""],
    ];
    for (NSArray *kv in map) {
        [s replaceOccurrencesOfString:kv[0] withString:kv[1] options:0 range:NSMakeRange(0, s.length)];
    }
    return s;
}

// 抽走 <img>，图片改用原生 UIImageView 展示（富文本导入不会去下载远端图片）
static NSArray<NSString *> *NBStripImages(NSMutableString *html) {
    NSMutableArray *srcs = [NSMutableArray array];
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"<img[^>]*?src=['\"]?([^'\"\\s>]+)['\"]?[^>]*>"
                                                                      options:NSRegularExpressionCaseInsensitive error:nil];
    NSArray *ms = [re matchesInString:html options:0 range:NSMakeRange(0, html.length)];
    for (NSTextCheckingResult *m in ms) {
        if (m.numberOfRanges > 1) {
            NSString *src = [html substringWithRange:[m rangeAtIndex:1]];
            if (src.length) [srcs addObject:src];
        }
    }
    [re replaceMatchesInString:html options:0 range:NSMakeRange(0, html.length) withTemplate:@""];
    return srcs;
}

// 连续两个以上换行压成一个，去掉首尾空行：服务端正文里的空段落不再撑出大片空白
static NSAttributedString *NBFlatten(NSAttributedString *a) {
    if (!a.length) return a;
    NSMutableAttributedString *m = [a mutableCopy];
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"\n[ \t\r]*(?:\n[ \t\r]*)+" options:0 error:nil];
    NSArray *ms = [re matchesInString:m.string options:0 range:NSMakeRange(0, m.length)];
    for (NSTextCheckingResult *r in [ms reverseObjectEnumerator]) {
        [m deleteCharactersInRange:r.range];
    }
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSUInteger s0 = 0;
    while (s0 < m.length && [ws characterIsMember:[m.string characterAtIndex:s0]]) s0++;
    if (s0) [m deleteCharactersInRange:NSMakeRange(0, s0)];
    while (m.length && [ws characterIsMember:[m.string characterAtIndex:m.length - 1]])
        [m deleteCharactersInRange:NSMakeRange(m.length - 1, 1)];
    return m;
}

// HTML 转 NSAttributedString：UIKit 自带富文本导入，只产出字符串，不创建任何网页视图
static NSAttributedString *NBHTMLAttributed(NSString *html) {
    if (!html.length) return [[NSAttributedString alloc] initWithString:@""];
    NSString *wrapped = [NSString stringWithFormat:
        @"<meta name='viewport' content='width=device-width,initial-scale=1'>"
         "<style>body{margin:0;font:16px -apple-system;color:#1C1C1E}p{margin:0 0 10px}"
         "a{color:#0A84FF}strong,b{font-weight:600}</style>%@", html];
    NSDictionary *opt = @{NSDocumentTypeDocumentAttribute: NSHTMLTextDocumentType,
                          NSCharacterEncodingDocumentAttribute: @(NSUTF8StringEncoding)};
    NSAttributedString *as = [[NSAttributedString alloc] initWithData:[wrapped dataUsingEncoding:NSUTF8StringEncoding]
                                                             options:opt documentAttributes:nil error:nil];
    if (!as) return [[NSAttributedString alloc] initWithString:html];

    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.lineSpacing = 4;
    ps.paragraphSpacing = 10;
    NSMutableAttributedString *out = [[NSMutableAttributedString alloc] initWithString:as.string];
    [as enumerateAttributesInRange:NSMakeRange(0, as.length) options:0
                        usingBlock:^(NSDictionary<NSAttributedStringKey, id> *attrs, NSRange r, BOOL *stop) {
        NSMutableDictionary *d = [attrs mutableCopy];
        UIFont *f = d[NSFontAttributeName];
        CGFloat size = f.pointSize > 0 ? f.pointSize : 16;
        BOOL bold = f ? ((f.fontDescriptor.symbolicTraits & UIFontDescriptorTraitBold) != 0) : NO;
        NSString *fam = f.familyName ?: @"";
        if (!f || [fam containsString:@"Times"] || [fam containsString:@"Georgia"] || [fam containsString:@"Song"])
            d[NSFontAttributeName] = F(size, bold ? UIFontWeightSemibold : UIFontWeightRegular);
        if (NBCSSNearlyBlack(d[NSForegroundColorAttributeName])) d[NSForegroundColorAttributeName] = CLabel();
        d[NSParagraphStyleAttributeName] = ps;
        [out setAttributes:d range:r];
    }];
    return NBFlatten(out);
}

// 纯文本 / 富文本混合：带标签就走导入，不带就按纯文本排版
static NSAttributedString *NBRichText(NSString *text, UIFont *font, UIColor *color) {
    if (!text.length) return [[NSAttributedString alloc] initWithString:@""];
    if ([text rangeOfString:@"<"].location != NSNotFound && [text rangeOfString:@">"].location != NSNotFound)
        return NBHTMLAttributed(NBInlineStyledHTML(text));
    return [[NSAttributedString alloc] initWithString:text attributes:@{NSFontAttributeName: font,
                                                                       NSForegroundColorAttributeName: color}];
}

#pragma mark - 正文图片（本地缓存 + 占位 + 点击放大）

static NSString *NBImgDir(void) {
    NSString *dir = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) firstObject];
    NSString *d = [dir stringByAppendingPathComponent:@"nbimg"];
    [[NSFileManager defaultManager] createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
    return d;
}

static NSString *NBImgPath(NSString *url) {
    const char *c = url.UTF8String ?: "";
    unsigned long h = 5381;
    while (*c) h = (h * 33) + (unsigned char)(*c++);
    return [NBImgDir() stringByAppendingPathComponent:[NSString stringWithFormat:@"%lx.img", h]];
}

static unsigned long long NBImgCacheBytes(void) {
    unsigned long long n = 0;
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *f in [fm contentsOfDirectoryAtPath:NBImgDir() error:nil]) {
        NSDictionary *a = [fm attributesOfItemAtPath:[NBImgDir() stringByAppendingPathComponent:f] error:nil];
        n += [a[NSFileSize] unsignedLongLongValue];
    }
    return n;
}

static void NBImageCacheClear(void) {
    [[NSFileManager defaultManager] removeItemAtPath:NBImgDir() error:nil];
}

// 图片块：灰色占位 + 转圈 + 「图片加载中…」，失败可点重试；加载过的写本地缓存
@interface DocImageBlock : UIView
@property (nonatomic, copy) NSString *url;
@property (nonatomic, strong) UIImage *image;
@property (nonatomic, copy) void (^onLoaded)(UIImage *img);
@property (nonatomic, copy) void (^onTap)(UIImage *img);
- (void)load;
@end

@implementation DocImageBlock {
    UIImageView *_iv;
    UIActivityIndicatorView *_sp;
    UILabel *_tip;
    BOOL _failed;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    NBCorners(self, 12);
    self.userInteractionEnabled = YES;

    _iv = [[UIImageView alloc] init];
    _iv.contentMode = UIViewContentModeScaleAspectFit;
    _iv.userInteractionEnabled = NO;
    [self addSubview:_iv];

    _sp = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    _sp.hidesWhenStopped = YES;
    [self addSubview:_sp];

    _tip = [[UILabel alloc] init];
    _tip.text = @"图片加载中…";
    _tip.font = F(12, UIFontWeightRegular);
    _tip.textColor = CLabel3();
    _tip.textAlignment = NSTextAlignmentCenter;
    [self addSubview:_tip];

    [self addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped)]];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _iv.frame = self.bounds;
    CGSize sz = self.bounds.size;
    _sp.center = CGPointMake(sz.width / 2, sz.height / 2 - 10);
    _tip.frame = CGRectMake(12, sz.height / 2 + 12, sz.width - 24, 16);
    if (_failed) _sp.center = CGPointMake(sz.width / 2, sz.height / 2 - 12);
}

- (void)tapped {
    if (_failed) { [self load]; return; }
    if (self.image && self.onTap) self.onTap(self.image);
}

- (void)load {
    NSString *u = _url;
    if (!u.length) return;
    _failed = NO;
    _iv.image = nil;
    _tip.text = @"图片加载中…";
    _tip.hidden = NO;
    [_sp startAnimating];

    // 先读本地缓存，命中就直接出图，不再走网络
    NSData *cached = [NSData dataWithContentsOfFile:NBImgPath(u)];
    if (cached.length) {
        UIImage *img = [UIImage imageWithData:cached];
        if (img) { [self showImage:img]; return; }
    }

    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:u]];
    r.timeoutInterval = 25;
    r.cachePolicy = NSURLRequestReturnCacheDataElseLoad;
    __weak typeof(self) ws = self;
    [[[NSURLSession sharedSession] dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
        UIImage *img = d.length ? [UIImage imageWithData:d] : nil;
        if (img) [d writeToFile:NBImgPath(u) atomically:YES];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (img) [ws showImage:img];
            else [ws failLoad];
        });
    }] resume];
}

- (void)showImage:(UIImage *)img {
    self.image = img;
    _failed = NO;
    _iv.image = img;
    _tip.hidden = YES;
    [_sp stopAnimating];
    if (self.onLoaded) self.onLoaded(img);
}

- (void)failLoad {
    _failed = YES;
    _iv.image = nil;
    _tip.text = @"图片没能加载出来，点一下重试";
    _tip.hidden = NO;
    [_sp stopAnimating];
}

@end

@interface DocVC : UIViewController
- (void)setHTML:(NSString *)html;
- (void)setPlain:(NSString *)text;
- (void)setRich:(NSAttributedString *)rich;
- (void)setAction:(NSString *)title handler:(void (^)(void))h;
@end

static UITextView *NBDocTextView(NSAttributedString *as) {
    UITextView *t = [UITextView new];
    t.editable = NO;
    t.selectable = YES;
    t.scrollEnabled = NO;
    t.backgroundColor = UIColor.clearColor;
    t.textContainerInset = UIEdgeInsetsZero;
    t.textContainer.lineFragmentPadding = 0;
    t.dataDetectorTypes = UIDataDetectorTypeLink;
    t.adjustsFontForContentSizeCategory = YES;
    t.linkTextAttributes = @{NSForegroundColorAttributeName: CBlue()};
    t.attributedText = as;
    return t;
}

// 全屏看图：黑底、导航栏「完成」关闭，双指缩放 + 双击放大
@interface DocImageViewer : UIViewController <UIScrollViewDelegate>
- (instancetype)initWithImage:(UIImage *)img;
@end

@implementation DocImageViewer {
    UIScrollView *_sv;
    UIImageView *_iv;
    UIImage *_img;
}

- (instancetype)initWithImage:(UIImage *)img {
    self = [super init];
    if (self) _img = img;
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;
    // 背景用系统毛玻璃：透出底下正文，浅色偏白、深色偏黑，随系统色彩模式自动切换
    UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial]];
    blur.frame = self.view.bounds;
    blur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:blur];
    _sv = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    _sv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _sv.delegate = self;
    _sv.minimumZoomScale = 1;
    _sv.maximumZoomScale = 5;
    _sv.showsVerticalScrollIndicator = NO;
    _sv.showsHorizontalScrollIndicator = NO;
    _sv.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    _sv.backgroundColor = UIColor.clearColor;
    [self.view addSubview:_sv];

    _iv = [[UIImageView alloc] initWithImage:_img];
    _iv.contentMode = UIViewContentModeScaleAspectFit;
    _iv.userInteractionEnabled = YES;
    _iv.frame = _sv.bounds;
    [_sv addSubview:_iv];

    UITapGestureRecognizer *dbl = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(doubleTap:)];
    dbl.numberOfTapsRequired = 2;
    [_sv addGestureRecognizer:dbl];

    self.title = @"查看图片";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                                                          target:self action:@selector(closeSelf)];
}

- (void)closeSelf { [self dismissViewControllerAnimated:YES completion:nil]; }

- (UIView *)viewForZoomingInScrollView:(UIScrollView *)sv { return _iv; }

- (void)scrollViewDidZoom:(UIScrollView *)sv {
    CGFloat w = MAX(sv.bounds.size.width, sv.contentSize.width);
    CGFloat h = MAX(sv.bounds.size.height, sv.contentSize.height);
    _iv.center = CGPointMake(w / 2, h / 2);
}

- (void)doubleTap:(UITapGestureRecognizer *)g {
    if (_sv.zoomScale > 1.01) { [_sv setZoomScale:1 animated:YES]; return; }
    CGPoint p = [g locationInView:_iv];
    CGSize sz = _sv.bounds.size;
    CGFloat sc = 2.5;
    CGRect r = CGRectMake(p.x - sz.width / (2 * sc), p.y - sz.height / (2 * sc), sz.width / sc, sz.height / sc);
    [_sv zoomToRect:r animated:YES];
}

@end

static void NBPreviewImage(UIViewController *from, UIImage *img) {
    if (!img) return;
    DocImageViewer *v = [[DocImageViewer alloc] initWithImage:img];
    UINavigationController *n = [[UINavigationController alloc] initWithRootViewController:v];
    UINavigationBarAppearance *ap = [[UINavigationBarAppearance alloc] init];
    [ap configureWithTransparentBackground];
    ap.titleTextAttributes = @{NSForegroundColorAttributeName: CLabel()};
    n.navigationBar.standardAppearance = ap;
    n.navigationBar.scrollEdgeAppearance = ap;
    n.navigationBar.tintColor = CBlue();
    n.modalPresentationStyle = UIModalPresentationOverFullScreen;
    [from presentViewController:n animated:YES completion:nil];
}

@implementation DocVC {
    UIScrollView *_scroll;
    UIStackView *_stack;
    NSArray<NSDictionary *> *_segs;   // {t:"text",v:NSAttributedString} / {t:"img",v:src}
    NSString *_actionTitle;
    void (^_actionHandler)(void);
    UIButton *_act;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = CGroupBG();

    _scroll = [UIScrollView new];
    _scroll.alwaysBounceVertical = YES;
    _scroll.backgroundColor = CGroupBG();
    _scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentAutomatic;
    [self.view addSubview:_scroll];

    _stack = [UIStackView new];
    _stack.axis = UILayoutConstraintAxisVertical;
    _stack.spacing = 14;
    _stack.alignment = UIStackViewAlignmentFill;
    _stack.translatesAutoresizingMaskIntoConstraints = NO;
    [_scroll addSubview:_stack];

    [NSLayoutConstraint activateConstraints:@[
        [_stack.topAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.topAnchor constant:16],
        [_stack.leadingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.leadingAnchor constant:20],
        [_stack.trailingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.trailingAnchor constant:-20],
        [_stack.bottomAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.bottomAnchor constant:-28],
        [_stack.widthAnchor constraintEqualToAnchor:_scroll.frameLayoutGuide.widthAnchor constant:-40],
    ]];

    [self applyContent];
    [self makeAction];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect b = self.view.bounds;
    CGFloat sb = self.view.safeAreaInsets.bottom;
    CGFloat bh = _act ? (48 + 16 + sb) : 0;
    _scroll.frame = CGRectMake(0, 0, b.size.width, b.size.height - bh);
    if (_act) _act.frame = CGRectMake(16, b.size.height - sb - 8 - 48, b.size.width - 32, 48);
}

// 按 <img> 切段：文字与图片保持原文顺序，图片不会全被堆到末尾
- (void)setHTML:(NSString *)html {
    NSString *h = NBInlineStyledHTML(html ?: @"");
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"<img[^>]*?src=['\"]?([^'\"\\s>]+)['\"]?[^>]*>"
                                                                      options:NSRegularExpressionCaseInsensitive error:nil];
    NSArray *ms = [re matchesInString:h options:0 range:NSMakeRange(0, h.length)];
    NSMutableArray *segs = [NSMutableArray array];
    NSUInteger cursor = 0;
    for (NSTextCheckingResult *m in ms) {
        if (m.range.location > cursor) {
            NSString *chunk = [h substringWithRange:NSMakeRange(cursor, m.range.location - cursor)];
            NSAttributedString *a = NBHTMLAttributed(chunk);
            if ([[a.string stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] length])
                [segs addObject:@{@"t": @"text", @"v": a}];
        }
        if (m.numberOfRanges > 1) {
            NSString *src = [h substringWithRange:[m rangeAtIndex:1]];
            if (src.length) [segs addObject:@{@"t": @"img", @"v": src}];
        }
        cursor = NSMaxRange(m.range);
    }
    if (cursor < h.length) {
        NSString *chunk = [h substringWithRange:NSMakeRange(cursor, h.length - cursor)];
        NSAttributedString *a = NBHTMLAttributed(chunk);
        if ([[a.string stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] length])
            [segs addObject:@{@"t": @"text", @"v": a}];
    }
    _segs = segs;
    [self applyContent];
}

- (void)setPlain:(NSString *)text {
    NSAttributedString *a = [[NSAttributedString alloc] initWithString:text ?: @"" attributes:@{NSFontAttributeName: F(16, UIFontWeightRegular),
                                                                                             NSForegroundColorAttributeName: CLabel()}];
    _segs = @[@{@"t": @"text", @"v": NBFlatten(a)}];
    [self applyContent];
}

- (void)setRich:(NSAttributedString *)rich {
    NSAttributedString *a = [rich copy] ?: [[NSAttributedString alloc] initWithString:@""];
    _segs = @[@{@"t": @"text", @"v": a}];
    [self applyContent];
}

- (void)applyContent {
    if (!self.isViewLoaded) return;
    for (UIView *v in [_stack.arrangedSubviews copy]) {
        [_stack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    for (NSDictionary *seg in _segs ?: @[]) {
        if ([seg[@"t"] isEqualToString:@"img"]) [self addImage:seg[@"v"]];
        else [_stack addArrangedSubview:NBDocTextView(seg[@"v"])];
    }
}

- (void)addImage:(NSString *)src {
    NSString *full = [src hasPrefix:@"http"] ? src : [kHost stringByAppendingString:src];
    if (![NSURL URLWithString:full]) return;
    DocImageBlock *b = [[DocImageBlock alloc] initWithFrame:CGRectZero];
    b.url = full;
    NSLayoutConstraint *hc = [b.heightAnchor constraintEqualToConstant:170];
    hc.active = YES;
    __weak typeof(self) ws = self;
    __weak DocImageBlock *wb = b;
    b.onLoaded = ^(UIImage *img) {
        CGFloat w = wb.bounds.size.width > 1 ? wb.bounds.size.width : (ws.view.bounds.size.width - 40);
        CGFloat ratio = img.size.width > 0 ? img.size.height / img.size.width : 0.6;
        hc.constant = MIN(MAX(w * ratio, 60), 2000);
        [ws.view layoutIfNeeded];
    };
    b.onTap = ^(UIImage *img) { if (img) NBPreviewImage(ws, img); };
    [_stack addArrangedSubview:b];
    [b load];
}

- (void)setAction:(NSString *)title handler:(void (^)(void))h {
    _actionTitle = [title copy];
    _actionHandler = [h copy];
    if (self.isViewLoaded) [self makeAction];
}

- (void)makeAction {
    [_act removeFromSuperview];
    _act = nil;
    if (!_actionTitle.length) { [self.view setNeedsLayout]; return; }
    _act = [UIButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *acfg = NBButtonConfig(NO, _actionTitle);
    acfg.baseForegroundColor = UIColor.systemRedColor;
    _act.configuration = acfg;
    [_act addTarget:self action:@selector(doAction) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_act];
    [self.view setNeedsLayout];
}

- (void)doAction { if (_actionHandler) _actionHandler(); }

@end

static void OpenFeedback(NSString *fid, UINavigationController *nav, void (^changed)(void));

// 消息详情：先占位再回填

// 官方源正文常把标题再当一级标题/首段写一遍；导航栏已经有标题了，这里去掉重复的开头
static NSString *NBStripLeadingTitle(NSString *html, NSString *title) {
    if (!html.length || !title.length) return html;
    NSString *t = [title stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!t.length) return html;
    NSMutableString *s = [html mutableCopy];
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"^\\s*<(h[1-4]|p|div)[^>]*>([\\s\\S]*?)</\\1>\\s*"
                                                                      options:NSRegularExpressionCaseInsensitive error:nil];
    NSRegularExpression *tags = [NSRegularExpression regularExpressionWithPattern:@"<[^>]+>" options:0 error:nil];
    for (NSInteger guard = 0; guard < 3; guard++) {
        NSRange full = NSMakeRange(0, s.length);
        NSTextCheckingResult *m = [re firstMatchInString:s options:0 range:full];
        if (!m || m.numberOfRanges < 3) break;
        NSString *inner = [s substringWithRange:[m rangeAtIndex:2]];
        NSString *plain = [tags stringByReplacingMatchesInString:inner options:0 range:NSMakeRange(0, inner.length) withTemplate:@""];
        plain = [plain stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        plain = [plain stringByReplacingOccurrencesOfString:@"&nbsp;" withString:@" "];
        if (![plain isEqualToString:t]) break;
        [s deleteCharactersInRange:[m rangeAtIndex:0]];
    }
    return s;
}

static void OpenNotice(NSString *nid, NSString *title, NSString *fallbackHTML, UINavigationController *nav) {
    DocVC *d = [DocVC new];
    d.title = title.length ? title : @"消息详情";
    if (fallbackHTML.length) [d setHTML:fallbackHTML]; else [d setPlain:@"加载中…"];
    [nav pushViewController:d animated:YES];
    [API post:@"notice/detail" body:@{@"id": nid ?: @""} done:^(id json, NSError *e) {
        if (NBI(json, @"code") != 1) { if (fallbackHTML.length == 0) [d setPlain:@"内容加载失败，请返回重试"]; return; }
        NSDictionary *it = NBD(json[@"data"]);
        NSString *t = NBS(it, @"title");
        NSString *c = NBS(it, @"content");
        if (t.length) d.title = t;
        // 标题只放导航栏，正文不再重复；时间作小字说明
        NSString *body = NBStripLeadingTitle(c ?: @"", t.length ? t : title);
        [d setHTML:[NSString stringWithFormat:@"<div class='nb-cap'>%@</div>%@", NBS(it, @"createTime"), body]];
    }];
}

// 辅助工具自己的通知体系：直接解析更新源 source.json 的 news，与官方通知同列表展示
static NSString *const kNewsCacheKey = @"nb.src.news";
static NSString *const kNewsSeenKey  = @"nb.src.news.seen";

static void NBAppendMeta(NSMutableAttributedString *m, NSString *text, UIColor *color);
static void NBAppendBody(NSMutableAttributedString *m, NSString *text);

static NSString *NBNewsDateText(NSString *iso) {
    if (!iso.length) return @"";
    NSDate *dt = [[NSISO8601DateFormatter new] dateFromString:iso];
    if (!dt) {
        NSDateFormatter *in = [NSDateFormatter new];
        in.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        in.dateFormat = @"yyyy-MM-dd'T'HH:mm:ssZZZZZ";
        dt = [in dateFromString:iso];
    }
    if (!dt) return [iso stringByReplacingOccurrencesOfString:@"T" withString:@" "];
    NSDateFormatter *out = [NSDateFormatter new];
    out.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    out.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    return [out stringFromDate:dt];
}

// news → 与官方通知同结构的行
static NSArray<NSDictionary *> *NBNewsRows(NSArray *news) {
    NSArray *seen = [[NSUserDefaults standardUserDefaults] arrayForKey:kNewsSeenKey] ?: @[];
    NSMutableArray *out = [NSMutableArray array];
    for (id n in news) {
        if (![n isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *it = n;
        NSString *title = NBS(it, @"title");
        if (!title.length) continue;
        NSString *key = NBS(it, @"identifier").length ? NBS(it, @"identifier") : title;
        NSString *body = NBS(it, @"body").length ? NBS(it, @"body") : NBS(it, @"caption");
        [out addObject:@{@"id": [@"local-news-" stringByAppendingString:key],
                         @"title": title,
                         @"content": NBS(it, @"caption"),
                         @"newsBody": body ?: @"",
                         @"newsKey": key,
                         @"newsDate": NBS(it, @"date") ?: @"",
                         @"createTime": NBNewsDateText(NBS(it, @"date")),
                         @"isRead": [seen containsObject:key] ? @"1" : @"0",
                         @"localNews": @YES}];
    }
    [out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [NBS(b, @"newsDate") compare:NBS(a, @"newsDate")];
    }];
    return out;
}

// 源公告直接本地渲染：正文 HTML（含图片）原样交给 DocVC，不再请求服务器
static void OpenNewsRow(NSDictionary *row, UINavigationController *nav) {
    DocVC *d = [DocVC new];
    d.title = NBS(row, @"title").length ? NBS(row, @"title") : @"消息详情";
    NSString *date = NBS(row, @"createTime");
    NSString *body = NBS(row, @"newsBody");
    if (!body.length) body = NBS(row, @"content");
    NSString *html = [NSString stringWithFormat:@"<div class='nb-cap'>%@</div>%@", date ?: @"", body ?: @""];
    [d setHTML:html];
    [nav pushViewController:d animated:YES];
}

// 先给缓存（离线也有），再拉远端源覆盖
static void NBFetchNews(void (^done)(NSArray *rows)) {
    NSArray *cached = [[NSUserDefaults standardUserDefaults] arrayForKey:kNewsCacheKey] ?: @[];
    if (done) done(NBNewsRows(cached));
    NSURL *u = [NSURL URLWithString:NBSourceURL()];
    if (!u.scheme.length || !u.host.length) return;
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:u];
    r.timeoutInterval = 12;
    r.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    [[[NSURLSession sharedSession] dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
        id j = (d.length && !e) ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        id news = [j isKindOfClass:NSDictionary.class] ? ((NSDictionary *)j)[@"news"] : nil;
        if (![news isKindOfClass:NSArray.class]) return;
        [[NSUserDefaults standardUserDefaults] setObject:news forKey:kNewsCacheKey];
        NSArray *rows = NBNewsRows(news);
        dispatch_async(dispatch_get_main_queue(), ^{ if (done) done(rows); });
    }] resume];
}

#pragma mark - 消息通知

@interface NoticeVC : UITableViewController
@end

@implementation NoticeVC {
    NSMutableArray *_rows;
    NSArray *_newsRows;
    NSInteger _page;
    BOOL _busy;
    BOOL _end;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"消息通知";
    _rows = [NSMutableArray array];
    self.tableView.backgroundColor = CGroupBG();
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = 96;
    self.tableView.tableFooterView = [UIView new];
    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(reload) forControlEvents:UIControlEventValueChanged];
    [self load:YES];
    __weak typeof(self) ws = self;
    NBFetchNews(^(NSArray *rows) { [ws mergeNews:rows]; });
}

- (void)reload { [self load:YES]; }

// 把自己源里的 news 排在最前面，保持与官方通知相同的卡片样式
- (void)mergeNews:(NSArray *)rows {
    _newsRows = rows ?: @[];
    NSMutableArray *kept = [NSMutableArray array];
    for (NSDictionary *r in _rows) if (![r[@"localNews"] boolValue]) [kept addObject:r];
    if (_newsRows.count) [kept insertObjects:_newsRows atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, _newsRows.count)]];
    _rows = kept;
    [self.tableView reloadData];
    [self updateEmpty];
}

- (void)load:(BOOL)reset {
    if (_busy) return;
    _busy = YES;
    if (reset) { _page = 1; _end = NO; }
    NSString *sk = SessKey();
    typeof(self) s = self;
    [API postForm:@"notice/myList" body:@{@"pageNo": @(_page), @"pageSize": @20} done:^(id json, NSError *e) {
        s->_busy = NO;
        [s.refreshControl endRefreshing];
        if (![sk isEqualToString:SessKey()]) return;
        if (NBI(json, @"code") != 1) return;
        NSArray *list = NBA(NBV(json[@"data"], @"list"));
        if (reset) [s->_rows removeAllObjects];
        for (NSDictionary *it in list) if ([it isKindOfClass:NSDictionary.class]) [s->_rows addObject:it];
        if (list.count < 20) s->_end = YES;
        s->_page++;
        [s mergeNews:s->_newsRows];
        [s.tableView reloadData];
        [s updateEmpty];
    }];
}

- (void)updateEmpty {
    if (_rows.count) { self.tableView.backgroundView = nil; return; }
    UILabel *l = [UILabel new];
    l.text = @"暂无消息";
    l.font = F(15, UIFontWeightRegular);
    l.textColor = CLabel3();
    l.textAlignment = NSTextAlignmentCenter;
    self.tableView.backgroundView = l;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return (NSInteger)_rows.count; }

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath { return 96; }

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    c.backgroundColor = UIColor.clearColor;
    c.selectionStyle = UITableViewCellSelectionStyleNone;
    c.accessoryType = UITableViewCellAccessoryNone;
    for (UIView *v in c.contentView.subviews) [v removeFromSuperview];
    if (indexPath.row >= (NSInteger)_rows.count) return c;
    NSDictionary *it = _rows[indexPath.row];
    CGFloat w = tableView.bounds.size.width;
    BOOL unread = ![NBS(it, @"isRead") isEqualToString:@"1"];

    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(16, 6, w - 32, 84)];
    card.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    NBCorners(card, 12);
    [c.contentView addSubview:card];
    CGFloat cw = card.bounds.size.width;

    UIView *bar = [[UIView alloc] initWithFrame:CGRectMake(14, 16, 3, 52)];
    bar.backgroundColor = unread ? CBlue() : UIColor.clearColor;
    bar.layer.cornerRadius = 1.5;
    [card addSubview:bar];

    UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(26, 14, cw - 26 - (unread ? 34 : 16), 20)];
    t.text = NBS(it, @"title");
    t.font = F(15, unread ? UIFontWeightSemibold : UIFontWeightMedium);
    t.textColor = CLabel();
    t.lineBreakMode = NSLineBreakByTruncatingTail;
    [card addSubview:t];

    UILabel *body = [[UILabel alloc] initWithFrame:CGRectMake(26, 37, cw - 42, 18)];
    body.text = StripHTML(NBS(it, @"content"));
    body.font = F(13, UIFontWeightRegular);
    body.textColor = CLabel2();
    body.lineBreakMode = NSLineBreakByTruncatingTail;
    [card addSubview:body];

    UILabel *tm = [[UILabel alloc] initWithFrame:CGRectMake(26, 58, cw - 42, 14)];
    tm.text = NBS(it, @"createTime");
    tm.font = F(11, UIFontWeightRegular);
    tm.textColor = CLabel3();
    [card addSubview:tm];

    if (unread) {
        UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(cw - 22, 18, 8, 8)];
        dot.backgroundColor = [UIColor systemRedColor];
        dot.layer.cornerRadius = 4;
        [card addSubview:dot];
    }
    return c;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row >= (NSInteger)_rows.count) return;
    NSDictionary *it = _rows[indexPath.row];
    if ([it[@"localNews"] boolValue]) {
        NSString *key = NBS(it, @"newsKey");
        if (key.length) {
            NSMutableArray *seen = [[[NSUserDefaults standardUserDefaults] arrayForKey:kNewsSeenKey] mutableCopy] ?: [NSMutableArray array];
            if (![seen containsObject:key]) {
                [seen addObject:key];
                [[NSUserDefaults standardUserDefaults] setObject:seen forKey:kNewsSeenKey];
            }
        }
        OpenNewsRow(it, self.navigationController);
    } else {
        OpenNotice(NBS(it, @"id"), NBS(it, @"title"), NBS(it, @"content"), self.navigationController);
    }
    NSMutableDictionary *m = [it mutableCopy];
    m[@"isRead"] = @"1";
    _rows[indexPath.row] = m;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
    });
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (_end || _busy) return;
    if (indexPath.row >= (NSInteger)_rows.count - 3) [self load:NO];
}

@end

#pragma mark - 我的反馈

@interface FeedbackListVC : UITableViewController
@end

@implementation FeedbackListVC {
    NSMutableArray *_rows;
    UISegmentedControl *_seg;
    NSInteger _status;
    NSInteger _page;
    BOOL _busy;
    BOOL _end;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"我的反馈";
    _rows = [NSMutableArray array];
    self.tableView.backgroundColor = CGroupBG();
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(reload) forControlEvents:UIControlEventValueChanged];

    UIView *h = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 56)];
    h.backgroundColor = CGroupBG();
    _seg = [[UISegmentedControl alloc] initWithItems:@[@"处理中", @"已完成", @"已取消"]];
    _seg.selectedSegmentIndex = 0;
    _seg.frame = CGRectMake(16, 12, self.view.bounds.size.width - 32, 32);
    [_seg addTarget:self action:@selector(segChanged) forControlEvents:UIControlEventValueChanged];
    [h addSubview:_seg];
    self.tableView.tableHeaderView = h;

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"新建" style:UIBarButtonItemStylePlain target:self action:@selector(newFeedback)];
    _status = 0;
    [self load:YES];
}

- (void)newFeedback {
    [self.navigationController pushViewController:[FeedbackVC new] animated:YES];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *h = self.tableView.tableHeaderView;
    CGFloat w = self.view.bounds.size.width;
    if (!h || w < 1) return;
    if (fabs(h.frame.size.width - w) < 0.5 && fabs(_seg.frame.size.width - (w - 32)) < 0.5) return;
    CGRect hf = h.frame;
    hf.size.width = w;
    h.frame = hf;
    CGRect sf = _seg.frame;
    sf.origin.x = 16;
    sf.size.width = w - 32;
    _seg.frame = sf;
    self.tableView.tableHeaderView = h;
}

- (void)segChanged {
    NSInteger i = _seg.selectedSegmentIndex;
    _status = i == 0 ? 0 : (i == 1 ? 1 : 3);
    [self load:YES];
}

- (void)reload { [self load:YES]; }

- (void)load:(BOOL)reset {
    if (_busy) return;
    _busy = YES;
    if (reset) {
        _page = 0;
        _end = NO;
        [self.tableView reloadData];
    }
    NSString *sk = SessKey();
    NSInteger st = _status;
    typeof(self) s = self;
    NSDictionary *b = @{@"status": @(st), @"pageNo": @(_page), @"pageSize": @20};
    [API post:@"wxbFeedback/wapreq/myFeedbackList" body:b done:^(id json, NSError *e) {
        s->_busy = NO;
        [s.refreshControl endRefreshing];
        if (![sk isEqualToString:SessKey()] || s->_status != st) return;
        if (NBI(json, @"code") != 1) return;
        NSArray *list = NBA(NBV(json[@"data"], @"list"));
        if (reset) [s->_rows removeAllObjects];
        for (NSDictionary *it in list) if ([it isKindOfClass:NSDictionary.class]) [s->_rows addObject:it];
        if (list.count < 20) s->_end = YES;
        s->_page++;
        [s.tableView reloadData];
        [s updateEmpty];
    }];
}

- (void)updateEmpty {
    if (_rows.count) { self.tableView.backgroundView = nil; return; }
    UILabel *l = [UILabel new];
    l.text = _status == 0 ? @"暂无处理中的反馈" : (_status == 1 ? @"暂无已完成的反馈" : @"暂无已取消的反馈");
    l.font = F(15, UIFontWeightRegular);
    l.textColor = CLabel3();
    l.textAlignment = NSTextAlignmentCenter;
    self.tableView.backgroundView = l;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self load:YES];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return (NSInteger)_rows.count; }

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath { return 92; }

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    c.backgroundColor = CGroupBG();
    c.selectionStyle = UITableViewCellSelectionStyleDefault;
    if (indexPath.row >= (NSInteger)_rows.count) return c;
    NSDictionary *it = _rows[indexPath.row];
    CGFloat w = tableView.bounds.size.width;
    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(16, 6, w - 32, 80)];
    card.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    NBCorners(card, 12);
    [c.contentView addSubview:card];

    BOOL unread = NBI(it, @"unreadFlag") == 1;
    NSString *qt = NBS(it, @"questionTypeText");
    if (!qt.length) qt = NBS(it, @"questionType");
    UILabel *tag = [[UILabel alloc] initWithFrame:CGRectMake(14, 12, 0, 18)];
    tag.text = unread ? @" 有回复！ " : [NSString stringWithFormat:@" %@ ", qt.length ? qt : @"反馈"];
    tag.font = F(11, UIFontWeightSemibold);
    tag.textColor = unread ? [UIColor systemRedColor] : CBlue();
    tag.backgroundColor = unread ? CTagRed() : CTagBlue();
    tag.textAlignment = NSTextAlignmentCenter;
    [tag sizeToFit];
    tag.frame = CGRectMake(14, 12, tag.bounds.size.width + 4, 18);
    tag.layer.cornerRadius = 5;
    tag.layer.masksToBounds = YES;
    [card addSubview:tag];

    UILabel *tm = [[UILabel alloc] initWithFrame:CGRectMake(CGRectGetMaxX(tag.frame) + 8, 12, card.bounds.size.width - CGRectGetMaxX(tag.frame) - 22, 18)];
    tm.text = [NSString stringWithFormat:@"创建时间：%@", DayPart(NBS(it, @"createTime"))];
    tm.font = F(11, UIFontWeightRegular);
    tm.textColor = CLabel3();
    tm.textAlignment = NSTextAlignmentRight;
    [card addSubview:tm];

    UILabel *body = [[UILabel alloc] initWithFrame:CGRectMake(14, 38, card.bounds.size.width - 28, 34)];
    body.text = StripHTML(NBS(it, @"feedback"));
    body.font = F(14, UIFontWeightRegular);
    body.textColor = CLabel();
    body.numberOfLines = 2;
    [card addSubview:body];
    return c;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row >= (NSInteger)_rows.count) return;
    NSDictionary *it = _rows[indexPath.row];
    typeof(self) s = self;
    OpenFeedback(NBS(it, @"id"), self.navigationController, ^{ [s load:YES]; });
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (_end || _busy) return;
    if (indexPath.row >= (NSInteger)_rows.count - 3) [self load:NO];
}

@end

// 反馈详情：拉详情 + 回复，拼成一段对话流，支持取消工单
static void NBAppendMeta(NSMutableAttributedString *m, NSString *text, UIColor *color) {
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.paragraphSpacingBefore = 14;
    ps.paragraphSpacing = 4;
    [m appendAttributedString:[[NSAttributedString alloc] initWithString:[text stringByAppendingString:@"\n"]
        attributes:@{NSFontAttributeName: F(12, UIFontWeightRegular),
                     NSForegroundColorAttributeName: color,
                     NSParagraphStyleAttributeName: ps}]];
}

static void NBAppendBody(NSMutableAttributedString *m, NSString *text) {
    NSAttributedString *a = NBRichText(text ?: @"", F(16, UIFontWeightRegular), CLabel());
    [m appendAttributedString:a];
    [m appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n"
        attributes:@{NSFontAttributeName: F(16, UIFontWeightRegular), NSForegroundColorAttributeName: CLabel()}]];
}

// 反馈详情：原生富文本拼装，官方/我的回复用不同颜色标记，不经过任何网页
static void OpenFeedback(NSString *fid, UINavigationController *nav, void (^changed)(void)) {
    DocVC *d = [DocVC new];
    d.title = @"反馈详情";
    [d setPlain:@"加载中…"];
    [nav pushViewController:d animated:YES];
    NSString *sk = SessKey();
    __block NSDictionary *info = nil;
    __block NSArray *replies = @[];
    __block void (^paint)(void);
    paint = ^{
        NSDictionary *it = info ?: @{};
        NSInteger st = NBI(it, @"status");
        NSString *stn = st == 0 ? @"处理中" : (st == 1 ? @"已完成" : (st == 3 ? @"已取消" : @"—"));
        NSString *qt = NBS(it, @"questionTypeText");
        if (!qt.length) qt = @"反馈";

        NSMutableAttributedString *m = [NSMutableAttributedString new];
        NSMutableParagraphStyle *ts = [NSMutableParagraphStyle new];
        ts.paragraphSpacing = 6;
        [m appendAttributedString:[[NSAttributedString alloc] initWithString:[qt stringByAppendingString:@"\n"]
            attributes:@{NSFontAttributeName: F(19, UIFontWeightSemibold),
                         NSForegroundColorAttributeName: CLabel(),
                         NSParagraphStyleAttributeName: ts}]];
        [m appendAttributedString:[[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"%@ · %@\n",
            stn, NBS(it, @"createTime")]
            attributes:@{NSFontAttributeName: F(12, UIFontWeightRegular), NSForegroundColorAttributeName: CLabel3()}]];

        for (NSDictionary *r in replies) {
            if (![r isKindOfClass:NSDictionary.class]) continue;
            NSInteger ut = NBI(r, @"userType");
            NSString *who = ut == 1 ? @"官方回复" : @"我的补充";
            UIColor *wc = ut == 1 ? CBlue() : CPurple();
            NBAppendMeta(m, [NSString stringWithFormat:@"%@ · %@", NBS(r, @"createTime"), who], wc);
            NBAppendBody(m, NBS(r, @"replyContent"));
        }
        NBAppendMeta(m, [NSString stringWithFormat:@"%@ · 新建反馈", NBS(it, @"createTime")], CLabel3());
        NBAppendBody(m, NBS(it, @"feedback"));

        [d setRich:m];
        if (st == 0) {
            [d setAction:@"取消反馈" handler:^{
                NBConfirm(@"取消反馈", @"取消后工单将关闭，是否确认？", @"确认取消", YES, ^{
                    [API post:@"wxbFeedback/wapreq/cancelFeedback" body:@{@"id": fid ?: @""} done:^(id json, NSError *e) {
                        if (NBI(json, @"code") != 1) { NTToast(NBS(json, @"message").length ? NBS(json, @"message") : @"取消失败"); return; }
                        NTToast(@"已取消");
                        if (changed) changed();
                        [nav popViewControllerAnimated:YES];
                    }];
                });
            }];
        }
    };
    [API post:@"wxbFeedback/wapreq/feedbackDetail" body:@{@"id": fid ?: @""} done:^(id json, NSError *e) {
        if (![sk isEqualToString:SessKey()]) return;
        if (NBI(json, @"code") == 1) info = NBD(json[@"data"]);
        [API post:@"wxbFeedback/wapreq/feedbackReplyList" body:@{@"id": fid ?: @""} done:^(id json2, NSError *e2) {
            if (NBI(json2, @"code") == 1) {
                NSMutableArray *arr = [NSMutableArray array];
                for (NSDictionary *r in NBA(json2[@"data"])) if ([r isKindOfClass:NSDictionary.class]) [arr addObject:r];
                replies = arr;
            }
            paint();
        }];
    }];
}

#pragma mark - 外观（深浅色）与到期提醒与本地缓存

// 0 跟随系统 1 浅色 2 深色
static NSInteger AppearanceMode(void) {
    NSInteger m = [[NSUserDefaults standardUserDefaults] integerForKey:@"nb.appearance"];
    return (m < 0 || m > 2) ? 0 : m;
}
static NSString *AppearanceName(NSInteger m) {
    if (m == 1) return @"浅色";
    if (m == 2) return @"深色";
    return @"跟随系统";
}
static UIUserInterfaceStyle AppearanceStyle(void) {
    NSInteger m = AppearanceMode();
    if (m == 1) return UIUserInterfaceStyleLight;
    if (m == 2) return UIUserInterfaceStyleDark;
    return UIUserInterfaceStyleUnspecified;
}
static void ApplyAppearance(void) {
    UIUserInterfaceStyle st = AppearanceStyle();
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
        if (![sc isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)sc).windows) w.overrideUserInterfaceStyle = st;
    }
}
static void SetAppearanceMode(NSInteger m) {
    [[NSUserDefaults standardUserDefaults] setInteger:m forKey:@"nb.appearance"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    ApplyAppearance();
}

static void OpenPermissionSettings(void);
static BOOL RunningInLiveContainer(void);

// 通知授权状态：-1 未知 / 0 未决定 / 1 已拒绝 / 2 已允许 / 3 临时或受限 / 4 LiveContainer 宿主管理
static NSInteger NBMapNotifyStatus(UNAuthorizationStatus st) {
    if (st == UNAuthorizationStatusNotDetermined) return 0;
    if (st == UNAuthorizationStatusDenied) return 1;
    if (st == UNAuthorizationStatusAuthorized) return 2;
    return 3;
}
static void NBGetNotifyStatus(void (^cb)(NSInteger st)) {
    // LiveContainer 里通知授权记在宿主 LC 名下，App 自己查到的 NotDetermined/Denied 不可信
    if (RunningInLiveContainer()) {
        dispatch_async(dispatch_get_main_queue(), ^{ if (cb) cb(4); });
        return;
    }
    [[UNUserNotificationCenter currentNotificationCenter] getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *s) {
        NSInteger st = NBMapNotifyStatus(s.authorizationStatus);
        dispatch_async(dispatch_get_main_queue(), ^{ if (cb) cb(st); });
    }];
}
// 启动/登录后主动申请一次通知权限（系统只会弹一次，拒绝后不会反复弹）
static void NBAskNotifyAuthIfNeeded(void) {
    if (!API.token.length) return;
    if (RunningInLiveContainer()) return;
    NBGetNotifyStatus(^(NSInteger st) {
        if (st != 0) return;
        [[UNUserNotificationCenter currentNotificationCenter]
            requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge)
                         completionHandler:^(BOOL granted, NSError *err) {}];
    });
}
static void NBShowNotifyDeniedGuide(NSString *msg, void (^done)(void)) {
    NBConfirm(@"系统通知未开启",
              msg.length ? msg : @"需要允许通知才能收到到期提醒和新头条提醒。",
              @"去开启", NO, ^{ OpenPermissionSettings(); });
    if (done) done();
}

static BOOL RemindOn(void) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if (![d objectForKey:@"nb.remind"]) return YES;
    return [d boolForKey:@"nb.remind"];
}
static void SetRemindOn(BOOL on) {
    [[NSUserDefaults standardUserDefaults] setBool:on forKey:@"nb.remind"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    if (!on) {
        UNUserNotificationCenter *c = [UNUserNotificationCenter currentNotificationCenter];
        [c getPendingNotificationRequestsWithCompletionHandler:^(NSArray<UNNotificationRequest *> *reqs) {
            NSMutableArray *ids = [NSMutableArray array];
            for (UNNotificationRequest *r in reqs) if ([r.identifier hasPrefix:@"nb.dl."]) [ids addObject:r.identifier];
            if (ids.count) [c removePendingNotificationRequestsWithIdentifiers:ids];
        }];
    }
}

// 截止前 1 小时提醒：清掉旧的，按当前头条重排
static void NBReminderSync(NSArray *tasks) {
    if (!RemindOn()) return;
    if (!API.token.length) return;
    UNUserNotificationCenter *c = [UNUserNotificationCenter currentNotificationCenter];
    void (^work)(void) = ^{
        NSDateFormatter *f = [NSDateFormatter new];
        f.dateFormat = @"yyyy-MM-dd HH:mm:ss";
        [c getPendingNotificationRequestsWithCompletionHandler:^(NSArray<UNNotificationRequest *> *reqs) {
            NSMutableArray *ids = [NSMutableArray array];
            for (UNNotificationRequest *r in reqs) if ([r.identifier hasPrefix:@"nb.dl."]) [ids addObject:r.identifier];
            if (ids.count) [c removePendingNotificationRequestsWithIdentifiers:ids];
            for (NSDictionary *it in tasks) {
                if (![it isKindOfClass:NSDictionary.class]) continue;
                if (TaskAllDone(it)) continue;
                NSString *ex = NBS(it, @"expireAt");
                NSDate *d = ex.length ? [f dateFromString:ex] : nil;
                if (!d) continue;
                NSDate *fire = [d dateByAddingTimeInterval:-3600];
                NSTimeInterval iv = [fire timeIntervalSinceNow];
                if (iv < 5) continue;
                UNMutableNotificationContent *ct = [UNMutableNotificationContent new];
                ct.title = @"头条还有 1 小时到期";
                ct.body = TaskTitle(it);
                ct.sound = [UNNotificationSound defaultSound];
                ct.userInfo = @{ @"taskId": NBS(it, @"id") };
                if (@available(iOS 15.0, *)) {
                    if ([ct respondsToSelector:@selector(setInterruptionLevel:)]) ct.interruptionLevel = UNNotificationInterruptionLevelTimeSensitive;
                }
                UNTimeIntervalNotificationTrigger *tr = [UNTimeIntervalNotificationTrigger triggerWithTimeInterval:iv repeats:NO];
                UNNotificationRequest *rq = [UNNotificationRequest requestWithIdentifier:[NSString stringWithFormat:@"nb.dl.%@", NBS(it, @"id")] content:ct trigger:tr];
                [c addNotificationRequest:rq withCompletionHandler:nil];
            }
        }];
    };
    // LiveContainer 下授权记在宿主，不能再用 guest 的 requestAuthorization 结果拦住排程
    if (RunningInLiveContainer()) { work(); return; }
    [c requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge)
                    completionHandler:^(BOOL granted, NSError *err) {
        if (!granted) return;
        work();
    }];
}

// 新头条提醒开关（默认开）
static BOOL NewTaskRemindOn(void) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if (![d objectForKey:@"nb.newremind"]) return YES;
    return [d boolForKey:@"nb.newremind"];
}
static void SetNewTaskRemindOn(BOOL on) {
    [[NSUserDefaults standardUserDefaults] setBool:on forKey:@"nb.newremind"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

// 新头条发布提醒：跟上次同步时间比，发现新发布的头条就立刻发一条强提醒
static void NBNewTaskNotify(NSArray *tasks) {
    if (!NewTaskRemindOn()) return;
    if (!API.token.length) return;
    NSString *uid = NBS(UserInfo(), @"userId");
    if (!uid.length) return;
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSString *kLast = [@"nb.lastseen." stringByAppendingString:uid];
    NSString *kIds = [@"nb.seenids." stringByAppendingString:uid];
    double last = [d doubleForKey:kLast];
    NSArray *seen = [d arrayForKey:kIds];
    if (![seen isKindOfClass:NSArray.class]) seen = @[];
    NSSet *seenSet = [NSSet setWithArray:seen];
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    NSMutableArray *ids = [NSMutableArray arrayWithArray:seen];
    if (last <= 0) {
        // 第一次跑只记录基线，不补发历史头条
        for (NSDictionary *it in tasks) if ([it isKindOfClass:NSDictionary.class]) [ids addObject:NBS(it, @"id")];
        [d setDouble:[[NSDate date] timeIntervalSince1970] forKey:kLast];
        [d setObject:ids forKey:kIds];
        [d synchronize];
        return;
    }
    NSDate *lastDate = [NSDate dateWithTimeIntervalSince1970:last - 60];
    NSMutableArray *fresh = [NSMutableArray array];
    for (NSDictionary *it in tasks) {
        if (![it isKindOfClass:NSDictionary.class]) continue;
        NSString *tid = NBS(it, @"id");
        if (!tid.length) continue;
        if (![seenSet containsObject:tid]) [ids addObject:tid];
        NSDate *rel = [f dateFromString:NBS(it, @"releaseTime")];
        if (!rel || [rel compare:lastDate] == NSOrderedAscending) continue;
        NSDate *ex = [f dateFromString:NBS(it, @"expireAt")];
        if (ex && [ex timeIntervalSinceNow] <= 0) continue;
        if ([seenSet containsObject:tid]) continue;
        [fresh addObject:it];
    }
    if (ids.count > 800) ids = [[ids subarrayWithRange:NSMakeRange(ids.count - 800, 800)] mutableCopy];
    [d setDouble:[[NSDate date] timeIntervalSince1970] forKey:kLast];
    [d setObject:ids forKey:kIds];
    [d synchronize];
    if (!fresh.count) return;
    // 前台发现新头条：不管有没有系统通知权限，都在 App 内提醒一次（避免前台同时弹系统+Toast 重复）
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
        NSDictionary *it0 = fresh.firstObject;
        NSString *msg = fresh.count > 1
            ? [NSString stringWithFormat:@"新头条发布（%ld 篇）：%@ 等", (long)fresh.count, TaskTitle(it0)]
            : [NSString stringWithFormat:@"新头条发布：%@", TaskTitle(it0)];
        dispatch_async(dispatch_get_main_queue(), ^{ NTToast(msg); });
        return;
    }
    UNUserNotificationCenter *c = [UNUserNotificationCenter currentNotificationCenter];
    void (^post)(void) = ^{
        NSInteger n = MIN((NSInteger)fresh.count, 3);
        for (NSInteger i = 0; i < n; i++) {
            NSDictionary *it = fresh[i];
            UNMutableNotificationContent *ct = [UNMutableNotificationContent new];
            ct.title = fresh.count > 1 ? [NSString stringWithFormat:@"新头条发布（%ld 篇）", (long)fresh.count] : @"新头条发布";
            ct.body = TaskTitle(it);
            ct.sound = [UNNotificationSound defaultSound];
            ct.userInfo = @{ @"taskId": NBS(it, @"id") };
            if (@available(iOS 15.0, *)) {
                if ([ct respondsToSelector:@selector(setInterruptionLevel:)]) ct.interruptionLevel = UNNotificationInterruptionLevelTimeSensitive;
            }
            NSString *rid = [NSString stringWithFormat:@"nb.nt.%@", NBS(it, @"id")];
            UNNotificationRequest *rq = [UNNotificationRequest requestWithIdentifier:rid content:ct trigger:nil];
            [c addNotificationRequest:rq withCompletionHandler:nil];
        }
    };
    if (RunningInLiveContainer()) { post(); return; }
    [c requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge)
                    completionHandler:^(BOOL granted, NSError *err) {
        if (!granted) return;
        post();
    }];
}

// 后台刷新：醒来时拉一次「进行中」列表，跑到期提醒 + 新头条提醒
static void NBCacheSave(NSString *name, id obj);
static void NBBackgroundRefresh(void (^done)(BOOL ok)) {
    if (!API.token.length) { if (done) done(NO); return; }
    FetchAllTasks(nil, @"live", nil, nil, ^(NSArray *all, BOOL failed) {
        if (failed || !all.count) { if (done) done(NO); return; }
        NBCacheSave(@"tasks", all);
        NBReminderSync(all);
        NBNewTaskNotify(all);
        if (done) done(YES);
    });
}

static NSString *const kBGRefreshId = @"com.fuzhou.news.notepad.native.refresh";

// 排下一次后台刷新；受「新头条提醒」开关控制
static void NBScheduleBGRefresh(void) {
    if (@available(iOS 13.0, *)) {
        BGTaskScheduler *s = [BGTaskScheduler sharedScheduler];
        @try { [s cancelTaskRequestWithIdentifier:kBGRefreshId]; } @catch (__unused NSException *e) {}
        if (!NewTaskRemindOn()) return;
        if (!API.token.length) return;
        BGAppRefreshTaskRequest *rq = [[BGAppRefreshTaskRequest alloc] initWithIdentifier:kBGRefreshId];
        rq.earliestBeginDate = [NSDate dateWithTimeIntervalSinceNow:15 * 60];
        @try {
            [s submitTaskRequest:rq error:nil];
        } @catch (__unused NSException *e) {}
    }
}

// 1 小时内到期且未完成的头条数（用于角标）
static NSInteger DueSoonCount(NSArray *tasks) {
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    NSInteger n = 0;
    for (NSDictionary *it in tasks) {
        if (![it isKindOfClass:NSDictionary.class]) continue;
        if (TaskAllDone(it)) continue;
        NSDate *d = [f dateFromString:NBS(it, @"expireAt")];
        if (!d) continue;
        NSTimeInterval iv = [d timeIntervalSinceNow];
        if (iv > 0 && iv <= 3600) n++;
    }
    return n;
}

// 冷启动缓存：按账号隔离，避免串号
static NSString *NBCacheFile(NSString *name) {
    NSString *dir = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) firstObject];
    NSString *uid = NBS(UserInfo(), @"userId");
    return [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"nb_%@_%@.json", name, uid.length ? uid : @"guest"]];
}
static void NBCacheSave(NSString *name, id obj) {
    if (!obj) return;
    @try {
        NSData *d = [NSJSONSerialization dataWithJSONObject:@{@"t": @([[NSDate date] timeIntervalSince1970]), @"v": obj} options:0 error:nil];
        if (d) [d writeToFile:NBCacheFile(name) atomically:YES];
    } @catch (NSException *e) {}
}
static id NBCacheLoad(NSString *name) {
    NSData *d = [NSData dataWithContentsOfFile:NBCacheFile(name)];
    if (!d.length) return nil;
    id j = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
    if (![j isKindOfClass:NSDictionary.class]) return nil;
    NSNumber *t = j[@"t"];
    if (![t isKindOfClass:NSNumber.class]) return nil;
    if ([[NSDate date] timeIntervalSince1970] - t.doubleValue > 86400) return nil; // 超过一天不用
    return j[@"v"];
}
static void NBCacheClear(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) firstObject];
    for (NSString *f in [fm contentsOfDirectoryAtPath:dir error:nil]) {
        if ([f hasPrefix:@"nb_"] && [f hasSuffix:@".json"]) [fm removeItemAtPath:[dir stringByAppendingPathComponent:f] error:nil];
    }
}

#pragma mark - 统计条形（全部系统控件，零绘制）

// 一行一个 label + UIProgressView，和系统设置页的存储用量是同一种做法，画布上一个像素都不自己画
@interface NBStatRows : UIView
@property (nonatomic, copy) NSArray *rows;     // @[@{@"name":@"", @"a":@(1), @"b":@(1)}]
@property (nonatomic, strong) NSArray *tints;  // 1~2 个色
@property (nonatomic, assign) BOOL compact;
@end

@implementation NBStatRows {
    NSMutableArray *_names, *_vals, *_bars1, *_bars2;
    double _maxV;
}

- (void)setRows:(NSArray *)rows { _rows = [rows copy]; [self rebuild]; }
- (void)setTints:(NSArray *)tints { _tints = tints; [self rebuild]; }
- (void)setCompact:(BOOL)compact { _compact = compact; [self rebuild]; }

- (void)rebuild {
    for (UIView *v in self.subviews) [v removeFromSuperview];
    _names = [NSMutableArray array];
    _vals = [NSMutableArray array];
    _bars1 = [NSMutableArray array];
    _bars2 = [NSMutableArray array];
    if (!_rows.count) return;

    _maxV = 1;
    BOOL two = NO;
    for (NSDictionary *d in _rows) {
        _maxV = MAX(_maxV, [d[@"a"] doubleValue]);
        if (d[@"b"]) { two = YES; _maxV = MAX(_maxV, [d[@"b"] doubleValue]); }
    }
    UIColor *c1 = _tints.count ? _tints[0] : CBlue();
    UIColor *c2 = _tints.count > 1 ? _tints[1] : COrange();

    for (NSDictionary *d in _rows) {
        UILabel *nm = [UILabel new];
        nm.text = d[@"name"] ?: @"";
        nm.textColor = CLabel3();
        [self addSubview:nm];
        [_names addObject:nm];

        UIProgressView *p1 = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
        p1.progressTintColor = c1;
        p1.trackTintColor = CTagGray();
        p1.progress = _maxV > 0 ? (float)([d[@"a"] doubleValue] / _maxV) : 0;
        [self addSubview:p1];
        [_bars1 addObject:p1];

        if (two) {
            UIProgressView *p2 = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
            p2.progressTintColor = c2;
            p2.trackTintColor = CTagGray();
            p2.progress = _maxV > 0 ? (float)([d[@"b"] doubleValue] / _maxV) : 0;
            [self addSubview:p2];
            [_bars2 addObject:p2];
        }

        UILabel *vl = [UILabel new];
        vl.textAlignment = NSTextAlignmentRight;
        vl.textColor = CLabel();
        if (two) vl.text = [NSString stringWithFormat:@"%ld / %ld", (long)[d[@"a"] integerValue], (long)[d[@"b"] integerValue]];
        else vl.text = [NSString stringWithFormat:@"%ld", (long)[d[@"a"] integerValue]];
        [self addSubview:vl];
        [_vals addObject:vl];
    }
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    NSInteger n = (NSInteger)_names.count;
    if (!n || h < 8) return;
    NSInteger show = MIN(n, MAX(1, (NSInteger)floor(h / 12.0)));
    NSInteger from = n - show;
    CGFloat rowH = h / show;
    BOOL two = _bars2.count > 0;
    CGFloat fs = MIN(_compact ? 10 : 12, MAX(8, rowH - 4));
    // 标签宽度按真实文字量出来，避免「14日12时」被系统省略号截成「14日…」
    UIFont *nf = F(fs, UIFontWeightRegular);
    CGFloat need = 0;
    for (UILabel *nm in _names) {
        CGSize sz = [nm.text sizeWithAttributes:@{NSFontAttributeName: nf}];
        need = MAX(need, ceil(sz.width));
    }
    CGFloat nameW = MAX(_compact ? 36 : 44, need + 3);
    nameW = MIN(nameW, w * 0.44);
    CGFloat valW = two ? (_compact ? 52 : 66) : (_compact ? 34 : 48);
    CGFloat barX = nameW + 8;
    CGFloat barW = MAX(20, w - barX - valW - 8);

    for (NSInteger i = 0; i < n; i++) {
        UILabel *nm = _names[i];
        UILabel *vl = _vals[i];
        UIProgressView *p1 = _bars1[i];
        UIProgressView *p2 = two ? _bars2[i] : nil;
        if (i < from) { nm.hidden = YES; vl.hidden = YES; p1.hidden = YES; p2.hidden = YES; continue; }
        nm.hidden = NO; vl.hidden = NO; p1.hidden = NO; p2.hidden = NO;
        NSInteger k = i - from;
        CGFloat y = k * rowH;
        nm.font = F(fs, UIFontWeightRegular);
        nm.adjustsFontSizeToFitWidth = YES;
        nm.minimumScaleFactor = 0.8;
        nm.frame = CGRectMake(0, y, nameW, rowH);
        vl.font = F(fs, UIFontWeightSemibold);
        vl.frame = CGRectMake(w - valW - 2, y, valW, rowH);
        if (two) {
            CGFloat bh = MIN(4, MAX(2, rowH * 0.28));
            p1.frame = CGRectMake(barX, y + rowH / 2 - bh - 1, barW, bh);
            p2.frame = CGRectMake(barX, y + rowH / 2 + 1, barW, bh);
        } else {
            CGFloat bh = MIN(6, MAX(3, rowH * 0.4));
            p1.frame = CGRectMake(barX, y + (rowH - bh) / 2, barW, bh);
        }
    }
}
@end

@interface NBBarChart : NBStatRows
@property (nonatomic, strong) NSArray *items;
@property (nonatomic, strong) UIColor *barColor;
@end

@implementation NBBarChart
- (void)setItems:(NSArray *)items {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *d in items) {
        if (![d isKindOfClass:NSDictionary.class]) continue;
        [rows addObject:@{ @"name": d[@"name"] ?: @"", @"a": d[@"value"] ?: @0 }];
    }
    self.rows = rows;
}
- (void)setBarColor:(UIColor *)barColor { self.tints = barColor ? @[barColor] : nil; }
@end

@interface NBLineChart : NBStatRows
@property (nonatomic, strong) NSArray *labels;
@property (nonatomic, strong) NSArray *a;
@property (nonatomic, strong) NSArray *b;
@end

@implementation NBLineChart
- (void)setLabels:(NSArray *)labels { _labels = labels; [self sync]; }
- (void)setA:(NSArray *)a { _a = a; [self sync]; }
- (void)setB:(NSArray *)b { _b = b; [self sync]; }
- (void)sync {
    if (!_labels.count) return;
    NSMutableArray *rows = [NSMutableArray array];
    for (NSInteger i = 0; i < (NSInteger)_labels.count; i++) {
        NSNumber *va = i < (NSInteger)_a.count ? _a[i] : @0;
        NSNumber *vb = i < (NSInteger)_b.count ? _b[i] : @0;
        [rows addObject:@{ @"name": _labels[i] ?: @"", @"a": va, @"b": vb }];
    }
    self.compact = YES;
    self.tints = @[CBlue(), COrange()];
    self.rows = rows;
}
@end

@interface NBHistogram : NBStatRows
@property (nonatomic, strong) NSArray *items;
@end

@implementation NBHistogram
- (void)setItems:(NSArray *)items {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *d in items) {
        if (![d isKindOfClass:NSDictionary.class]) continue;
        [rows addObject:@{ @"name": d[@"name"] ?: @"", @"a": d[@"value"] ?: @0 }];
    }
    self.compact = YES;
    self.rows = rows;
}
@end

#pragma mark - 头条数据

// 单条头条的数据页：基础统计 + 时段分布 + 分享/阅读趋势 + 评论/点赞明细
@implementation TaskStatsVC {
    NSDictionary *_it;
    NSDictionary *_base;
    NSArray *_hist;
    NSArray *_trend;
    NSArray *_comments;
    NSArray *_likes;
    CGFloat _titleH;
}

- (instancetype)initWithTask:(NSDictionary *)it {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) _it = it;
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"头条数据";
    self.tableView.backgroundColor = CGroupBG();
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleSingleLine;
    self.tableView.separatorColor = CSep();
    self.tableView.rowHeight = 44;
    // 底部悬浮标签栏会压住最后几行，留出滚动余量
    self.tableView.contentInset = UIEdgeInsetsMake(0, 0, 104, 0);
    self.tableView.scrollIndicatorInsets = self.tableView.contentInset;

    NSString *tid = NBS(_it, @"id");
    if (!tid.length) return;
    NSString *sk = SessKey();
    typeof(self) ws = self;
    void (^bump)(void) = ^{ [ws.tableView reloadData]; };

    [API post:@"wechatShareTask/wapreq/taskStatisticsBaseInfo" body:@{@"id": tid} done:^(id json, NSError *e) {
        if (![sk isEqualToString:SessKey()]) return;
        if (NBI(json, @"code") == 1) ws->_base = NBD(json[@"data"]);
        bump();
    }];
    [API post:@"wechatShareTask/wapreq/taskHistogramV2" body:@{@"taskId": tid, @"taskType": @1} done:^(id json, NSError *e) {
        if (![sk isEqualToString:SessKey()]) return;
        if (NBI(json, @"code") == 1) ws->_hist = NBA(json[@"data"]);
        bump();
    }];
    [API post:@"wechatShareTask/wapreq/queryShareAndReadDaysStats" body:@{@"id": tid} done:^(id json, NSError *e) {
        if (![sk isEqualToString:SessKey()]) return;
        if (NBI(json, @"code") == 1) ws->_trend = NBA(json[@"data"]);
        bump();
    }];
    [API post:@"wechatShareTask/wapreq/taskExecLogList" body:@{@"taskId": tid, @"descType": @1, @"pageNo": @1, @"pageSize": @20} done:^(id json, NSError *e) {
        if (![sk isEqualToString:SessKey()]) return;
        if (NBI(json, @"code") == 1) ws->_comments = NBA(NBV(json[@"data"], @"list"));
        bump();
    }];
    [API post:@"wechatShareTask/wapreq/taskExecLogList" body:@{@"taskId": tid, @"descType": @2, @"pageNo": @1, @"pageSize": @20} done:^(id json, NSError *e) {
        if (![sk isEqualToString:SessKey()]) return;
        if (NBI(json, @"code") == 1) ws->_likes = NBA(NBV(json[@"data"], @"list"));
        bump();
    }];
}

// 标题行高度：按真实文本算，别写死
- (CGFloat)titleHeight:(CGFloat)w {
    CGFloat tw = w - 64;
    if (tw < 120) tw = 300;
    CGRect r = [TaskTitle(_it) boundingRectWithSize:CGSizeMake(tw, CGFLOAT_MAX)
                                            options:NSStringDrawingUsesLineFragmentOrigin
                                         attributes:@{NSFontAttributeName: F(16, UIFontWeightSemibold)}
                                            context:nil];
    CGFloat h = ceil(r.size.height) + 8;
    if (h > 132) h = 132;
    return h + 44;
}

- (NSInteger)sumOfTrend:(NSString *)key {
    NSInteger v = 0;
    for (NSDictionary *d in _trend) v += NBI(d, key);
    return v;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 6; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 1) return 6;
    if (section == 4) return MAX((NSInteger)_comments.count, 1);
    if (section == 5) return MAX((NSInteger)_likes.count, 1);
    return 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 1) return @"互动数据";
    if (section == 2) return @"时段分布（每 6 小时）";
    if (section == 3) return @"分享 / 阅读趋势（每 6 小时）";
    if (section == 4) return @"评论明细";
    if (section == 5) return @"点赞明细";
    return nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section != 1) return nil;
    if (!_base) return @"数据加载中…";
    return [NSString stringWithFormat:@"评论完成率 %.1f%% · 点赞完成率 %.1f%%\n分享与被读为服务端按 6 小时分桶的最近三天合计",
            [[_base objectForKey:@"commentProcess"] doubleValue] * 100,
            [[_base objectForKey:@"likeProcess"] doubleValue] * 100];
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) return [self titleHeight:tableView.bounds.size.width];
    if (indexPath.section == 2) return 200;
    if (indexPath.section == 3) return 180;
    return 44;
}

// 时段/趋势接口给的 label 形如 "2026-12-11 12~18"，压成 "11日12-18"
- (NSString *)shortTime:(NSString *)lbl {
    if (!lbl.length) return @"";
    NSArray *ps = [lbl componentsSeparatedByString:@" "];
    NSArray *d0 = [ps[0] componentsSeparatedByString:@"-"];
    NSString *day = (d0.count == 3 && [d0[2] integerValue] > 0)
        ? [NSString stringWithFormat:@"%ld日", (long)[d0[2] integerValue]] : ps[0];
    // 只有日期没有时段时，直接给「14日」，不要挂上年份撑宽标签
    if (ps.count < 2) return day;
    return [day stringByAppendingString:[ps[1] stringByReplacingOccurrencesOfString:@"~" withString:@"-"]];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSInteger sec = indexPath.section;
    NSString *rid = [@"ts" stringByAppendingFormat:@"%ld", (long)sec];
    UITableViewCellStyle st = (sec == 1 || sec >= 4) ? UITableViewCellStyleValue1 : UITableViewCellStyleDefault;
    UITableViewCell *c = [tableView dequeueReusableCellWithIdentifier:rid];
    if (!c) c = [[UITableViewCell alloc] initWithStyle:st reuseIdentifier:rid];
    for (UIView *v in c.contentView.subviews) [v removeFromSuperview];
    c.backgroundColor = CCell();
    c.contentView.backgroundColor = UIColor.clearColor;
    c.selectionStyle = UITableViewCellSelectionStyleNone;
    c.accessoryType = UITableViewCellAccessoryNone;
    c.textLabel.text = @"";
    c.detailTextLabel.text = @"";

    CGFloat cw = c.contentView.bounds.size.width;
    if (cw < 100) cw = tableView.bounds.size.width - 32;

    if (sec == 0) {
        CGFloat th = [self titleHeight:tableView.bounds.size.width] - 44;
        UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(16, 14, cw - 32, th)];
        t.numberOfLines = 0;
        t.font = F(16, UIFontWeightSemibold);
        t.textColor = CLabel();
        t.text = TaskTitle(_it);
        [c.contentView addSubview:t];

        NSMutableArray *tn = [NSMutableArray array];
        for (NSNumber *n in TypeBits(NBI(_it, @"isType"))) [tn addObject:TypeName(n.integerValue)];
        NSString *sub = tn.count ? [tn componentsJoinedByString:@" / "] : @"头条";
        NSString *day = Day10(NBS(_it, @"createTime"));
        if (day.length) sub = [sub stringByAppendingFormat:@" · 发布于 %@", day];
        UILabel *s2 = [[UILabel alloc] initWithFrame:CGRectMake(16, 14 + th + 6, cw - 32, 16)];
        s2.font = F(12, UIFontWeightRegular);
        s2.textColor = CLabel3();
        s2.text = sub;
        [c.contentView addSubview:s2];
        return c;
    }

    if (sec == 1) {
        NSArray *names = @[@"今日评论", @"今日点赞", @"累计评论", @"累计点赞", @"近三天分享", @"近三天被读"];
        NSArray *keys = @[@"todayCommentTimes", @"todayLikeTimes", @"totalCommentTimes", @"totalLikeTimes"];
        c.textLabel.text = names[indexPath.row];
        c.textLabel.font = F(15, UIFontWeightRegular);
        c.textLabel.textColor = CLabel();
        if (indexPath.row >= 4) {
            NSString *k = indexPath.row == 4 ? @"shareTimes" : @"shareBeRead";
            c.detailTextLabel.text = _trend.count ? [NSString stringWithFormat:@"%ld", (long)[self sumOfTrend:k]] : @"—";
        } else {
            c.detailTextLabel.text = _base ? [NSString stringWithFormat:@"%ld", (long)NBI(_base, keys[indexPath.row])] : @"—";
        }
        c.detailTextLabel.font = F(15, UIFontWeightSemibold);
        c.detailTextLabel.textColor = CLabel2();
        return c;
    }

    if (sec == 2) {
        if (!_hist.count) { [self emptyIn:c width:cw height:200 text:@"暂无时段数据"]; return c; }
        NSMutableArray *items = [NSMutableArray array];
        double sum = 0;
        for (NSDictionary *d in _hist) {
            double v = [[d objectForKey:@"value"] doubleValue];
            sum += v;
            [items addObject:@{@"name": [self shortTime:NBS(d, @"label")], @"value": @(v)}];
        }
        if (sum <= 0) { [self emptyIn:c width:cw height:200 text:@"这几天还没有互动记录"]; return c; }
        NBHistogram *hchart = [[NBHistogram alloc] initWithFrame:CGRectMake(12, 8, cw - 24, 184)];
        hchart.backgroundColor = UIColor.clearColor;
        hchart.items = items;
        [c.contentView addSubview:hchart];
        return c;
    }

    if (sec == 3) {
        if (!_trend.count) { [self emptyIn:c width:cw height:180 text:@"暂无分享数据"]; return c; }
        NSMutableArray *lbs = [NSMutableArray array], *as = [NSMutableArray array], *bs = [NSMutableArray array];
        for (NSDictionary *d in _trend) {
            [lbs addObject:[self shortTime:NBS(d, @"dayStr")]];
            [as addObject:@(NBI(d, @"shareTimes"))];
            [bs addObject:@(NBI(d, @"shareBeRead"))];
        }
        NBLineChart *lc = [[NBLineChart alloc] initWithFrame:CGRectMake(12, 6, cw - 24, 168)];
        lc.backgroundColor = UIColor.clearColor;
        lc.labels = lbs;
        lc.a = as;
        lc.b = bs;
        [c.contentView addSubview:lc];
        return c;
    }

    NSArray *arr = sec == 4 ? _comments : _likes;
    if (!arr.count) {
        c.textLabel.text = @"暂无记录";
        c.textLabel.font = F(15, UIFontWeightRegular);
        c.textLabel.textColor = CLabel3();
        return c;
    }
    NSDictionary *d = arr[indexPath.row];
    NBBookLearnFull(NBS(d, @"name"), NBS(d, @"username"), NBS(d, @"userId"));
    NSString *nm = NBS(d, @"name");
    if (!nm.length) nm = NBS(d, @"username");
    c.textLabel.text = nm.length ? nm : @"—";
    c.textLabel.font = F(15, UIFontWeightRegular);
    c.textLabel.textColor = CLabel();
    NSInteger times = sec == 4 ? NBI(d, @"commentTimes") : NBI(d, @"likeTimes");
    NSString *t2 = NBS(d, @"createTime");
    c.detailTextLabel.text = times > 0 ? [NSString stringWithFormat:@"%ld 次", (long)times] : (t2.length ? [Day10(t2) stringByAppendingString:@" "] : @"");
    c.detailTextLabel.font = F(13, UIFontWeightRegular);
    c.detailTextLabel.textColor = CLabel3();
    return c;
}

// 空态：居中的一行灰字，别留一整张空卡片
- (void)emptyIn:(UITableViewCell *)c width:(CGFloat)w height:(CGFloat)h text:(NSString *)text {
    UILabel *e = [[UILabel alloc] initWithFrame:CGRectMake(12, 0, w - 24, h)];
    e.autoresizingMask = UIViewAutoresizingFlexibleHeight;
    e.text = text;
    e.font = F(13, UIFontWeightRegular);
    e.textColor = CLabel3();
    e.textAlignment = NSTextAlignmentCenter;
    [c.contentView addSubview:e];
}

@end

#pragma mark - 头条页

static NSString *NBTodayStr(void) {
    static NSDateFormatter *f;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        f = [[NSDateFormatter alloc] init];
        f.locale = [[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
        f.timeZone = [NSTimeZone localTimeZone];
        f.dateFormat = @"yyyy-MM-dd";
    });
    return [f stringFromDate:[NSDate date]];
}

static NSString *const kTodayPointsCache = @"nb.todaypts";

// 按当天积分流水汇总：总积分 + 分享/评论/点赞三类（只统计正积分；评论含评中评，点赞含在看，分享含抖音/快手）
// 流水按时间倒序，翻到早于今天的第一条即停；最多翻 10 页，避免异常数据把整页卡住。
static void FetchTodayPoints(void (^done)(NSDictionary *stats, BOOL ok)) {
    NSString *today = NBTodayStr();
    NSString *uid = NBS(UserInfo(), @"userId");
    __block NSInteger total = 0, share = 0, comment = 0, like = 0;
    __block NSInteger page = 1, guard = 0;
    __block BOOL finished = NO;
    void (^finish)(BOOL) = ^(BOOL ok) {
        if (finished) return;
        finished = YES;
        if (!ok) { if (done) done(nil, NO); return; }
        NSDictionary *st = @{@"date": today ?: @"", @"userId": uid ?: @"",
                             @"total": @(total), @"share": @(share),
                             @"comment": @(comment), @"like": @(like)};
        if (done) done(st, YES);
    };
    __block void (^step)(void);
    step = ^{
        if (guard++ > 10) { finish(YES); return; }
        [API post:@"integralController/wapreq/myIntegralRecords"
             body:@{@"pageNo": @(page), @"pageSize": @100}
             done:^(id json, NSError *e) {
            if (finished) return;
            if (e || NBI(json, @"code") != 1) { finish(NO); return; }
            id data = NBV(json, @"data");
            NSArray *list = NBA(NBV(data, @"list"));
            if (!list.count) { finish(YES); return; }
            BOOL older = NO;
            for (NSDictionary *r in list) {
                if (![r isKindOfClass:NSDictionary.class]) continue;
                NSString *ct = NBS(r, @"createTime");
                if (ct.length >= 10) {
                    NSString *d = [ct substringToIndex:10];
                    if ([d compare:today] == NSOrderedAscending) { older = YES; break; }
                    if (![d isEqualToString:today]) continue;
                }
                NSInteger pts = NBI(r, @"integral");
                if (pts <= 0) continue;
                NSInteger t = NBI(r, @"integralType");
                total += pts;
                if (t == 1 || t == 16 || t == 17) share += pts;
                else if (t == 4 || t == 9) comment += pts;
                else if (t == 5 || t == 21) like += pts;
            }
            NSInteger dataTotal = NBI(data, @"total");
            if (older || (NSInteger)list.count < 100 || (dataTotal > 0 && page * 100 >= dataTotal)) {
                finish(YES);
                return;
            }
            page++;
            step();
        }];
    };
    step();
}

@interface TasksVC : UITableViewController <UITextFieldDelegate>
@end

@implementation TasksVC {
    NSMutableArray *_all;
    NSMutableArray *_rows;
    NSMutableArray *_pills;
    UISegmentedControl *_seg;
    UIView *_header;
    UILabel *_empty;
    NSString *_filter;
    NSString *_cs;
    NSString *_ce;
    BOOL _busy;
    NSInteger _kind;
    BOOL _sharing;
    BOOL _laying;
    BOOL _searchEditing;
    CGFloat _kbTop;
    UIView *_searchCancel;
    UISearchTextField *_sb;
    UITextField *_search;
    NSString *_q;
    NSTimer *_deb;
    NSTimer *_tick;
    NSArray *_tags;
    NSSet *_selTagIds;
    NSSet *_selTagNames;
    BOOL _tagsLoading;
    NSInteger _tries;
    // 已过期：服务端不再下发过期头条，改成本地归档 + 积分流水反查，支持一直下滑加载
    NSInteger _expPage;
    BOOL _expDone;
    BOOL _expLoading;
    NSInteger _expEmptyRuns;
    BOOL _expBaseLoaded;
    NSSet *_expActiveIds;
    NSMutableArray *_expArchived;
    NSMutableDictionary *_expSynth;
    // 下拉今日积分区 + 自定义下拉刷新阈值
    UIView *_pullPanel;
    UIView *_pullCard;
    UILabel *_pullCap;
    UILabel *_pullTotal;
    UILabel *_pullBreak;
    UIView *_pullSep;
    UILabel *_pullNewCap;
    UILabel *_pullNew;
    UILabel *_pullHint;
    BOOL _pullActive;
    BOOL _pullRetracted;
    CGFloat _pullPeak;
    NSDictionary *_todayStats;
    NSDictionary *_todayNew;
    BOOL _todayLoading;
    BOOL _todayFailed;
    NSTimeInterval _todayAt;
}

- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"头条";
    _all = [NSMutableArray array];
    _rows = [NSMutableArray array];
    self.tableView.backgroundColor = CGroupBG();
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleSingleLine;
    self.tableView.separatorColor = CSep();
    self.tableView.separatorInset = UIEdgeInsetsMake(0, 68, 0, 16);
    self.tableView.rowHeight = 108;

    _header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 54)];
    _header.backgroundColor = CGroupBG();
    _header.clipsToBounds = NO;
    _pills = [NSMutableArray array];

    _sb = [[UISearchTextField alloc] initWithFrame:CGRectZero];
    _sb.placeholder = @"搜索头条标题";
    _sb.font = F(15, UIFontWeightRegular);
    _sb.textColor = CLabel();
    _sb.returnKeyType = UIReturnKeySearch;
    _sb.clearButtonMode = UITextFieldViewModeWhileEditing;
    _sb.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _sb.autocorrectionType = UITextAutocorrectionTypeNo;
    _sb.delegate = self;
    [_sb addTarget:self action:@selector(searchChanged) forControlEvents:UIControlEventEditingChanged];
    _search = _sb;
    [self.view addSubview:_sb];

    UIBarButtonItem *fs1 = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil];
    UIBarButtonItem *fs2 = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil];
    UIBarButtonItem *xi = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"xmark"] style:UIBarButtonItemStylePlain target:self action:@selector(cancelSearch)];
    xi.accessibilityLabel = @"取消搜索";
    _searchCancel = NBGlassBar(@[fs1, xi, fs2], 44, 44);
    _searchCancel.hidden = YES;
    [self.view addSubview:_searchCancel];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(kbWillChange:) name:UIKeyboardWillChangeFrameNotification object:nil];

    _seg = [[UISegmentedControl alloc] initWithItems:@[@"全部", @"评论", @"点赞", @"分享"]];
    _seg.selectedSegmentIndex = 0;
    _seg.frame = CGRectMake(16, 11, self.view.bounds.size.width - 32, 32);
    _seg.apportionsSegmentWidthsByContent = NO;
    [_seg addTarget:self action:@selector(segChanged) forControlEvents:UIControlEventValueChanged];
    [_header addSubview:_seg];
    self.tableView.tableHeaderView = _header;

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"一键分享" style:UIBarButtonItemStylePlain target:self action:@selector(oneKey)];
    [self refreshFilterBtn];
    [self setupPullPanel];
    [self restoreTodayStatsCache];

    // 冷启动：先把上次的数据画出来，再静默拉新的
    id cached = NBCacheLoad(@"tasks");
    if ([cached isKindOfClass:NSArray.class]) {
        for (NSDictionary *it in cached) if ([it isKindOfClass:NSDictionary.class]) [_all addObject:it];
        if (_all.count) [self rebuild];
    }

    [self loadTags];
    [self load];
    [self loadTodayStatsIfStale:0];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshFilterBtn];
    [self syncSearchHost];
    [self startTick];
    [self loadTodayStatsIfStale:3.0];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self stopTick];
    _sb.hidden = YES;
    _searchCancel.hidden = YES;
    _pullActive = NO;
    [self hidePullPanel];
}

- (void)dealloc {
    [_tick invalidate];
    [_deb invalidate];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)startTick {
    if (_tick) return;
    __weak typeof(self) ws = self;
    _tick = [NSTimer timerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *t) {
        [ws tickCountdowns];
    }];
    [[NSRunLoop mainRunLoop] addTimer:_tick forMode:NSRunLoopCommonModes];
    [self tickCountdowns];
}

- (void)stopTick {
    [_tick invalidate];
    _tick = nil;
}

- (void)tickCountdowns {
    for (UITableViewCell *c in self.tableView.visibleCells) {
        if ([c isKindOfClass:TaskCell.class]) [(TaskCell *)c tickCountdown];
    }
}

- (void)refreshFilterBtn {
    NSString *t = FilterName(_filter, _cs, _ce);
    if (_selTagIds.count) t = [NSString stringWithFormat:@"%@ · 标签%ld", t, (long)_selTagIds.count];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:t style:UIBarButtonItemStylePlain target:self action:@selector(openFilter)];
}

- (void)loadTags {
    if (_tagsLoading) return;
    _tagsLoading = YES;
    typeof(self) s = self;
    [API post:@"wechatShareTaskTags/wapreq/allTags" body:@{} done:^(id json, NSError *e) {
        s->_tagsLoading = NO;
        if (NBI(json, @"code") != 1) return;
        NSMutableArray *arr = [NSMutableArray array];
        for (NSDictionary *it in NBA(json[@"data"])) if ([it isKindOfClass:NSDictionary.class]) [arr addObject:it];
        s->_tags = arr;
    }];
}

- (BOOL)textFieldShouldReturn:(UITextField *)tf {
    [tf resignFirstResponder];
    [self searchNow];
    return YES;
}

- (BOOL)textFieldShouldClear:(UITextField *)tf {
    _q = nil;
    [self load];
    return YES;
}

- (void)searchChanged {
    [_deb invalidate];
    _deb = [NSTimer scheduledTimerWithTimeInterval:0.5 target:self selector:@selector(searchNow) userInfo:nil repeats:NO];
}

- (void)searchNow {
    [_deb invalidate];
    _deb = nil;
    NSString *t = [_sb.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ((t.length == 0 && !_q.length) || (t.length && [t isEqualToString:_q])) return;
    _q = [t copy];
    [self load];
}



- (void)openFilter {
    if (!_tags.count) [self loadTags];
    FilterVC *f = [FilterVC new];
    f.filter = _filter;
    f.cStart = _cs;
    f.cEnd = _ce;
    f.tags = _tags;
    f.selTagIds = _selTagIds;
    f.selTagNames = _selTagNames;
    typeof(self) s = self;
    f.onDone = ^(NSString *fl, NSString *st, NSString *en, NSSet *ids, NSSet *nms) {
        s->_filter = [fl copy];
        s->_cs = [st copy];
        s->_ce = [en copy];
        s->_selTagIds = [ids copy];
        s->_selTagNames = [nms copy];
        s->_pullActive = NO;
        s->_pullPeak = 0;
        s->_pullRetracted = NO;
        [s hidePullPanel];
        [s refreshFilterBtn];
        [s load];
        if (![s expiredMode]) [s loadTodayStatsIfStale:0];
    };
    f.onFix = ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [s.navigationController pushViewController:[FixVC new] animated:YES];
        });
    };
    UINavigationController *fn = [[UINavigationController alloc] initWithRootViewController:f];
    fn.modalPresentationStyle = UIModalPresentationPageSheet;
    UISheetPresentationController *fsc = fn.sheetPresentationController;
    fsc.detents = @[UISheetPresentationControllerDetent.mediumDetent, UISheetPresentationControllerDetent.largeDetent];
    fsc.prefersGrabberVisible = YES;
    fsc.preferredCornerRadius = 24;
    [self presentViewController:fn animated:YES completion:nil];
}

- (void)layoutPills {
    CGFloat w = self.view.bounds.size.width;
    _seg.frame = CGRectMake(16, 11, w - 32, 32);
    if (fabs(_header.frame.size.width - w) > 0.5) {
        _header.frame = CGRectMake(0, 0, w, 54);
        self.tableView.tableHeaderView = _header;
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (_laying) return;
    _laying = YES;
    if (_seg) [self layoutPills];
    [self layoutSearchBar];
    _laying = NO;
}

- (CGFloat)searchBarBase {
    UIView *win = self.view.window ?: self.view;
    CGFloat H = win.bounds.size.height;
    // 系统键盘布局引导会随键盘高度实时变化，比键盘通知更可靠
    CGRect kg = self.view.keyboardLayoutGuide.layoutFrame;
    if (kg.size.height > 1) {
        CGRect kw = [self.view convertRect:kg toView:win];
        CGFloat top = kw.origin.y;
        if (top > 60 && top < H - 20) return top - 10;
    }
    if (_kbTop > 1 && _kbTop < H - 1) return _kbTop - 10;
    UITabBar *tb = self.tabBarController.tabBar;
    if (tb && !tb.hidden && tb.bounds.size.height > 1) {
        CGRect t = [tb convertRect:tb.bounds toView:win];
        if (t.size.height > 1 && t.origin.y < H - 1) return t.origin.y - 8;
    }
    return H - 42;
}

- (void)layoutSearchBar {
    if (!_sb) return;
    UIView *host = _sb.superview ?: self.view;
    CGFloat W = host.bounds.size.width, H = host.bounds.size.height;
    if (W < 1 || H < 1) return;
    CGFloat base = [self searchBarBase];
    CGFloat side = 12, cancelW = 44, gap = 8;
    CGFloat barW = W - side * 2 - (_searchEditing ? cancelW + gap : 0);
    CGFloat y = round(base - 44);
    CGRect f = CGRectMake(side, y, barW, 44);
    if (!CGRectEqualToRect(_sb.frame, f)) _sb.frame = f;
    if (_searchCancel) {
        CGRect cf = CGRectMake(W - side - cancelW, y, cancelW, 44);
        if (!CGRectEqualToRect(_searchCancel.frame, cf)) _searchCancel.frame = cf;
    }
    CGFloat inset = H - (base - 44) + 12;
    UIEdgeInsets in = self.tableView.contentInset;
    if (fabs(in.bottom - inset) > 0.5) {
        in.bottom = inset;
        self.tableView.contentInset = in;
    }
}

- (void)syncSearchHost {
    if (!_sb) return;
    UIView *host = self.navigationController.view ?: self.view;
    if (_sb.superview != host) {
        [host addSubview:_sb];
        [host addSubview:_searchCancel];
    }
    [host bringSubviewToFront:_sb];
    [host bringSubviewToFront:_searchCancel];
    _sb.hidden = NO;
    _searchCancel.hidden = !_searchEditing;
    [self layoutSearchBar];
}

- (void)kbWillChange:(NSNotification *)n {
    UIView *win = self.view.window ?: self.view;
    CGRect kf = [n.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect kv = kf;
    CGFloat H = win.bounds.size.height;
    _kbTop = (kv.origin.y >= H - 1) ? -1 : kv.origin.y;
    NSTimeInterval d = [n.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    [UIView animateWithDuration:(d > 0 ? d : 0.25) delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
        [self layoutSearchBar];
    } completion:nil];
}

- (void)textFieldDidBeginEditing:(UITextField *)tf {
    [self setSearchEditing:YES];
    NSArray *delays = @[@0.05, @0.25, @0.5];
    for (NSNumber *d in delays) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self layoutSearchBar];
        });
    }
}

- (void)textFieldDidEndEditing:(UITextField *)tf {
    [self setSearchEditing:NO];
}

- (void)setSearchEditing:(BOOL)editing {
    if (!_searchCancel) return;
    if (_searchEditing == editing) return;
    _searchEditing = editing;
    _searchCancel.hidden = !editing;
    [UIView animateWithDuration:0.2 animations:^{
        [self layoutSearchBar];
    }];
}

- (void)cancelSearch {
    _sb.text = @"";
    _q = nil;
    [_sb resignFirstResponder];
    [self setSearchEditing:NO];
    [self load];
}

// 评论含评中评(8)，点赞含评中赞(16)
- (BOOL)matchKind:(NSDictionary *)it {
    NSInteger t = NBI(it, @"isType");
    if (_kind == 0) return YES;
    if (_kind == 1) return (t & 1) || (t & 8);
    if (_kind == 2) return (t & 2) || (t & 16);
    return (t & 4) != 0;
}

- (void)segChanged {
    NSInteger i = _seg.selectedSegmentIndex;
    _kind = i == 0 ? 0 : (i == 1 ? 1 : (i == 2 ? 2 : 4));
    [self rebuild];
}

- (BOOL)expiredMode { return [_filter isEqualToString:@"expired"]; }

- (void)load {
    if (_busy) return;
    if ([self expiredMode]) { [self loadExpiredReset]; return; }
    _busy = YES;
    NSString *sk = SessKey();
    typeof(self) s = self;
    NSString *fl = _filter.length ? _filter : @"live";
    NSString *qq = _q.length ? _q : nil;
    FetchAllTasks(qq, fl, _cs, _ce, ^(NSArray *all, BOOL failed) {
        if (![sk isEqualToString:SessKey()]) { s->_busy = NO; return; }
        s->_busy = NO;
        [s.refreshControl endRefreshing];
        // 拉失败时保留上次的记录，不要把已经画出来的列表清空
        if (failed && s->_all.count) {
            [s rebuild];
            NTToast(@"网络没连上，先显示上次的记录");
            return;
        }
        // 冷启动时登录态/网络可能还没就绪：失败且没有缓存就自动再试两次
        if (failed && !s->_all.count && s->_tries < 2) {
            s->_tries++;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [s load];
            });
            return;
        }
        s->_tries = 0;
        [s->_all removeAllObjects];
        for (NSDictionary *it in all) if ([it isKindOfClass:NSDictionary.class]) [s->_all addObject:it];
        // 拉到的头条全部归档，过期以后还能从「已过期」里翻出来
        NBArchiveMerge(all);
        [s rebuild];
        [s loadTodayStatsIfStale:2.0];
        if (s->_all.count) {
            NBCacheSave(@"tasks", s->_all);
            NBReminderSync(s->_all);
            NBNewTaskNotify(s->_all);
        }
    });
}

- (void)loadExpiredReset {
    if (_expLoading) return;
    _expPage = 1;
    _expDone = NO;
    _expEmptyRuns = 0;
    _expBaseLoaded = NO;
    _expActiveIds = [NSSet set];
    _expArchived = [NSMutableArray array];
    _expSynth = [NSMutableDictionary dictionary];
    gFetchErr = 0;
    [_all removeAllObjects];
    [self refreshControlEnd];
    [self rebuild];
    [self fetchExpiredPage];
}

- (void)refreshControlEnd {
    [self.refreshControl endRefreshing];
    if (!_pullActive) [self hidePullPanel];
}

#pragma mark - 下拉今日积分区

- (void)setupPullPanel {
    _pullPanel = [[UIView alloc] initWithFrame:CGRectZero];
    _pullPanel.backgroundColor = CGroupBG();
    _pullPanel.clipsToBounds = YES;
    _pullPanel.hidden = YES;
    _pullPanel.userInteractionEnabled = NO;
    [self.tableView addSubview:_pullPanel];

    _pullCard = [[UIView alloc] initWithFrame:CGRectZero];
    _pullCard.backgroundColor = CCell();
    _pullCard.layer.cornerRadius = 12;
    _pullCard.layer.cornerCurve = kCACornerCurveContinuous;
    [_pullPanel addSubview:_pullCard];

    _pullCap = [[UILabel alloc] initWithFrame:CGRectZero];
    _pullCap.text = @"今日积分";
    _pullCap.font = F(12, UIFontWeightSemibold);
    _pullCap.textColor = CLabel2();
    [_pullCard addSubview:_pullCap];

    _pullTotal = [[UILabel alloc] initWithFrame:CGRectZero];
    _pullTotal.font = F(20, UIFontWeightBold);
    _pullTotal.textColor = CLabel();
    _pullTotal.adjustsFontSizeToFitWidth = YES;
    _pullTotal.minimumScaleFactor = 0.75;
    [_pullCard addSubview:_pullTotal];

    _pullBreak = [[UILabel alloc] initWithFrame:CGRectZero];
    _pullBreak.font = F(14, UIFontWeightSemibold);
    _pullBreak.textColor = CLabel2();
    _pullBreak.numberOfLines = 1;
    _pullBreak.adjustsFontSizeToFitWidth = YES;
    _pullBreak.minimumScaleFactor = 0.75;
    [_pullCard addSubview:_pullBreak];

    _pullSep = [[UIView alloc] initWithFrame:CGRectZero];
    _pullSep.backgroundColor = CSep();
    [_pullCard addSubview:_pullSep];

    _pullNewCap = [[UILabel alloc] initWithFrame:CGRectZero];
    _pullNewCap.text = @"今日发布头条";
    _pullNewCap.font = F(12, UIFontWeightSemibold);
    _pullNewCap.textColor = CLabel2();
    [_pullCard addSubview:_pullNewCap];

    _pullNew = [[UILabel alloc] initWithFrame:CGRectZero];
    _pullNew.font = F(14, UIFontWeightSemibold);
    _pullNew.textColor = CLabel2();
    _pullNew.numberOfLines = 1;
    _pullNew.adjustsFontSizeToFitWidth = YES;
    _pullNew.minimumScaleFactor = 0.75;
    [_pullCard addSubview:_pullNew];

    _pullHint = [[UILabel alloc] initWithFrame:CGRectZero];
    _pullHint.font = F(12, UIFontWeightRegular);
    _pullHint.textColor = CLabel3();
    _pullHint.textAlignment = NSTextAlignmentCenter;
    _pullHint.text = @"继续下拉刷新";
    [_pullPanel addSubview:_pullHint];

    [self updatePullStatsUI];
}

- (void)restoreTodayStatsCache {
    NSDictionary *c = [[NSUserDefaults standardUserDefaults] dictionaryForKey:kTodayPointsCache];
    if (![c isKindOfClass:NSDictionary.class]) return;
    if (![NBS(c, @"date") isEqualToString:NBTodayStr()]) return;
    if (![NBS(c, @"userId") isEqualToString:NBS(UserInfo(), @"userId")]) return;
    _todayStats = c;
    _todayAt = [[c objectForKey:@"ts"] doubleValue];
    [self updatePullStatsUI];
}

- (void)loadTodayStatsIfStale:(NSTimeInterval)maxAge {
    if ([self expiredMode]) return;
    NSString *today = NBTodayStr();
    NSString *uid = NBS(UserInfo(), @"userId");
    if (!_todayStats || ![NBS(_todayStats, @"date") isEqualToString:today] ||
        ![NBS(_todayStats, @"userId") isEqualToString:uid]) {
        _todayStats = nil;
        [self restoreTodayStatsCache];
        [self updatePullStatsUI];
    }
    if (_todayLoading) return;
    if (_todayStats && maxAge > 0 && [NSDate date].timeIntervalSince1970 - _todayAt < maxAge) return;
    [self loadTodayStats];
}

- (void)loadTodayStats {
    if (_todayLoading || [self expiredMode]) return;
    _todayLoading = YES;
    _todayFailed = NO;
    [self updatePullStatsUI];
    NSString *sk = SessKey();
    typeof(self) s = self;
    FetchTodayPoints(^(NSDictionary *stats, BOOL ok) {
        if (![sk isEqualToString:SessKey()]) { s->_todayLoading = NO; return; }
        s->_todayLoading = NO;
        if (ok && stats) {
            NSMutableDictionary *st = [stats mutableCopy];
            st[@"ts"] = @([NSDate date].timeIntervalSince1970);
            s->_todayStats = [st copy];
            s->_todayAt = [st[@"ts"] doubleValue];
            s->_todayFailed = NO;
            NSUserDefaults *df = [NSUserDefaults standardUserDefaults];
            [df setObject:st forKey:kTodayPointsCache];
            [df synchronize];
        } else {
            s->_todayFailed = YES;
        }
        [s updatePullStatsUI];
    });
}

- (NSAttributedString *)pullBreakdownText {
    NSInteger share = NBI(_todayStats, @"share");
    NSInteger comment = NBI(_todayStats, @"comment");
    NSInteger like = NBI(_todayStats, @"like");
    NSMutableAttributedString *out = [[NSMutableAttributedString alloc] init];
    void (^add)(NSString *, NSInteger, UIColor *) = ^(NSString *name, NSInteger val, UIColor *col) {
        if (val <= 0) return;
        if (out.length) {
            [out appendAttributedString:[[NSAttributedString alloc] initWithString:@"   ·   "
                attributes:@{NSFontAttributeName: F(13, UIFontWeightRegular), NSForegroundColorAttributeName: CLabel3()}]];
        }
        NSString *txt = [NSString stringWithFormat:@"%@ %ld 分", name, (long)val];
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:txt
            attributes:@{NSFontAttributeName: F(14, UIFontWeightSemibold), NSForegroundColorAttributeName: col}]];
    };
    add(@"分享", share, CBlue());
    add(@"评论", comment, CGreen());
    add(@"点赞", like, COrange());
    return out.length ? out : nil;
}

// 今日发布头条按任务类型计数：分享=bit4；评论=bit1/8；点赞=bit2/16。
// 默认「进行中」列表的 _all 是完整的进行中任务；搜索/其它筛选时沿用最近一次全量统计。
- (NSDictionary *)todayNewCounts {
    NSString *today = NBTodayStr();
    BOOL full = !_q.length && (!_filter.length || [_filter isEqualToString:@"live"]);
    if (full) {
        NSInteger share = 0, comment = 0, like = 0;
        for (NSDictionary *it in _all) {
            if (![it isKindOfClass:NSDictionary.class]) continue;
            NSString *rt = NBS(it, @"releaseTime");
            if (rt.length < 10) rt = NBS(it, @"createTime");
            if (rt.length < 10 || ![[rt substringToIndex:10] isEqualToString:today]) continue;
            NSInteger t = NBI(it, @"isType");
            if (t & 4) share++;
            if ((t & 1) || (t & 8)) comment++;
            if ((t & 2) || (t & 16)) like++;
        }
        _todayNew = @{@"date": today ?: @"", @"share": @(share), @"comment": @(comment), @"like": @(like)};
        return _todayNew;
    }
    if (_todayNew && [NBS(_todayNew, @"date") isEqualToString:today]) return _todayNew;
    return @{@"date": today ?: @"", @"share": @0, @"comment": @0, @"like": @0};
}

- (NSAttributedString *)pullNewTaskText {
    NSDictionary *c = [self todayNewCounts];
    NSInteger share = NBI(c, @"share");
    NSInteger comment = NBI(c, @"comment");
    NSInteger like = NBI(c, @"like");
    if (share <= 0 && comment <= 0 && like <= 0) return nil;
    NSMutableAttributedString *out = [[NSMutableAttributedString alloc] init];
    void (^add)(NSString *, NSInteger, UIColor *) = ^(NSString *name, NSInteger val, UIColor *col) {
        if (val <= 0) return;
        if (out.length) {
            [out appendAttributedString:[[NSAttributedString alloc] initWithString:@"   ·   "
                attributes:@{NSFontAttributeName: F(13, UIFontWeightRegular), NSForegroundColorAttributeName: CLabel3()}]];
        }
        NSString *txt = [NSString stringWithFormat:@"%@ %ld 条", name, (long)val];
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:txt
            attributes:@{NSFontAttributeName: F(14, UIFontWeightSemibold), NSForegroundColorAttributeName: col}]];
    };
    add(@"分享", share, CBlue());
    add(@"评论", comment, CGreen());
    add(@"点赞", like, COrange());
    return out.length ? out : nil;
}

- (void)updatePullStatsUI {
    if (!_pullTotal) return;
    // 今日发布头条（与积分是否拉到无关，始终按当前任务列表刷新）
    NSAttributedString *nt = [self pullNewTaskText];
    if (nt) {
        _pullNew.attributedText = nt;
    } else {
        _pullNew.attributedText = nil;
        _pullNew.font = F(14, UIFontWeightMedium);
        _pullNew.textColor = CLabel2();
        _pullNew.text = @"今日无新增头条";
    }
    if (!_todayStats) {
        _pullTotal.font = F(18, UIFontWeightSemibold);
        _pullTotal.textColor = _todayFailed ? CLabel2() : CLabel3();
        _pullTotal.text = _todayFailed ? @"今日积分没拉到" : @"正在统计今日积分…";
        _pullBreak.attributedText = nil;
        _pullBreak.text = _todayFailed ? @"松手刷新重试" : @"";
        return;
    }
    _pullTotal.font = F(20, UIFontWeightBold);
    _pullTotal.textColor = CLabel();
    _pullTotal.text = [NSString stringWithFormat:@"今日共积 %ld 分", (long)NBI(_todayStats, @"total")];
    NSAttributedString *br = [self pullBreakdownText];
    if (br) _pullBreak.attributedText = br;
    else { _pullBreak.attributedText = nil; _pullBreak.text = @""; }
}

- (CGFloat)pullThreshold {
    // 信息面板（卡片 + 底部提示）完全露出即可触发
    return 190.0;
}

- (void)layoutPullPanelForPull:(CGFloat)pull {
    if (!_pullPanel) return;
    if (pull <= 0.5) { [self hidePullPanel]; return; }
    CGFloat w = self.tableView.bounds.size.width;
    _pullPanel.hidden = NO;
    // 面板放在内容区上方（内容坐标 y 为负），贴住导航栏下沿，随下拉高度展开
    _pullPanel.frame = CGRectMake(0, -pull, w, pull);
    BOOL exp = [self expiredMode];
    _pullCard.hidden = exp;
    if (!exp) {
        CGFloat cw = MAX(120.0, w - 32.0);
        _pullCard.frame = CGRectMake(16, 8, cw, 150);
        _pullCap.frame = CGRectMake(14, 11, cw - 28, 16);
        _pullTotal.frame = CGRectMake(14, 27, cw - 28, 26);
        _pullBreak.frame = CGRectMake(14, 58, cw - 28, 20);
        _pullSep.frame = CGRectMake(14, 87, cw - 28, 1.0 / UIScreen.mainScreen.scale);
        _pullNewCap.frame = CGRectMake(14, 99, cw - 28, 16);
        _pullNew.frame = CGRectMake(14, 116, cw - 28, 20);
        _pullHint.frame = CGRectMake(16, 168, w - 32, 18);
        _pullHint.hidden = pull < 186;
    } else {
        _pullHint.frame = CGRectMake(16, 16, w - 32, 18);
        _pullHint.hidden = pull < 40;
    }
    CGFloat th = [self pullThreshold];
    if (_pullRetracted) {
        _pullHint.text = @"已回缩 · 松手不刷新";
        _pullHint.textColor = CLabel3();
    } else if (_pullPeak >= th && pull >= th - 0.5) {
        _pullHint.text = @"松手刷新";
        _pullHint.textColor = CBlue();
    } else {
        _pullHint.text = @"继续下拉刷新";
        _pullHint.textColor = CLabel3();
    }
}

- (void)hidePullPanel {
    if (!_pullPanel) return;
    _pullPanel.hidden = YES;
    _pullHint.hidden = YES;
}

// 第一页之前先确认「当前还没过期」的任务 id，作为「进行中」的排除集
- (void)expLoadBase {
    NSString *sk = SessKey();
    typeof(self) s = self;
    FetchAllTasks(self->_q, @"30", nil, nil, ^(NSArray *active, BOOL failed) {
        if (![sk isEqualToString:SessKey()]) { s->_expLoading = NO; return; }
        if (failed && !active.count) {
            s->_expLoading = NO;
            if (!s->_all.count) { gFetchErr = 1; [s rebuild]; }
            [s updateFoot];
            return;
        }
        NSMutableSet *ids = [NSMutableSet set];
        for (NSDictionary *x in active) {
            if (![x isKindOfClass:NSDictionary.class]) continue;
            NSString *i2 = NBS(x, @"id");
            if (i2.length) [ids addObject:i2];
        }
        NBArchiveMerge(active);
        s->_expActiveIds = ids;
        s->_expBaseLoaded = YES;
        NSMutableArray *arch = [NSMutableArray array];
        NSDictionary *m = NBArchiveMap();
        for (NSString *k in m) {
            if ([ids containsObject:k]) continue;
            if (!NBS(m[k], @"createTime").length) continue;
            [arch addObject:m[k]];
        }
        s->_expArchived = arch;
        s->_expLoading = NO;
        [s expRebuild];
        [s fetchExpiredPage];
    });
}

- (void)fetchExpiredPage {
    if (_expLoading || _expDone) return;
    _expLoading = YES;
    [self updateFoot];
    if (!_expBaseLoaded) { [self expLoadBase]; return; }
    NSString *sk = SessKey();
    typeof(self) s = self;
    NSInteger pg = _expPage;
    NSDictionary *body = @{@"pageNo": @(pg), @"pageSize": @200};
    [API post:@"integralController/wapreq/myIntegralRecords" body:body done:^(id json, NSError *e) {
        if (![sk isEqualToString:SessKey()]) { s->_expLoading = NO; [s updateFoot]; return; }
        s->_expLoading = NO;
        [s refreshControlEnd];
        if (e || !json || NBI(json, @"code") != 1) {
            if (!s->_all.count) { gFetchErr = 1; [s rebuild]; }
            else NTToast(@"网络没连上，先显示已加载的");
            [s updateFoot];
            return;
        }
        NSDictionary *d = NBV(json, @"data");
        NSArray *recs = NBA(NBV(d, @"list"));
        NSInteger total = NBI(d, @"total");
        s->_expPage = pg + 1;
        if ((NSInteger)recs.count < 200) s->_expDone = YES;
        if (total > 0 && pg * 200 >= total) s->_expDone = YES;
        [s expAbsorb:recs];
        gFetchErr = 0;
        [s expRebuild];
    }];
}

- (NSString *)expTimeOf:(NSDictionary *)it {
    NSString *t = NBS(it, @"createTime");
    if (!t.length) t = NBS(it, @"nbLastTime");
    return t.length ? t : @"";
}

// 积分流水里出现过、但本地没归档过的头条：只能反查出 id/标题/媒体/最后入账时间
- (void)expAbsorb:(NSArray *)recs {
    if (!_expSynth) _expSynth = [NSMutableDictionary dictionary];
    if (!_expActiveIds) _expActiveIds = [NSSet set];
    NSMutableSet *archIds = [NSMutableSet set];
    for (NSDictionary *a in _expArchived) {
        NSString *i2 = NBS(a, @"id");
        if (i2.length) [archIds addObject:i2];
    }
    for (NSDictionary *r in recs) {
        if (![r isKindOfClass:NSDictionary.class]) continue;
        NSString *tid = NBS(r, @"wechatShareTaskId");
        if (!tid.length) continue;
        if ([_expActiveIds containsObject:tid]) continue;
        if ([archIds containsObject:tid]) continue;
        NSMutableDictionary *t = _expSynth[tid];
        if (!t) {
            t = [NSMutableDictionary dictionary];
            t[@"id"] = tid;
            t[@"nbSynth"] = @1;
            t[@"isExpire"] = @1;
            t[@"isType"] = @0;
            NSString *title = NBS(r, @"title");
            if (title.length) t[@"title"] = title;
            NSArray *ex = NBA(NBV(r, @"extraInfo"));
            if (ex.count) {
                NSString *media = [[ex.firstObject description] stringByReplacingOccurrencesOfString:@"媒体平台：" withString:@""];
                if (media.length) { t[@"nbMedia"] = media; t[@"columnName"] = media; }
            }
            _expSynth[tid] = t;
        }
        NSString *ct = NBS(r, @"createTime");
        if (ct.length) {
            NSString *lt = NBS(t, @"nbLastTime");
            if (!lt.length || [ct compare:lt] == NSOrderedDescending) t[@"nbLastTime"] = ct;
            NSString *c0 = NBS(t, @"createTime");
            if (!c0.length || [ct compare:c0] == NSOrderedDescending) {
                t[@"createTime"] = ct;
                t[@"releaseTime"] = ct;
            }
        }
        NSInteger pts = NBI(r, @"integral");
        if (pts) t[@"nbPoints"] = @(NBI(t, @"nbPoints") + pts);
        // 类型不再按「分享」硬编码：按流水里真实做过的动作还原标签
        NSInteger it2 = NBI(r, @"integralType");
        NSInteger src = NBI(r, @"integralSourceType");
        NSInteger bits = NBI(t, @"isType");
        NSString *typeKey = nil;
        if (it2 == 1 || it2 == 16 || it2 == 17) { bits |= 4; typeKey = @"shareStatus"; }
        else if (it2 == 4) { bits |= 1; typeKey = @"commentStatus"; }
        else if (it2 == 9) { bits |= 8; typeKey = @"cincStatus"; }
        else if (it2 == 5) { bits |= 2; typeKey = @"likeStatus"; }
        else if (it2 == 21) { bits |= 16; typeKey = @"lincStatus"; }
        if (it2 == 1 && !(src == 560 || src == 561 || src == 565)) typeKey = nil; // 分享分只认微信/微博/其他渠道
        if (bits) t[@"isType"] = @(bits);
        if (typeKey) t[typeKey] = @1;
    }
}

// 归档（字段完整，可分享/上传截图/看数据）+ 流水反查（只有标题，可分享/看数据）合并成一张表
- (void)expRebuild {
    NSMutableArray *merged = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (NSDictionary *a in _expArchived) {
        NSString *i2 = NBS(a, @"id");
        if (!i2.length || [seen containsObject:i2]) continue;
        [seen addObject:i2];
        [merged addObject:a];
    }
    for (NSDictionary *v in _expSynth.allValues) {
        NSString *i2 = NBS(v, @"id");
        if (!i2.length || [seen containsObject:i2]) continue;
        [seen addObject:i2];
        [merged addObject:v];
    }
    [merged sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [[self expTimeOf:b] compare:[self expTimeOf:a]];
    }];
    [_all setArray:merged];
    [self rebuild];
}

- (void)updateFoot {
    if (![self expiredMode]) {
        if (self.tableView.tableFooterView) self.tableView.tableFooterView = nil;
        return;
    }
    UILabel *l = (UILabel *)self.tableView.tableFooterView;
    if (![l isKindOfClass:UILabel.class] || l.tag != 780) {
        l = [UILabel new];
        l.tag = 780;
        l.textAlignment = NSTextAlignmentCenter;
        l.font = F(13, UIFontWeightRegular);
        l.textColor = CLabel3();
        l.frame = CGRectMake(0, 0, MAX(100, self.tableView.bounds.size.width), 56);
        l.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        self.tableView.tableFooterView = l;
    }
    if (_expLoading) l.text = @"正在加载…";
    else if (_expDone) l.text = _all.count ? [NSString stringWithFormat:@"共 %ld 条历史头条 · 没有更多了", (long)_all.count] : @"";
    else l.text = @"上拉加载更多";
}

- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView {
    _pullActive = YES;
    _pullPeak = 0;
    _pullRetracted = NO;
    [self hidePullPanel];
    if (![self expiredMode]) [self loadTodayStatsIfStale:2.0];
}

- (void)scrollViewDidScroll:(UIScrollView *)sv {
    if (_pullActive) {
        CGFloat top = sv.adjustedContentInset.top;
        CGFloat pull = -(sv.contentOffset.y + top);
        if (pull > 0.5) {
            if (sv.isDragging) {
                if (pull > _pullPeak) _pullPeak = pull;
                // 手指小抖动（12pt 以内）不算回缩；只有明显往上回收才取消本次刷新
                else if (pull < _pullPeak - 12.0) _pullRetracted = YES;
            }
            [self layoutPullPanelForPull:pull];
        } else {
            [self hidePullPanel];
        }
    }
    if (![self expiredMode] || _expLoading || _expDone) return;
    CGFloat bottom = sv.contentOffset.y + sv.bounds.size.height;
    if (bottom > sv.contentSize.height - 260) [self fetchExpiredPage];
}

- (void)scrollViewDidEndDragging:(UIScrollView *)sv willDecelerate:(BOOL)decelerate {
    if (!_pullActive) return;
    _pullActive = NO;
    CGFloat top = sv.adjustedContentInset.top;
    CGFloat pull = -(sv.contentOffset.y + top);
    if (pull < 0) pull = 0;
    CGFloat th = [self pullThreshold];
    // 必须拉到阈值且整次手势没有回缩过，松手才刷新
    BOOL trigger = (_pullPeak >= th && pull >= th - 0.5 && pull >= _pullPeak - 12.0 && !_pullRetracted);
    [self hidePullPanel];
    _pullPeak = 0;
    _pullRetracted = NO;
    if (!trigger) return;
    if (_busy || ([self expiredMode] && _expLoading)) return;
    if (![self expiredMode]) [self loadTodayStats];
    NTToast(@"正在刷新…");
    [self load];
}

- (void)rebuild {
    [_rows removeAllObjects];
    for (NSDictionary *it in _all) {
        if (![self matchKind:it]) continue;
        if (!TagMatch(it, _selTagIds, _selTagNames)) continue;
        [_rows addObject:it];
    }
    [self.tableView reloadData];
    [self updateEmpty];
    [self updateFoot];
    [self updatePullStatsUI];
    NSInteger due = DueSoonCount(_all);
    NSString *badge = due > 0 ? [NSString stringWithFormat:@"%ld", (long)due] : nil;
    self.tabBarItem.badgeValue = badge;
    self.navigationController.tabBarItem.badgeValue = badge;
}

- (void)updateEmpty {
    if (_rows.count) { self.tableView.backgroundView = nil; return; }
    UILabel *l = [UILabel new];
    l.textAlignment = NSTextAlignmentCenter;
    l.numberOfLines = 0;
    l.font = F(14, UIFontWeightRegular);
    l.textColor = CLabel3();
    if (gFetchErr) l.text = @"加载失败\n下拉重试";
    else if (_all.count) l.text = @"没有记录\n换个筛选条件试试";
    else if ([self expiredMode] && _expDone) l.text = @"还没有历史头条\n打开过的头条会自动归档到这里";
    else if ([self expiredMode]) l.text = @"正在翻历史头条…";
    else l.text = @"没有记录";
    CGFloat w = self.tableView.bounds.size.width;
    l.frame = CGRectMake(0, 0, w, 120);
    self.tableView.backgroundView = l;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return _rows.count; }

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    TaskCell *c = [tableView dequeueReusableCellWithIdentifier:@"task"];
    if (!c) c = [[TaskCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"task"];
    NSDictionary *it = _rows[indexPath.row];
    [c config:it index:indexPath.row target:nil action:NULL];
    NSString *cover = NBS(it, @"coverImg");
    if (!cover.length) cover = NBS(it, @"coverImage");
    c.thumb.image = nil;
    if (!cover.length && NBI(it, @"nbSynth") == 1) {
        // 流水反查出来的旧头条没有封面字段，按 id 现取封面
        NSString *tid = NBS(it, @"id");
        c.thumb.accessibilityIdentifier = tid;
        NBEnsureCover(tid, ^(NSString *p) {
            if (!p.length) return;
            if (![c.thumb.accessibilityIdentifier isEqualToString:tid]) return;
            NBLoadImage(p, ^(UIImage *img) {
                if (!img) return;
                if ([c.thumb.accessibilityIdentifier isEqualToString:tid]) c.thumb.image = img;
            });
        });
        return c;
    }
    if (cover.length) {
        NSString *want = [cover copy];
        c.thumb.accessibilityIdentifier = want;
        NBLoadImage(want, ^(UIImage *img) {
            if (!img) return;
            if ([c.thumb.accessibilityIdentifier isEqualToString:want]) c.thumb.image = img;
        });
    }
    return c;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    TaskSheetVC *s = [[TaskSheetVC alloc] initWithTask:_rows[indexPath.row]];
    s.onChange = ^{ [self load]; };
    [self presentViewController:s animated:YES completion:nil];
}

- (void)oneKey {
    if (_sharing) return;
    // 所有文章都参与分享加分（不限 isType，评论/点赞类文章一样能靠分享补分）
    NSMutableArray *pool = [NSMutableArray array];
    for (NSDictionary *it in _rows) {
        if (![it isKindOfClass:NSDictionary.class]) continue;
        if (!NBS(it, @"id").length) continue;
        [pool addObject:it];
    }
    if (!pool.count) { NTToast(@"没有可分享的头条"); return; }
    _sharing = YES;
    self.navigationItem.rightBarButtonItem.enabled = NO;
    __block NSInteger i = 0;
    __block NSInteger ok = 0;
    __block NSInteger partial = 0;
    __block BOOL stop = NO;
    __block void (^step)(void);
    void (^fail)(NSString *) = ^(NSString *msg){
        NBHUDHide();
        self->_sharing = NO;
        self.navigationItem.rightBarButtonItem.enabled = YES;
        NTToast(msg);
    };
    void (^finish)(BOOL cancelled) = ^(BOOL cancelled){
        NBHUDHide();
        self->_sharing = NO;
        self.navigationItem.rightBarButtonItem.enabled = YES;
        NSString *tail = partial > 0 ? [NSString stringWithFormat:@"，%ld 篇没打满（可再点一次补）", (long)partial] : @"";
        if (cancelled) NTToast([NSString stringWithFormat:@"已取消，补满 %ld 篇%@", (long)ok, tail]);
        else NTToast([NSString stringWithFormat:@"已补满 %ld 篇%@", (long)ok, tail]);
        [self load];
    };
    NBHUD2(@"正在静默检测每篇得分状态…", ^{
        if (stop) return;
        stop = YES;
        fail(@"已取消");
    });
    FetchShareStateMap(^(NSDictionary<NSString *, NSSet *> *map) {
        if (stop) return;
        NSMutableArray *need = [NSMutableArray array];
        NSMutableArray *known = [NSMutableArray array];
        for (NSDictionary *it in pool) {
            NSString *sid = NBS(it, @"id");
            NSSet *have = map[sid] ?: [NSSet set];
            if (ShareFull(have)) continue;
            [need addObject:it];
            [known addObject:have];
        }
        if (!need.count) { fail(@"所有头条都已拿满 3 分"); return; }
        NBHUD2([NSString stringWithFormat:@"正在补分 0/%ld", (long)need.count], ^{
            if (stop) return;
            stop = YES;
            finish(YES);
        });
        step = ^{
            if (stop) return;
            if (i >= (NSInteger)need.count) { finish(NO); return; }
            NBHUD2([NSString stringWithFormat:@"正在补分 %ld/%ld", (long)(i + 1), (long)need.count], ^{
                if (stop) return;
                stop = YES;
                finish(YES);
            });
            NSDictionary *it = need[i];
            NSSet *have = known[i];
            i++;
            ScoreShareWithHave(NBS(it, @"id"), have, ^(BOOL full) {
                if (full) ok++; else partial++;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ step(); });
            });
        };
        step();
    });
}

@end

@interface RankCell : UITableViewCell
@property (nonatomic, strong) UILabel *badge;
@property (nonatomic, strong) UILabel *name;
@property (nonatomic, strong) UILabel *score;
@end

@implementation RankCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (!self) return nil;
    _badge = [UILabel new];
    _badge.textAlignment = NSTextAlignmentCenter;
    _badge.font = F(13, UIFontWeightSemibold);
    _badge.layer.cornerRadius = 13;
    _badge.layer.cornerCurve = kCACornerCurveContinuous;
    _badge.layer.masksToBounds = YES;
    [self.contentView addSubview:_badge];

    _name = [UILabel new];
    _name.font = F(16, UIFontWeightRegular);
    _name.textColor = CLabel();
    [self.contentView addSubview:_name];

    _score = [UILabel new];
    _score.font = F(16, UIFontWeightSemibold);
    _score.textAlignment = NSTextAlignmentRight;
    _score.textColor = CLabel();
    [self.contentView addSubview:_score];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.contentView.bounds.size.width;
    CGFloat h = self.contentView.bounds.size.height;
    _badge.frame = CGRectMake(16, (h - 26) / 2, 26, 26);
    _name.frame = CGRectMake(52, 0, w - 52 - 16 - 90, h);
    _score.frame = CGRectMake(w - 16 - 84, 0, 84, h);
}

@end

@interface RankVC : UITableViewController
@end
@interface RecCell : UITableViewCell
@property (nonatomic, strong) UILabel *title;
@property (nonatomic, strong) UILabel *time;
@property (nonatomic, strong) UILabel *amt;
@property (nonatomic, strong) NSMutableArray *chips;
@end

// 流水的类型字典与服务端一致：1 分享 / 4 评论 / 5 点赞 / 16 抖音分享 / 17 快手分享 …
static NSString *RecTypeName(NSInteger t) {
    switch (t) {
        case 1: return @"分享";
        case 2: return @"一审";
        case 3: return @"阅读";
        case 4: return @"评论";
        case 5: return @"点赞";
        case 6: return @"抽奖";
        case 7: return @"抽奖奖励";
        case 8: return @"二审";
        case 9: return @"评论";
        case 10: return @"邀请";
        case 11: return @"被邀请";
        case 12: return @"新用户";
        case 13: return @"审核扣除";
        case 14: return @"审核撤销";
        case 16: return @"抖音分享";
        case 17: return @"快手分享";
        case 18: return @"稿件通过";
        case 19: return @"积分商城";
        case 20: return @"积分过期";
        case 21: return @"在看";
        case 22: return @"平台派发";
        case 23: return @"稿件";
    }
    return @"";
}

// 分享渠道：只对「分享」类流水显示，值和前端字典 560~564 对齐
static NSString *RecShareChannel(NSInteger st) {
    switch (st) {
        case 560: return @"微信";
        case 561: return @"微博";
        case 562: return @"QQ";
        case 563: return @"钉钉";
        case 564: return @"飞书";
    }
    return @"";
}

static NSArray *RecTags(NSDictionary *it) {
    NSMutableArray *a = [NSMutableArray array];
    NSInteger t = NBI(it, @"integralType");
    NSInteger st = NBI(it, @"integralSourceType");
    NSString *tn = RecTypeName(t);
    if (tn.length) {
        // c=0 绿(评论/点赞)、1 蓝(分享)、2 灰(其他)
        NSInteger c = 2;
        if (t == 1 || t == 16 || t == 17) c = 1;
        else if (t == 4 || t == 9 || t == 5 || t == 21) c = 0;
        [a addObject:@{@"t": tn, @"c": @(c)}];
    }
    // 分享到哪个平台，紧跟在「分享」后面
    NSString *ch = RecShareChannel(st);
    if (ch.length && (t == 1 || t == 16 || t == 17))
        [a addObject:@{@"t": [@"分享到" stringByAppendingString:ch], @"c": @1}];
    BOOL hasMedia = NO;
    for (id o in NBA(it[@"extraInfo"])) {
        if (![o isKindOfClass:NSString.class]) continue;
        NSString *x = o;
        NSRange r = [x rangeOfString:@"："];
        if (r.location == NSNotFound) r = [x rangeOfString:@":"];
        NSString *v = x;
        NSInteger c = 2;
        if (r.location != NSNotFound && r.location + 1 < x.length) {
            v = [x substringFromIndex:r.location + 1];
            if ([x hasPrefix:@"媒体平台"]) { c = 1; hasMedia = YES; }
        }
        if ([x hasPrefix:@"专栏名称"]) continue;   // 与标题同文，不重复显示
        if (v.length) [a addObject:@{@"t": v, @"c": @(c)}];
    }
    (void)hasMedia;
    if (st == 812) [a addObject:@{@"t": @"截图无效", @"c": @3}];
    if (st == 813) [a addObject:@{@"t": @"撤回截图无效", @"c": @3}];
    return a;
}

static CGFloat RecRowHeight(NSDictionary *it, CGFloat w) {
    CGFloat maxX = w - 16 - 72;
    CGFloat x = 16;
    NSInteger lines = 1;
    for (NSDictionary *g in RecTags(it)) {
        CGFloat tw = [g[@"t"] sizeWithAttributes:@{NSFontAttributeName: F(11, UIFontWeightMedium)}].width + 18;
        if (tw > maxX - 16) tw = maxX - 16;
        if (x + tw > maxX) { lines++; x = 16; if (lines > 3) break; }
        x += tw + 6;
    }
    return 14 + 20 + 6 + 15 + 8 + (lines * 21 + (lines - 1) * 5) + 14;
}

@implementation RecCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (!self) return nil;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    _title = [UILabel new];
    _title.font = F(15, UIFontWeightRegular);
    _title.textColor = CLabel();
    _title.numberOfLines = 1;
    [self.contentView addSubview:_title];
    _time = [UILabel new];
    _time.font = F(11, UIFontWeightRegular);
    _time.textColor = CLabel3();
    [self.contentView addSubview:_time];
    _amt = [UILabel new];
    _amt.font = F(17, UIFontWeightSemibold);
    _amt.textAlignment = NSTextAlignmentRight;
    [self.contentView addSubview:_amt];
    _chips = [NSMutableArray array];
    return self;
}

- (void)fill:(NSDictionary *)it width:(CGFloat)w {
    for (UILabel *l in _chips) [l removeFromSuperview];
    [_chips removeAllObjects];
    _title.text = NBS(it, @"title");
    _title.frame = CGRectMake(16, 14, w - 32 - 64, 20);
    _time.text = NBS(it, @"createTime");
    _time.frame = CGRectMake(16, 40, w - 32 - 64, 15);
    NSInteger n = NBI(it, @"integral");
    _amt.text = n >= 0 ? [NSString stringWithFormat:@"+%ld", (long)n] : [NSString stringWithFormat:@"%ld", (long)n];
    _amt.textColor = n >= 0 ? CGreen() : CLabel3();
    _amt.frame = CGRectMake(w - 16 - 68, 14, 68, 22);

    CGFloat maxX = w - 16 - 72;
    CGFloat x = 16, y = 61;
    for (NSDictionary *g in RecTags(it)) {
        NSString *txt = g[@"t"];
        NSInteger c = [g[@"c"] integerValue];
        CGFloat tw = [txt sizeWithAttributes:@{NSFontAttributeName: F(11, UIFontWeightMedium)}].width + 18;
        if (tw > maxX - 16) tw = maxX - 16;
        if (x + tw > maxX) { x = 16; y += 26; }
        UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(x, y, tw, 21)];
        l.text = txt;
        l.font = F(11, UIFontWeightMedium);
        l.textAlignment = NSTextAlignmentCenter;
        l.layer.cornerRadius = 6;
        l.layer.cornerCurve = kCACornerCurveContinuous;
        l.layer.masksToBounds = YES;
        l.lineBreakMode = NSLineBreakByTruncatingTail;
        if (c == 1) {
            l.textColor = CBlue();
            l.backgroundColor = CTagBlue();
        } else if (c == 0) {
            l.textColor = CGreen();
            l.backgroundColor = CTagGreen();
        } else if (c == 3) {
            l.textColor = DY(200, 60, 60, 255, 120, 120);
            l.backgroundColor = CTagRed();
        } else {
            l.textColor = CLabel2();
            l.backgroundColor = CTagGray();
        }
        [self.contentView addSubview:l];
        [_chips addObject:l];
        x += tw + 6;
    }
}

@end

@interface RecordsVC : UITableViewController
@end

#pragma mark - 统计页

// 全站人数：只有 taskTimesUserRankList 的 total 能拿到（单次约 22 秒），故后台刷新 + 7 天缓存
static BOOL g_AllUsersBusy = NO;

static NSString *NBGroupNum(NSInteger n) {
    static NSNumberFormatter *fm;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fm = [[NSNumberFormatter alloc] init];
        fm.numberStyle = NSNumberFormatterDecimalStyle;
        fm.usesGroupingSeparator = YES;
        fm.groupingSeparator = @",";
        fm.groupingSize = 3;
    });
    return [fm stringFromNumber:@(n)] ?: [NSString stringWithFormat:@"%ld", (long)n];
}

static NSInteger NBAllUsersCount(void) {
    NSDictionary *c = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"nb.allusers"];
    return NBI(c, @"n");
}

static void NBAllUsersRefresh(void) {
    if (g_AllUsersBusy) return;
    NSDictionary *c = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"nb.allusers"];
    NSTimeInterval t = [[c objectForKey:@"t"] doubleValue];
    if (t > 0 && [[NSDate date] timeIntervalSince1970] - t < 7 * 86400) return;
    g_AllUsersBusy = YES;
    [API post:@"wechatShareTask/wapreq/taskSpreadTopRank" body:@{@"pageNo": @1, @"pageSize": @1} done:^(id json, NSError *e) {
        NSString *tid = nil;
        if (NBI(json, @"code") == 1) {
            NSArray *l = NBD(json[@"data"])[@"list"];
            if ([l isKindOfClass:NSArray.class] && l.count) tid = NBS([l objectAtIndex:0], @"id");
        }
        if (!tid.length) { g_AllUsersBusy = NO; return; }
        [API post:@"wechatShareTask/wapreq/taskTimesUserRankList" body:@{@"taskId": tid, @"descType": @1, @"pageNo": @1, @"pageSize": @1} done:^(id j2, NSError *e2) {
            g_AllUsersBusy = NO;
            if (NBI(j2, @"code") != 1) return;
            NSInteger n = NBI(NBD(j2[@"data"]), @"total");
            if (n <= 0) return;
            [[NSUserDefaults standardUserDefaults] setObject:@{@"n": @(n), @"t": @([[NSDate date] timeIntervalSince1970])} forKey:@"nb.allusers"];
            [[NSNotificationCenter defaultCenter] postNotificationName:@"NBAllUsers" object:nil];
        }];
    }];
}

@interface StatsVC : UITableViewController
@end

@implementation StatsVC {
    NSDictionary *_rank;
    NSDictionary *_mp;
    NSArray *_chans;
    NSArray *_dims;
    NSInteger _total;
    double _pct;
    BOOL _hasRate;
    NSInteger _gen;
    NSString *_uid;
    NSInteger _unToutiao;
    NSInteger _unZhuchang;
    BOOL _hasUn;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"统计";
    self.tableView.backgroundColor = CGroupBG();
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(loadAll) forControlEvents:UIControlEventValueChanged];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(allUsersChanged) name:@"NBAllUsers" object:nil];
    NBAllUsersRefresh();
    _chans = @[];
    _dims = @[];
    id c0 = NBCacheLoad(@"stats");
    if ([c0 isKindOfClass:NSDictionary.class]) {
        _mp = c0[@"mp"];
        _rank = c0[@"rank"];
        _dims = [self dimsFrom:_rank];
    }
    [self loadAll];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self loadAll];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)allUsersChanged {
    _dims = [self dimsFrom:_rank];
    [self.tableView reloadData];
}

// 各维度名次：预设顺序优先，其余 *Rank 兜底
- (NSArray *)dimsFrom:(NSDictionary *)d {
    if (![d isKindOfClass:NSDictionary.class]) return @[];
    static NSDictionary *m;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        m = @{@"integralSumGlobalRank": @"全站排名",
              @"integralSumZhongduiRank": @"中队排名",
              @"integralZhuchang1Rank": @"主场一",
              @"integralZhuchang2Rank": @"主场二",
              @"integralToutiaoRank": @"头条",
              @"integralCommentRank": @"评论",
              @"integralLikeRank": @"点赞",
              @"integralShareRank": @"分享",
              @"integralBereadRank": @"被读"};
    });
    NSArray *order = @[@"integralSumGlobalRank", @"integralSumZhongduiRank",
                       @"integralToutiaoRank", @"integralZhuchang1Rank",
                       @"integralZhuchang2Rank", @"integralCommentRank",
                       @"integralLikeRank", @"integralShareRank", @"integralBereadRank"];
    NSMutableArray *res = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (NSString *k in order) {
        NSInteger n = NBI(d, k);
        if (n <= 0) continue;
        [res addObject:@{@"k": m[k] ?: k, @"n": @(n)}];
        [seen addObject:k];
    }
    for (NSString *k in d) {
        if (![k hasSuffix:@"Rank"] || [seen containsObject:k]) continue;
        NSInteger n = NBI(d, k);
        if (n <= 0) continue;
        NSString *nm = m[k];
        if (!nm.length) {
            nm = [k stringByReplacingOccurrencesOfString:@"integral" withString:@""];
            nm = [nm stringByReplacingOccurrencesOfString:@"Rank" withString:@""];
        }
        [res addObject:@{@"k": nm, @"n": @(n)}];
    }
    [res insertObject:@{@"k": @"全站人数", @"num": @(NBAllUsersCount())} atIndex:0];
    return res;
}

- (void)loadAll {
    NSString *nowId = NBS(UserInfo(), @"userId");
    if (![_uid isEqualToString:nowId]) {
        _uid = [nowId copy];
        _rank = nil;
        _mp = nil;
        _dims = @[];
        _chans = @[];
        _total = 0;
        _pct = 0;
        _hasRate = NO;
        [self.tableView reloadData];
    }
    NSInteger g = ++_gen;
    NSString *sk = SessKey();
    typeof(self) ws = self;
    [API post:@"integralController/wapreq/myIntegralRankInfo" body:@{} done:^(id json, NSError *e) {
        if (g != ws->_gen) return;
        if (![sk isEqualToString:SessKey()]) return;
        if (NBI(json, @"code") == 1) {
            ws->_rank = NBD(json[@"data"]);
            ws->_dims = [ws dimsFrom:ws->_rank];
            NBCacheSave(@"stats", @{@"mp": ws->_mp ?: @{}, @"rank": ws->_rank ?: @{}});
        }
        [ws.tableView reloadData];
    }];
    [API post:@"wechatShareTask/wapreq/myPageStatsData" body:@{} done:^(id json, NSError *e) {
        if (g != ws->_gen) return;
        if (![sk isEqualToString:SessKey()]) return;
        if (NBI(json, @"code") == 1) {
            ws->_mp = NBD(json[@"data"]);
            NBCacheSave(@"stats", @{@"mp": ws->_mp ?: @{}, @"rank": ws->_rank ?: @{}});
        }
        [ws.tableView reloadData];
    }];
    [API post:@"wechatShareTask/wapreq/unfinishedStats" body:@{} done:^(id json, NSError *e) {
        if (g != ws->_gen) return;
        if (NBI(json, @"code") != 1) return;
        NSDictionary *d = NBD(json[@"data"]);
        ws->_unToutiao = NBI(d, @"toutiaoUnfinish");
        ws->_unZhuchang = NBI(d, @"zhuchangUnfinish");
        ws->_hasUn = YES;
        [ws.tableView reloadData];
    }];
    void (^cb)(NSArray *) = ^(NSArray *arr) {
        if (g != ws->_gen) return;
        if (![sk isEqualToString:SessKey()]) return;
        [ws.refreshControl endRefreshing];
        NSArray *chs = @[@4, @1, @2];
        NSMutableArray *res = [NSMutableArray array];
        NSInteger need = 0, fin = 0;
        NSInteger cnt = 0;
        for (NSDictionary *it in arr) if ([it isKindOfClass:NSDictionary.class]) cnt++;
        for (NSNumber *c in chs) {
            NSInteger n = 0, f = 0;
            for (NSDictionary *it in arr) {
                if (![it isKindOfClass:NSDictionary.class]) continue;
                if (!(NBI(it, @"isType") & c.integerValue)) continue;
                n++;
                if (DoneForType(it, c.integerValue)) f++;
            }
            need += n;
            fin += f;
            [res addObject:@{@"name": TypeName(c.integerValue), @"n": @(n), @"f": @(f)}];
        }
        ws->_chans = res;
        ws->_total = cnt;
        ws->_hasRate = need > 0;
        ws->_pct = need > 0 ? (fin * 100.0 / need) : 0;
        [ws.tableView reloadData];
    };
    FetchAllTasks(nil, @"live", nil, nil, ^(NSArray *all, BOOL failed) { if (cb) cb(all); });
}

- (void)traitCollectionDidChange:(UITraitCollection *)prev {
    [super traitCollectionDidChange:prev];
    if (prev && prev.userInterfaceStyle != self.traitCollection.userInterfaceStyle) [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 4; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return 1;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        NSInteger rows = (NSInteger)(_dims.count + 2) / 3;
        return (rows > 0 ? 108 + rows * 46 + 12 : 104) + 8;
    }
    if (indexPath.section == 1) return 266;
    if (indexPath.section == 2) return 338;
    return 64;
}

- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    return section == 3 ? 0 : 12;
}

- (UIView *)cardIn:(UITableViewCell *)c width:(CGFloat)w height:(CGFloat)h bg:(UIColor *)bg {
    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(16, 4, w - 32, h)];
    card.backgroundColor = bg;
    NBCorners(card, 12);
    [c.contentView addSubview:card];
    return card;
}

- (UIView *)hlineIn:(UIView *)card y:(CGFloat)y {
    UIView *l = [[UIView alloc] initWithFrame:CGRectMake(18, y, card.bounds.size.width - 36, 0.5)];
    l.backgroundColor = CSep();
    [card addSubview:l];
    return l;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *c = [tableView dequeueReusableCellWithIdentifier:@"st"];
    if (!c) {
        c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"st"];
        c.selectionStyle = UITableViewCellSelectionStyleNone;
        c.backgroundColor = UIColor.clearColor;
    }
    for (UIView *v in c.contentView.subviews) [v removeFromSuperview];
    CGFloat w = tableView.bounds.size.width;

    // ① 累计积分 + 各维度名次
    if (indexPath.section == 0) {
        CGFloat h = [self tableView:tableView heightForRowAtIndexPath:indexPath] - 8;
        UIView *card = [self cardIn:c width:w height:h bg:UIColor.clearColor];
        NBBlueGradientIn(card);
        CGFloat cw = card.bounds.size.width;
        UIColor *wHi = [UIColor colorWithWhite:1 alpha:0.78];
        UIColor *wLo = [UIColor colorWithWhite:1 alpha:0.6];

        UILabel *cap = [[UILabel alloc] initWithFrame:CGRectMake(18, 14, 200, 16)];
        cap.text = @"累计积分";
        cap.font = F(12, UIFontWeightMedium);
        cap.textColor = wHi;
        [card addSubview:cap];

        UILabel *tip = [[UILabel alloc] initWithFrame:CGRectMake(cw - 128, 14, 110, 16)];
        tip.text = @"积分流水 ›";
        tip.font = F(12, UIFontWeightRegular);
        tip.textColor = wLo;
        tip.textAlignment = NSTextAlignmentRight;
        [card addSubview:tip];

        UILabel *big = [[UILabel alloc] initWithFrame:CGRectMake(16, 32, cw - 32, 58)];
        big.text = _rank ? [NSString stringWithFormat:@"%ld", (long)NBI(_rank, @"integralSum")] : @"—";
        big.font = F(50, UIFontWeightBold);
        big.textColor = UIColor.whiteColor;
        [card addSubview:big];

        NSInteger n = (NSInteger)_dims.count;
        if (n > 0) {
            UIView *sep = [[UIView alloc] initWithFrame:CGRectMake(18, 96, cw - 36, 0.5)];
            sep.backgroundColor = [UIColor colorWithWhite:1 alpha:0.22];
            [card addSubview:sep];

            CGFloat colW = (cw - 36) / 3;
            NSInteger rows = (n + 2) / 3;
            for (NSInteger r = 0; r < rows; r++) {
                NSInteger cnt = MIN(3, n - r * 3);
                CGFloat offset = (3 - cnt) * colW / 2;
                for (NSInteger col = 0; col < cnt; col++) {
                    NSDictionary *d = _dims[r * 3 + col];
                    CGFloat cx = 18 + offset + col * colW;
                    CGFloat cy = 104 + r * 46;
                    UILabel *nm = [[UILabel alloc] initWithFrame:CGRectMake(cx, cy, colW, 13)];
                    nm.text = d[@"k"];
                    nm.font = F(11, UIFontWeightRegular);
                    nm.textColor = wLo;
                    nm.textAlignment = NSTextAlignmentCenter;
                    [card addSubview:nm];

                    UILabel *v = [[UILabel alloc] initWithFrame:CGRectMake(cx, cy + 15, colW, 22)];
                    if (d[@"num"]) {
                        NSInteger cn = [d[@"num"] integerValue];
                        v.text = cn > 0 ? NBGroupNum(cn) : @"—";
                    } else {
                        v.text = [NSString stringWithFormat:@"No.%ld", (long)[d[@"n"] integerValue]];
                    }
                    v.font = F(17, UIFontWeightSemibold);
                    v.textColor = UIColor.whiteColor;
                    v.textAlignment = NSTextAlignmentCenter;
                    [card addSubview:v];
                }
            }
        }
        c.selectionStyle = UITableViewCellSelectionStyleDefault;
        return c;
    }

    // ② 头条完成率 + 未完成头条（合一）
    if (indexPath.section == 1) {
        UIView *card = [self cardIn:c width:w height:258 bg:UIColor.secondarySystemGroupedBackgroundColor];
        CGFloat cw = card.bounds.size.width;

        UILabel *cap = [[UILabel alloc] initWithFrame:CGRectMake(18, 16, cw - 36, 16)];
        cap.text = @"头条完成率";
        cap.font = F(13, UIFontWeightRegular);
        cap.textColor = CLabel2();
        cap.textAlignment = NSTextAlignmentCenter;
        [card addSubview:cap];

        UILabel *big = [[UILabel alloc] initWithFrame:CGRectMake(18, 32, cw - 36, 52)];
        big.text = _hasRate ? [NSString stringWithFormat:@"%.0f%%", _pct] : @"—";
        big.font = F(44, UIFontWeightBold);
        big.textColor = CBlue();
        big.textAlignment = NSTextAlignmentCenter;
        [card addSubview:big];

        CGFloat y = 92;
        for (NSDictionary *d in _chans) {
            UILabel *nm = [[UILabel alloc] initWithFrame:CGRectMake(18, y, 60, 18)];
            nm.text = d[@"name"];
            nm.font = F(13, UIFontWeightRegular);
            nm.textColor = CLabel();
            [card addSubview:nm];

            CGFloat bx = 74;
            CGFloat bw = cw - bx - 112;
            NSInteger n = [d[@"n"] integerValue];
            NSInteger f = [d[@"f"] integerValue];
            CGFloat ratio = n > 0 ? (f * 1.0 / n) : 0;
            UIProgressView *pv = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
            pv.frame = CGRectMake(bx, y + 4, bw, 6);
            pv.progressTintColor = CGreen();
            pv.trackTintColor = CTagGray();
            pv.progress = ratio;
            [card addSubview:pv];

            UILabel *v = [[UILabel alloc] initWithFrame:CGRectMake(cw - 104, y, 88, 18)];
            v.text = [NSString stringWithFormat:@"%ld/%ld · %.0f%%", (long)f, (long)n, ratio * 100];
            v.font = F(11, UIFontWeightRegular);
            v.textColor = CLabel3();
            v.textAlignment = NSTextAlignmentLeft;
            [card addSubview:v];
            y += 26;
        }

        [self hlineIn:card y:176];

        UILabel *unCap = [[UILabel alloc] initWithFrame:CGRectMake(18, 186, cw - 36, 14)];
        unCap.text = @"未完成头条";
        unCap.font = F(11, UIFontWeightRegular);
        unCap.textColor = CLabel3();
        unCap.textAlignment = NSTextAlignmentCenter;
        [card addSubview:unCap];

        NSArray *ks = @[@"头条", @"主场"];
        NSArray *vs = @[@(_unToutiao), @(_unZhuchang)];
        CGFloat bw2 = 92, gap = 28;
        CGFloat startX = (cw - (bw2 * 2 + gap)) / 2;
        for (NSInteger i = 0; i < 2; i++) {
            CGFloat x = startX + i * (bw2 + gap);
            UILabel *k = [[UILabel alloc] initWithFrame:CGRectMake(x, 204, bw2, 14)];
            k.text = ks[i];
            k.font = F(11, UIFontWeightRegular);
            k.textColor = CLabel3();
            k.textAlignment = NSTextAlignmentCenter;
            [card addSubview:k];

            NSInteger n = [vs[i] integerValue];
            UILabel *val = [[UILabel alloc] initWithFrame:CGRectMake(x, 220, bw2, 30)];
            val.text = _hasUn ? [NSString stringWithFormat:@"%ld", (long)n] : @"—";
            val.font = F(26, UIFontWeightBold);
            val.textColor = n > 0 ? COrange() : CLabel();
            val.textAlignment = NSTextAlignmentCenter;
            [card addSubview:val];
        }
        return c;
    }

    // ③ 今日战报 + 累计数据分布（合一）
    if (indexPath.section == 2) {
        UIView *card = [self cardIn:c width:w height:330 bg:UIColor.secondarySystemGroupedBackgroundColor];
        CGFloat cw = card.bounds.size.width;

        UILabel *cap = [[UILabel alloc] initWithFrame:CGRectMake(18, 14, 200, 16)];
        cap.text = @"今日战报";
        cap.font = F(13, UIFontWeightRegular);
        cap.textColor = CLabel2();
        [card addSubview:cap];

        NSArray *names = @[@"评论", @"点赞", @"分享", @"被读"];
        NSArray *tkeys = @[@"personalCommentToday", @"personalLikeToday", @"personalShareToday", @"personalBereadToday"];
        NSArray *skeys = @[@"personalCommentSum", @"personalLikeSum", @"personalShareSum", @"personalBereadSum"];
        CGFloat colW = (cw - 36) / 4.0;
        NSInteger todayTotal = 0;
        for (NSInteger i = 0; i < 4; i++) {
            NSInteger tv = NBI(_mp, tkeys[i]);
            todayTotal += tv;
            CGFloat x = 18 + i * colW;
            UILabel *nm = [[UILabel alloc] initWithFrame:CGRectMake(x, 40, colW, 14)];
            nm.text = names[i];
            nm.font = F(11, UIFontWeightRegular);
            nm.textColor = CLabel3();
            nm.textAlignment = NSTextAlignmentCenter;
            [card addSubview:nm];

            UILabel *v = [[UILabel alloc] initWithFrame:CGRectMake(x, 55, colW, 28)];
            v.text = _mp ? [NSString stringWithFormat:@"%ld", (long)tv] : @"—";
            v.font = F(22, UIFontWeightSemibold);
            v.textColor = tv > 0 ? CBlue() : CLabel();
            v.textAlignment = NSTextAlignmentCenter;
            [card addSubview:v];

            UILabel *sub = [[UILabel alloc] initWithFrame:CGRectMake(x, 84, colW, 13)];
            sub.text = _mp ? [NSString stringWithFormat:@"累计 %ld", (long)NBI(_mp, skeys[i])] : @"";
            sub.font = F(10, UIFontWeightRegular);
            sub.textColor = CLabel3();
            sub.textAlignment = NSTextAlignmentCenter;
            [card addSubview:sub];
        }
        UILabel *foot = [[UILabel alloc] initWithFrame:CGRectMake(18, 104, cw - 36, 13)];
        foot.text = _mp ? [NSString stringWithFormat:@"今日共 %ld 次互动 · 积分 +%ld", (long)todayTotal, (long)todayTotal] : @"数据加载中…";
        foot.font = F(11, UIFontWeightRegular);
        foot.textColor = CLabel3();
        foot.textAlignment = NSTextAlignmentCenter;
        [card addSubview:foot];

        [self hlineIn:card y:130];

        UILabel *cap2 = [[UILabel alloc] initWithFrame:CGRectMake(18, 142, 240, 16)];
        cap2.text = @"累计数据分布";
        cap2.font = F(13, UIFontWeightRegular);
        cap2.textColor = CLabel2();
        [card addSubview:cap2];

        NBBarChart *chart = [[NBBarChart alloc] initWithFrame:CGRectMake(18, 166, cw - 36, 160)];
        chart.backgroundColor = UIColor.clearColor;
        chart.barColor = CBlue();
        if (_mp) {
            chart.items = @[
                @{@"name": @"评论", @"value": @(NBI(_mp, @"personalCommentSum"))},
                @{@"name": @"点赞", @"value": @(NBI(_mp, @"personalLikeSum"))},
                @{@"name": @"分享", @"value": @(NBI(_mp, @"personalShareSum"))},
                @{@"name": @"被读", @"value": @(NBI(_mp, @"personalBereadSum"))}
            ];
        }
        [card addSubview:chart];
        return c;
    }

    NSArray *names = @[@"队内积分排行"];
    NSArray *subs = @[@"查看中队成员积分"];
    UIView *card = [self cardIn:c width:w height:56 bg:UIColor.secondarySystemGroupedBackgroundColor];
    UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(18, 12, card.bounds.size.width - 40, 20)];
    t.text = names[indexPath.row];
    t.font = F(16, UIFontWeightRegular);
    t.textColor = CLabel();
    [card addSubview:t];
    UILabel *s2 = [[UILabel alloc] initWithFrame:CGRectMake(18, 32, card.bounds.size.width - 40, 16)];
    s2.text = subs[indexPath.row];
    s2.font = F(12, UIFontWeightRegular);
    s2.textColor = CLabel3();
    s2.lineBreakMode = NSLineBreakByTruncatingTail;
    [card addSubview:s2];
    UILabel *ar = [[UILabel alloc] initWithFrame:CGRectMake(card.bounds.size.width - 34, 18, 20, 20)];
    ar.text = @"›";
    ar.font = F(22, UIFontWeightRegular);
    ar.textColor = CLabel3();
    [card addSubview:ar];
    c.selectionStyle = UITableViewCellSelectionStyleDefault;
    return c;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        [self.navigationController pushViewController:[RecordsVC new] animated:YES];
        return;
    }
    if (indexPath.section != 3) return;
    [self.navigationController pushViewController:[RankVC new] animated:YES];
}

@end

#pragma mark - 队内积分排行

@implementation RankVC {
    NSMutableArray *_rows;
}

- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"队内积分排行";
    _rows = [NSMutableArray array];
    self.tableView.backgroundColor = CGroupBG();
    self.tableView.rowHeight = 60;
    self.tableView.separatorInset = UIEdgeInsetsMake(0, 52, 0, 0);
    self.tableView.tableFooterView = [UIView new];
    [self load];
}

- (void)load {
    NSString *sk = SessKey();
    typeof(self) s = self;
    [API post:@"integralController/wapreq/userIntegralRankListV2" body:@{@"pageNo": @1, @"pageSize": @50} done:^(id json, NSError *e) {
        if (![sk isEqualToString:SessKey()]) return;
        [s->_rows removeAllObjects];
        if (NBI(json, @"code") == 1) {
            for (NSDictionary *it in NBA(NBV(json[@"data"], @"list"))) if ([it isKindOfClass:NSDictionary.class]) [s->_rows addObject:it];
            for (NSDictionary *it in s->_rows) NBBookLearnFull(NBS(it, @"name"), NBS(it, @"userName"), NBS(it, @"userId"));
        }
        [s.tableView reloadData];
    }];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return _rows.count; }

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    RankCell *c = [tableView dequeueReusableCellWithIdentifier:@"rk"];
    if (!c) c = [[RankCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"rk"];
    NSDictionary *it = _rows[indexPath.row];
    NSInteger rank = indexPath.row + 1;
    BOOL me = [NBS(it, @"userId") isEqualToString:NBS(UserInfo(), @"userId")];
    c.name.text = NBS(it, @"name").length ? NBS(it, @"name") : NBS(it, @"userName");
    c.name.font = F(16, me ? UIFontWeightSemibold : UIFontWeightRegular);
    c.name.textColor = me ? CBlue() : CLabel();
    c.score.text = NBS(it, @"integralSum");
    c.score.textColor = me ? CBlue() : CLabel();
    c.badge.text = [NSString stringWithFormat:@"%ld", (long)rank];
    if (rank == 1) { c.badge.backgroundColor = RGB(255, 214, 102); c.badge.textColor = RGB(120, 82, 0); }
    else if (rank == 2) { c.badge.backgroundColor = RGB(214, 214, 214); c.badge.textColor = RGB(70, 70, 70); }
    else if (rank == 3) { c.badge.backgroundColor = RGB(238, 190, 140); c.badge.textColor = RGB(110, 62, 20); }
    else { c.badge.backgroundColor = UIColor.clearColor; c.badge.textColor = CLabel3(); }
    return c;
}

@end

#pragma mark - 积分流水

@implementation RecordsVC {
    NSMutableArray *_rows;
    NSInteger _page;
    BOOL _end;
    BOOL _busy;
    BOOL _err;
}

- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"积分流水";
    _rows = [NSMutableArray array];
    _page = 1;
    self.tableView.backgroundColor = CGroupBG();
    self.tableView.rowHeight = 104;
    self.tableView.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(reset) forControlEvents:UIControlEventValueChanged];
    [self load];
}

- (void)reset {
    _page = 1;
    _end = NO;
    [_rows removeAllObjects];
    [self load];
}

- (void)load {
    if (_busy || _end) { [self.refreshControl endRefreshing]; return; }
    _busy = YES;
    NSString *sk = SessKey();
    typeof(self) s = self;
    [API post:@"integralController/wapreq/myIntegralRecords" body:@{@"pageNo": @(_page), @"pageSize": @20} done:^(id json, NSError *e) {
        if (![sk isEqualToString:SessKey()]) { s->_busy = NO; return; }
        s->_busy = NO;
        [s.refreshControl endRefreshing];
        if (NBI(json, @"code") != 1) { s->_err = YES; [s.tableView reloadData]; [s updateEmpty]; return; }
        NSArray *list = NBA(NBV(json[@"data"], @"list"));
        for (NSDictionary *it in list) if ([it isKindOfClass:NSDictionary.class]) [s->_rows addObject:it];
        if (list.count < 20) s->_end = YES;
        s->_page++;
        [s.tableView reloadData];
        [s updateEmpty];
    }];
}

- (void)updateEmpty {
    if (_rows.count) { self.tableView.backgroundView = nil; return; }
    UILabel *l = [UILabel new];
    l.textAlignment = NSTextAlignmentCenter;
    l.numberOfLines = 0;
    l.font = F(14, UIFontWeightRegular);
    l.textColor = CLabel3();
    l.text = _err ? @"加载失败\n下拉重试" : @"没有记录";
    l.frame = CGRectMake(0, 0, self.tableView.bounds.size.width, 120);
    self.tableView.backgroundView = l;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return _rows.count; }

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.row >= (NSInteger)_rows.count) return 104;
    CGFloat h = RecRowHeight(_rows[indexPath.row], tableView.bounds.size.width - 32);
    return MAX(90, h);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    RecCell *c = [tableView dequeueReusableCellWithIdentifier:@"rc"];
    if (!c) c = [[RecCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"rc"];
    if (indexPath.row < 0 || indexPath.row >= (NSInteger)_rows.count) return c;
    [c fill:_rows[indexPath.row] width:tableView.bounds.size.width - 32];
    return c;
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.row >= (NSInteger)_rows.count - 3) [self load];
}

@end

#pragma mark - 切换账号

@interface AccountsVC : UITableViewController
@end

@implementation AccountsVC {
    NSMutableArray *_rows;
}

- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"切换账号";
    _rows = AcctList();
    self.tableView.rowHeight = 64;
    self.tableView.separatorInset = UIEdgeInsetsMake(0, 16, 0, 16);
    UILabel *foot = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 44)];
    foot.textAlignment = NSTextAlignmentCenter;
    foot.font = F(12, UIFontWeightRegular);
    foot.textColor = CLabel3();
    foot.tag = 771;
    self.tableView.tableFooterView = foot;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"plus"] style:UIBarButtonItemStylePlain target:self action:@selector(addAccount)];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    AcctRepair();
    [_rows setArray:AcctList()];
    UILabel *foot = (UILabel *)[self.tableView.tableFooterView viewWithTag:771];
    foot.text = [NSString stringWithFormat:@"已保存 %lu 个账号", (unsigned long)_rows.count];
    [self.tableView reloadData];
}

- (NSString *)curId {
    return NBS(UserInfo(), @"userId");
}

- (BOOL)isCurrent:(NSDictionary *)it {
    NSString *cu = [self curId];
    if (cu.length) return [NBS(it, @"userId") isEqualToString:cu];
    NSString *un = AcctUserName(it);
    return un.length && [un isEqualToString:AcctUserName(UserInfo())];
}

- (void)loginFor:(NSDictionary *)it tip:(NSString *)tip {
    NSString *acc = AcctUserName(it);
    if (acc.length) [[NSUserDefaults standardUserDefaults] setObject:acc forKey:@"nb.prefill"];
    NTToast(tip);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ShowLoginSheet(self);
    });
}

- (void)addAccount {
    // 只是加一个新账号：用上浮浮窗，当前登录态保持不动
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"nb.prefill"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    ShowLoginSheet(self);
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return _rows.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *c = [tableView dequeueReusableCellWithIdentifier:@"ac"];
    if (!c) c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"ac"];
    NSDictionary *it = _rows[indexPath.row];
    NSString *nm = NBS(it, @"name");
    if (!nm.length) nm = @"未命名";
    NSString *acc = AcctUserName(it);
    if (!acc.length) acc = NBS(it, @"telephone");
    if (!acc.length) {
        NSString *i2 = NBS(it, @"userId");
        if (i2.length > 6) acc = [@"ID …" stringByAppendingString:[i2 substringFromIndex:i2.length - 6]];
    }
    BOOL cur = [self isCurrent:it];
    c.textLabel.text = nm;
    c.textLabel.font = F(16, UIFontWeightMedium);
    c.textLabel.textColor = cur ? CBlue() : CLabel();
    c.detailTextLabel.text = cur ? [NSString stringWithFormat:@"%@ · 当前", acc] : acc;
    c.detailTextLabel.font = F(12, UIFontWeightRegular);
    c.detailTextLabel.textColor = CLabel3();
    c.accessoryType = cur ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    c.tintColor = CBlue();
    return c;
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (style != UITableViewCellEditingStyleDelete) return;
    NSDictionary *it = _rows[indexPath.row];
    if ([self isCurrent:it]) { NTToast(@"当前账号不能删除"); return; }
    NSString *nm = AcctUserName(it);
    if (!nm.length) nm = NBS(it, @"name");
    AccountsVC *blk = self;
    NBConfirm(@"删除账号", [NSString stringWithFormat:@"将移除「%@」的登录记录和记住的密码，可用账号密码重新登录。", nm.length ? nm : @"该账号"], @"删除", YES, ^{
        NSString *k = NBS(it, @"userId");
        KcDel(AcctUserName(it));
        KcDel(NBS(it, @"username"));
        AcctDrop(k.length ? k : AcctUserName(it));
        NSInteger row = [blk->_rows indexOfObject:it];
        if (row == NSNotFound) return;
        [blk->_rows removeObjectAtIndex:row];
        [blk.tableView deleteRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:row inSection:indexPath.section]] withRowAnimation:UITableViewRowAnimationFade];
    });
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *it = _rows[indexPath.row];
    if ([self isCurrent:it]) { NTToast(@"已经是当前账号"); return; }
    NSString *tk = NBS(it, @"token");
    if (!tk.length) { [self loginFor:it tip:@"该账号需要重新登录"]; return; }
    NSString *un = AcctUserName(it);
    NBHUD(@"正在切换…");
    __weak typeof(self) ws = self;
    [API verify:tk done:^(BOOL ok, NSString *owner) {
        NBHUDHide();
        typeof(self) s = ws;
        if (!s) return;
        NSString *want = NBS(it, @"userId");
        if (!ok) { [s loginFor:it tip:@"登录已过期，请重新登录"]; return; }
        if (owner.length && want.length && ![owner isEqualToString:want]) {
            // token 属主和这条记录不是同一个人：只可能是记录被写坏了，要求重新登录，绝不覆盖别人的 key
            [s loginFor:it tip:@"该账号需重新登录"];
            return;
        }
        NSMutableDictionary *u = [it mutableCopy];
        if (owner.length && !want.length) u[@"userId"] = owner;
        SetSession(u, tk);
        AcctMapIdN(NBS(u, @"userId"), un, NBS(u, @"name"));
        AcctSync(u);
        [[NSUserDefaults standardUserDefaults] synchronize];
        NSString *show = NBS(u, @"name");
        if (!show.length) show = un;
        if (!show.length) show = @"该账号";
        NTToast([NSString stringWithFormat:@"已切换到 %@", show]);
        [[NSNotificationCenter defaultCenter] postNotificationName:@"NBLogin" object:nil];
    }];
}

@end

#pragma mark - 修改密码弹窗

// 服务端规则：至少 8 位，且大写、小写、数字都要有
static BOOL NBPasswordOK(NSString *p) {
    if (p.length < 8) return NO;
    BOOL up = NO, lo = NO, nu = NO;
    for (NSUInteger i = 0; i < p.length; i++) {
        unichar ch = [p characterAtIndex:i];
        if (ch >= 'A' && ch <= 'Z') up = YES;
        else if (ch >= 'a' && ch <= 'z') lo = YES;
        else if (ch >= '0' && ch <= '9') nu = YES;
    }
    return up && lo && nu;
}

static NSString *AcctPhoneFromList(NSString *acct) {
    acct = [acct stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (acct.length == 11) {
        BOOL allDigits = YES;
        for (NSUInteger i = 0; i < acct.length; i++) {
            unichar c = [acct characterAtIndex:i];
            if (c < '0' || c > '9') { allDigits = NO; break; }
        }
        if (allDigits) return acct;
    }
    if (!acct.length) return @"";
    for (NSDictionary *it in AcctList()) {
        if (![it isKindOfClass:NSDictionary.class]) continue;
        NSString *un = NBS(it, @"username");
        NSString *ut = NBS(it, @"userName");
        NSString *tel = NBS(it, @"telephone");
        if ([acct isEqualToString:un] || [acct isEqualToString:ut] || [acct isEqualToString:tel]) {
            NSString *ph = NBS(it, @"telephone");
            if (!ph.length) ph = NBS(it, @"phone");
            if (!ph.length) ph = NBS(it, @"phoneNum");
            if (!ph.length && un.length == 11) ph = un;
            if (ph.length == 11) return ph;
        }
    }
    return @"";
}

static NSString *AcctTokenFromList(NSString *acct) {
    acct = [acct stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (!acct.length) return @"";
    for (NSDictionary *it in AcctList()) {
        if (![it isKindOfClass:NSDictionary.class]) continue;
        NSString *un = NBS(it, @"username");
        NSString *ut = NBS(it, @"userName");
        NSString *tel = NBS(it, @"telephone");
        if ([acct isEqualToString:un] || [acct isEqualToString:ut] || [acct isEqualToString:tel]) {
            NSString *tk = NBS(it, @"token");
            if (tk.length) return tk;
        }
    }
    return @"";
}

@interface PwdSheetVC : UIViewController <UITextFieldDelegate>
@property (nonatomic, copy) void (^onLoginReset)(NSString *acct, NSString *newPwd);
- (instancetype)initWithMode:(NSInteger)mode;
- (instancetype)initWithLoginMode:(NSInteger)mode account:(NSString *)acct;
@end

static void ShowPwdSheet(UIViewController *from, NSInteger mode) {
    if (!from) return;
    PwdSheetVC *s = [[PwdSheetVC alloc] initWithMode:mode];
    [from presentViewController:s animated:YES completion:nil];
}

static void ShowLoginPwdSheet(UIViewController *from, NSInteger mode, NSString *acct, void (^onDone)(NSString *, NSString *)) {
    if (!from) return;
    PwdSheetVC *s = [[PwdSheetVC alloc] initWithLoginMode:mode account:acct];
    s.onLoginReset = onDone;
    [from presentViewController:s animated:YES completion:nil];
}

@implementation PwdSheetVC {
    NSInteger _mode;   // 0 原密码 1 短信验证码 2 强制改密
    BOOL _fromLogin;
    NSString *_loginAcct;
    CGFloat _baseH;
    UITextField *_phoneF, *_oldF, *_newF, *_cfmF, *_codeF;
    UIButton *_sendBtn;
    NSInteger _left;
    NSTimer *_timer;
}

// 面板样式与登录浮窗（LoginSheet）完全一致：系统 sheet + 自定义 detent + 系统抓手 + 24pt 圆角
- (instancetype)initWithMode:(NSInteger)mode {
    self = [super init];
    if (!self) return nil;
    _mode = mode;
    _fromLogin = NO;
    _baseH = (mode == 0 ? 424 : (mode == 1 ? 436 : 336));
    self.modalPresentationStyle = UIModalPresentationPageSheet;
    self.modalTransitionStyle = UIModalTransitionStyleCoverVertical;
    UISheetPresentationController *sc = self.sheetPresentationController;
    if (sc) {
        CGFloat h = _baseH;
        if (@available(iOS 16.0, *)) {
            sc.detents = @[[UISheetPresentationControllerDetent customDetentWithIdentifier:@"nbPwd"
                resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> ctx) { return h; }]];
        } else {
            sc.detents = @[UISheetPresentationControllerDetent.mediumDetent];
        }
        sc.prefersGrabberVisible = YES;
        sc.preferredCornerRadius = 24;
    }
    return self;
}

- (instancetype)initWithLoginMode:(NSInteger)mode account:(NSString *)acct {
    self = [super init];
    if (!self) return nil;
    _mode = mode;
    _fromLogin = YES;
    _loginAcct = [acct copy] ?: @"";
    _baseH = (mode == 2 ? 366 : 496);
    self.modalPresentationStyle = UIModalPresentationPageSheet;
    self.modalTransitionStyle = UIModalTransitionStyleCoverVertical;
    UISheetPresentationController *sc = self.sheetPresentationController;
    if (sc) {
        CGFloat h = _baseH;
        if (@available(iOS 16.0, *)) {
            sc.detents = @[[UISheetPresentationControllerDetent customDetentWithIdentifier:@"nbPwd"
                resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> ctx) { return h; }]];
        } else {
            sc.detents = @[UISheetPresentationControllerDetent.mediumDetent];
        }
        sc.prefersGrabberVisible = YES;
        sc.preferredCornerRadius = 24;
    }
    return self;
}

- (void)dealloc {
    [_timer invalidate];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (UITextField *)fieldAt:(CGFloat)y placeholder:(NSString *)ph rightPad:(CGFloat)rp {
    CGFloat w = self.view.bounds.size.width;
    UIView *box = [[UIView alloc] initWithFrame:CGRectMake(18, y, w - 36, 50)];
    box.backgroundColor = CField();
    box.layer.cornerRadius = 12;
    box.layer.cornerCurve = kCACornerCurveContinuous;
    [self.view addSubview:box];
    UITextField *tf = [[UITextField alloc] initWithFrame:CGRectMake(14, 0, box.bounds.size.width - 14 - rp, 50)];
    tf.placeholder = ph;
    tf.font = F(15, UIFontWeightRegular);
    tf.textColor = CLabel();
    tf.secureTextEntry = YES;
    tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    tf.keyboardType = UIKeyboardTypeASCIICapable;
    tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    tf.autocorrectionType = UITextAutocorrectionTypeNo;
    tf.spellCheckingType = UITextSpellCheckingTypeNo;
    tf.returnKeyType = UIReturnKeyDone;
    tf.delegate = self;
    [box addSubview:tf];
    return tf;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = CPanel();
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(kbChange:) name:UIKeyboardWillChangeFrameNotification object:nil];

    CGFloat w = self.view.bounds.size.width;
    CGFloat pad = 18;
    CGFloat y = 26;

    UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(pad, y, w - pad * 2, 24)];
    t.text = (_fromLogin
             ? (_mode == 1 ? @"通过短信重置密码" : @"强制重置密码")
             : (_mode == 0 ? @"修改密码" : (_mode == 1 ? @"短信验证码改密" : @"强制改密")));
    t.font = F(18, UIFontWeightSemibold);
    t.textColor = CLabel();
    [self.view addSubview:t];
    y += 30;

    NSString *sub = (_fromLogin
                     ? (_mode == 1 ? @"验证码会发送到手机号，验证通过后直接设置新密码"
                                   : (_loginAcct.length ? [NSString stringWithFormat:@"即将重置账号 %@ 的密码", _loginAcct]
                                                        : @"直接设置新密码，无需原密码和验证码"))
                     : (_mode == 0 ? @"修改成功后需要用新密码重新登录"
                                   : (_mode == 1 ? [NSString stringWithFormat:@"验证码将发送到 %@", PhoneShow()]
                                                 : @"不用原密码和验证码，直接设置新密码")));
    UILabel *st = [[UILabel alloc] initWithFrame:CGRectMake(pad, y, w - pad * 2, 18)];
    st.text = sub;
    st.font = F(12, UIFontWeightRegular);
    st.textColor = CLabel2();
    [self.view addSubview:st];
    y += 26;

    if (_mode == 0) {
        _oldF = [self fieldAt:y placeholder:@"原密码" rightPad:14];
        y += 60;
        _newF = [self fieldAt:y placeholder:@"新密码" rightPad:14];
        y += 60;
        _cfmF = [self fieldAt:y placeholder:@"确认新密码" rightPad:14];
        y += 60;
    } else if (_mode == 1) {
        if (_fromLogin) {
            _phoneF = [self fieldAt:y placeholder:@"手机号（接收验证码）" rightPad:14];
            _phoneF.secureTextEntry = NO;
            _phoneF.keyboardType = UIKeyboardTypeNumberPad;
            _phoneF.text = AcctPhoneFromList(_loginAcct);
            y += 60;
        }
        _codeF = [self fieldAt:y placeholder:@"短信验证码" rightPad:110];
        _codeF.secureTextEntry = NO;
        _codeF.keyboardType = UIKeyboardTypeNumberPad;
        _sendBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        _sendBtn.frame = CGRectMake(w - pad - 100, y + 13, 94, 24);
        _sendBtn.titleLabel.font = F(13, UIFontWeightSemibold);
        [_sendBtn setTitle:@"发送验证码" forState:UIControlStateNormal];
        [_sendBtn setTitleColor:CBlue() forState:UIControlStateNormal];
        [_sendBtn addTarget:self action:@selector(sendCode) forControlEvents:UIControlEventTouchUpInside];
        [self.view addSubview:_sendBtn];
        y += 60;
        _newF = [self fieldAt:y placeholder:@"新密码" rightPad:14];
        y += 60;
        _cfmF = [self fieldAt:y placeholder:@"确认新密码" rightPad:14];
        y += 60;
    } else {
        _newF = [self fieldAt:y placeholder:@"新密码" rightPad:14];
        y += 60;
        _cfmF = [self fieldAt:y placeholder:@"确认新密码" rightPad:14];
        y += 60;
    }

    if (_mode == 2) {
        UILabel *wn = [[UILabel alloc] initWithFrame:CGRectMake(pad, y + 2, w - pad * 2, 32)];
        wn.text = _fromLogin
            ? @"无需原密码和短信验证码。仅支持本机登录过的账号；若登录状态已失效，请改用短信验证码重置。"
            : @"此方式不校验原密码和手机号，仅在前两种方式都无法完成时使用；改完请用新密码重新登录。";
        wn.font = F(11, UIFontWeightRegular);
        wn.textColor = COrange();
        wn.numberOfLines = 2;
        [self.view addSubview:wn];
        y += 36;
    } else {
        UILabel *tip = [[UILabel alloc] initWithFrame:CGRectMake(pad, y + 2, w - pad * 2, 16)];
        tip.text = @"8 位以上，需含大写、小写字母和数字";
        tip.font = F(11, UIFontWeightRegular);
        tip.textColor = CLabel3();
        [self.view addSubview:tip];
        y += 22;
    }

    NBGlassButton *ok = [[NBGlassButton alloc] initWithTitle:@"确认修改" primary:YES target:self action:@selector(submit)];
    ok.frame = CGRectMake(pad, y, w - pad * 2, 50);
    ok.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [self.view addSubview:ok];
    y += 56;

    NSString *link = (_mode == 0 ? @"忘记原密码？"
                    : (_mode == 2 && _fromLogin ? @"改用短信验证码重置"
                                                : (_mode == 1 ? @"无法验证？" : nil)));
    SEL linkSel = (_mode == 0 ? @selector(forgot) : (_mode == 2 && _fromLogin ? @selector(cantVerify) : @selector(cantVerify)));
    if (link.length) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        b.frame = CGRectMake(pad, y, w - pad * 2, 40);
        [b setTitle:link forState:UIControlStateNormal];
        b.titleLabel.font = F(13, UIFontWeightRegular);
        [b setTitleColor:CBlue() forState:UIControlStateNormal];
        [b addTarget:self action:linkSel forControlEvents:UIControlEventTouchUpInside];
        [self.view addSubview:b];
    }
}

- (BOOL)textFieldShouldReturn:(UITextField *)tf {
    [tf resignFirstResponder];
    return YES;
}

// 键盘弹起时让系统 sheet 自己长到 large，收起后回到内容高度，不由我们自己挪视图
- (void)kbChange:(NSNotification *)n {
    CGRect r = [n.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGFloat kb = MAX(0, self.view.window.bounds.size.height - r.origin.y);
    UISheetPresentationController *sc = self.sheetPresentationController;
    if (!sc) return;
    CGFloat h = _baseH;
    if (@available(iOS 16.0, *)) {
        NSArray *ds = nil;
        if (kb > 1) {
            ds = @[UISheetPresentationControllerDetent.largeDetent];
        } else {
            ds = @[[UISheetPresentationControllerDetent customDetentWithIdentifier:@"nbPwd"
                resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> ctx) { return h; }]];
        }
        [sc animateChanges:^{
            sc.detents = ds;
        }];
    }
}

- (void)closeWith:(void (^)(void))block {
    [self.view endEditing:YES];
    [self dismissViewControllerAnimated:YES completion:block];
}

- (void)forgot { [self swapTo:1]; }
- (void)cantVerify { [self swapTo:(_mode == 2 ? 1 : 2)]; }

- (void)swapTo:(NSInteger)m {
    UIViewController *p = self.presentingViewController;
    BOOL fl = _fromLogin;
    NSString *acct = _loginAcct;
    void (^cb)(NSString *, NSString *) = self.onLoginReset;
    [self dismissViewControllerAnimated:YES completion:^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (fl) ShowLoginPwdSheet(p, m, acct, cb);
            else ShowPwdSheet(p, m);
        });
    }];
}

- (void)startCountdown {
    _left = 60;
    [_sendBtn setTitle:@"60s" forState:UIControlStateNormal];
    _sendBtn.enabled = NO;
    __weak typeof(self) ws = self;
    [_timer invalidate];
    _timer = [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *tt) {
        PwdSheetVC *s2 = ws;
        if (!s2) { [tt invalidate]; return; }
        s2->_left--;
        if (s2->_left <= 0) {
            [tt invalidate];
            s2->_timer = nil;
            s2->_sendBtn.enabled = YES;
            [s2->_sendBtn setTitle:@"重新发送" forState:UIControlStateNormal];
        } else {
            [s2->_sendBtn setTitle:[NSString stringWithFormat:@"%lds", (long)s2->_left] forState:UIControlStateNormal];
        }
    }];
}

- (void)sendCode {
    if (_left > 0) return;
    NSString *path = @"user/sendVerifyCodeBeforeModifyPwd";
    NSMutableDictionary *body = [NSMutableDictionary dictionary];
    if (_fromLogin) {
        NSString *ph = [_phoneF.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] ?: @"";
        if (ph.length != 11) { NTToast(@"请输入 11 位手机号"); return; }
        path = @"login/sendSmsCode";
        body[@"phoneNum"] = RSAEncrypt(ph);
    }
    _sendBtn.enabled = NO;
    __weak typeof(self) ws = self;
    void (^done)(id, NSError *) = ^(id json, NSError *e) {
        PwdSheetVC *s = ws;
        if (!s) return;
        if (e) {
            s->_sendBtn.enabled = YES;
            NTToast(@"网络异常");
            return;
        }
        if (NBI(json, @"code") != 1) {
            s->_sendBtn.enabled = YES;
            NSString *m = NBS(json, @"message");
            NTToast(m.length ? m : @"发送失败");
            return;
        }
        NTToast(@"验证码已发送");
        [s startCountdown];
    };
    if (_fromLogin) [API postLogin:path body:body done:done];
    else [API post:path body:body done:done];
}

- (void)finishLoginResetServerUser:(NSDictionary *)su phone:(NSString *)phone newPwd:(NSString *)nw {
    NSString *serverAcct = AcctUserName(su);
    NSString *retAcct = _loginAcct.length ? _loginAcct : (serverAcct.length ? serverAcct : phone);
    KcSave(retAcct, nw);
    if (serverAcct.length) KcSave(serverAcct, nw);
    if (phone.length) KcSave(phone, nw);
    NSString *listAcct = phone.length ? AcctPhoneFromList(phone) : @"";
    if (listAcct.length && ![listAcct isEqualToString:retAcct]) KcSave(listAcct, nw);
    void (^cb)(NSString *, NSString *) = self.onLoginReset;
    [self closeWith:^{
        if (cb) cb(retAcct, nw);
    }];
}

- (void)forceTokenUnavailable {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"无法直接重置"
        message:@"当前设备上没有这个账号的有效登录态，请改用短信验证码重置。"
        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"改用短信验证码" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self swapTo:1];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)submit {
    NSString *nw = _newF.text ?: @"";
    NSString *cf = _cfmF.text ?: @"";
    if (!NBPasswordOK(nw)) { NTToast(@"新密码需 8 位以上，且含大写、小写字母和数字"); return; }
    if (![nw isEqualToString:cf]) { NTToast(@"两次输入的新密码不一致"); return; }

    __weak typeof(self) ws = self;

    // —— 登录页忘记密码：短信验证码重置 ——
    if (_fromLogin && _mode == 1) {
        NSString *ph = [_phoneF.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] ?: @"";
        NSString *cd = [_codeF.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] ?: @"";
        if (ph.length != 11) { NTToast(@"请输入 11 位手机号"); return; }
        if (cd.length < 4) { NTToast(@"请输入短信验证码"); return; }
        NBHUD(@"正在验证验证码…");
        [API postLogin:@"login/wapLogin"
                  body:@{ @"encType": @2, @"phoneNum": RSAEncrypt(ph), @"smsCode": cd }
                  done:^(id json, NSError *e) {
            PwdSheetVC *s = ws;
            if (!s) return;
            if (e) { NBHUDHide(); NTToast(@"网络异常"); return; }
            if (NBI(json, @"code") != 1) {
                NBHUDHide();
                NSString *m = NBS(json, @"message");
                NTToast(m.length ? m : @"验证码验证失败");
                return;
            }
            NSDictionary *d = NBD(json[@"data"]);
            NSString *tk = [d isKindOfClass:NSDictionary.class] ? NBS(d, @"token") : @"";
            if (!tk.length) { NBHUDHide(); NTToast(@"验证返回异常，请重试"); return; }
            NBHUD(@"正在重置密码…");
            BOOL oldQ = gQuietAuth;
            gQuietAuth = YES;
            [API post:@"user/modifyPwdOne"
                body:@{ @"encType": @2, @"newPassword": RSAEncrypt(nw) }
               token:tk
                done:^(id j2, NSError *e2) {
                gQuietAuth = oldQ;
                NBHUDHide();
                PwdSheetVC *s2 = ws;
                if (!s2) return;
                if (e2) { NTToast(@"网络异常"); return; }
                if (NBI(j2, @"code") != 1) {
                    NSString *m = NBS(j2, @"message");
                    NTToast(m.length ? m : @"重置失败");
                    return;
                }
                [s2 finishLoginResetServerUser:(tk.length ? d : nil) phone:ph newPwd:nw];
            }];
        }];
        return;
    }

    // —— 登录页忘记密码：强制重置（仅本机登录过的账号） ——
    if (_fromLogin && _mode == 2) {
        NSString *acct = [_loginAcct stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] ?: @"";
        NSString *tk = AcctTokenFromList(acct);
        if (!acct.length) { [self forceTokenUnavailable]; return; }
        if (!tk.length) { [self forceTokenUnavailable]; return; }
        NBHUD(@"正在重置密码…");
        BOOL oldQ = gQuietAuth;
        gQuietAuth = YES;
        [API post:@"user/modifyPwdOne"
            body:@{ @"encType": @2, @"newPassword": RSAEncrypt(nw) }
           token:tk
            done:^(id json, NSError *e) {
            gQuietAuth = oldQ;
            NBHUDHide();
            PwdSheetVC *s = ws;
            if (!s) return;
            if (e) { NTToast(@"网络异常"); return; }
            NSInteger code = NBI(json, @"code");
            if (code == -2) { [s forceTokenUnavailable]; return; }
            if (code != 1) {
                NSString *m = NBS(json, @"message");
                NTToast(m.length ? m : @"重置失败");
                return;
            }
            [s finishLoginResetServerUser:nil phone:AcctPhoneFromList(acct) newPwd:nw];
        }];
        return;
    }

    NSString *path = nil;
    NSMutableDictionary *body = [NSMutableDictionary dictionary];
    if (_mode == 0) {
        NSString *o = _oldF.text ?: @"";
        if (!o.length) { NTToast(@"请输入原密码"); return; }
        if ([o isEqualToString:nw]) { NTToast(@"新密码不能与原密码相同"); return; }
        path = @"user/modifyPwdTwo";
        body[@"oldPassword"] = RSAEncrypt(o);
        body[@"newPassword"] = RSAEncrypt(nw);
    } else if (_mode == 1) {
        NSString *cd = _codeF.text ?: @"";
        if (cd.length < 4) { NTToast(@"请输入短信验证码"); return; }
        path = @"user/modifyPwdWithVerifyCode";
        body[@"smsCode"] = cd;
        body[@"newPassword"] = RSAEncrypt(nw);
    } else {
        path = @"user/modifyPwdOne";
        body[@"newPassword"] = RSAEncrypt(nw);
    }
    body[@"encType"] = @2;

    NBHUD(@"正在提交…");
    [API post:path body:body done:^(id json, NSError *e) {
        NBHUDHide();
        PwdSheetVC *s = ws;
        if (!s) return;
        if (e) { NTToast(@"网络异常"); return; }
        if (NBI(json, @"code") != 1) {
            NSString *m = NBS(json, @"message");
            NTToast(m.length ? m : @"修改失败");
            return;
        }
        NSString *acct = NBS(UserInfo(), @"username");
        if (!acct.length) acct = NBS(UserInfo(), @"userName");
        KcSave(acct, nw);
        [s closeWith:^{
            NBConfirm(@"密码已修改", @"请使用新密码重新登录", @"重新登录", NO, ^{
                [[NSNotificationCenter defaultCenter] postNotificationName:@"NBLogout" object:nil];
            });
        }];
    }];
}

@end

// 运行环境判断：LiveContainer 用 dlopen 把 App 装进自己的容器里跑，
// 会注入 LC_HOME_PATH，App 的 bundle 也落在 LC 的 Documents/Applications 下面。
// 这种「假安装」在系统设置里没有自己的页面，点过去只会停在 App 列表。
static BOOL RunningInLiveContainer(void) {
    if (getenv("LC_HOME_PATH")) return YES;
    NSString *p = NSBundle.mainBundle.bundlePath.lowercaseString;
    if ([p containsString:@"/livecontainer/"]) return YES;
    if ([p containsString:@"/documents/applications/"]) return YES;
    return NO;
}

// LC 的宿主包名：LC_HOME_PATH 指向 LC 自己的数据容器根目录，
// 根目录下的 .com.apple.mobile_container_manager.metadata.plist 里有 MCMMetadataIdentifier，
// 就是系统里真正安装的 LC 包名（用户改过包名也照样拿得到）。
static NSString *LiveContainerHostId(void) {
    const char *h = getenv("LC_HOME_PATH");
    if (!h) return nil;
    NSString *root = [NSString stringWithUTF8String:h];
    NSMutableArray *paths = [NSMutableArray array];
    [paths addObject:[root stringByAppendingPathComponent:@".com.apple.mobile_container_manager.metadata.plist"]];
    [paths addObject:[[root stringByDeletingLastPathComponent]
                      stringByAppendingPathComponent:@".com.apple.mobile_container_manager.metadata.plist"]];
    for (NSString *p in paths) {
        NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:p];
        NSString *bid = d[@"MCMMetadataIdentifier"];
        if ([bid isKindOfClass:NSString.class] && bid.length) return bid;
    }
    return nil;
}

// 打开「本 App 的权限页」：真机安装走系统设置的本 App 页；
// LiveContainer 里跑时，相机/相册/通知这些权限其实都记在 LC 这个宿主 App 名下，
// 所以要走 App-Prefs 深链直接进「设置 → App 列表 → LiveContainer」那一页。
static void OpenPermissionSettings(void) {
    if (RunningInLiveContainer()) {
        NSInteger major = NSProcessInfo.processInfo.operatingSystemVersion.majorVersion;
        // iOS 18 起 App-prefs 直达别的 App 设置页被系统关掉了，硬试也只会落到 App 列表，
        // 所以直接走「打开设置 + 名称进剪贴板」，粘到设置搜索框一步就到
        if (major >= 18) {
            NSURL *u = [NSURL URLWithString:UIApplicationOpenSettingsURLString];
            if (u) [UIApplication.sharedApplication openURL:u options:@{} completionHandler:nil];
            [UIPasteboard generalPasteboard].string = @"LiveContainer";
            NTToast(@"系统不让直达，已复制 LC 名称，粘贴到设置搜索框");
            return;
        }
        NSMutableArray *urls = [NSMutableArray array];
        NSString *host = LiveContainerHostId();
        if (host.length) {
            [urls addObject:[@"App-Prefs:root=" stringByAppendingString:host]];
            [urls addObject:[@"prefs:root=" stringByAppendingString:host]];
        }
        for (NSString *bid in @[@"com.kdt.livecontainer", @"com.kdt.livecontainer.dev", @"com.kdtLiveContainerSwiftUI"]) {
            if (host.length && [host isEqualToString:bid]) continue;
            [urls addObject:[@"App-Prefs:root=" stringByAppendingString:bid]];
        }
        __block NSInteger i = 0;
        __block void (^tryNext)(void);
        tryNext = ^{
            if (i >= urls.count) {
                NSURL *u = [NSURL URLWithString:UIApplicationOpenSettingsURLString];
                if (u) [UIApplication.sharedApplication openURL:u options:@{} completionHandler:nil];
                [UIPasteboard generalPasteboard].string = @"LiveContainer";
                NTToast(@"已打开设置，搜索框粘 LiveContainer 即可");
                return;
            }
            NSURL *u = [NSURL URLWithString:urls[i++]];
            if (!u) { tryNext(); return; }
            [UIApplication.sharedApplication openURL:u options:@{}
                                   completionHandler:^(BOOL ok) {
                if (ok) dispatch_async(dispatch_get_main_queue(), ^{
                    NTToast(@"已跳到 LiveContainer 的权限页");
                });
                else tryNext();
            }];
        };
        tryNext();
        return;
    }
    NSURL *u = [NSURL URLWithString:UIApplicationOpenSettingsURLString];
    if (u && [UIApplication.sharedApplication canOpenURL:u])
        [UIApplication.sharedApplication openURL:u options:@{} completionHandler:nil];
    else
        NTToast(@"请到系统设置中修改权限");
}

#pragma mark - 权限自检（浮窗列表）

// 状态码统一成 0 未请求 / 1 已拒绝 / 2 已允许 / 3 受限或部分
@interface PermSheetVC : UIViewController <UITableViewDataSource, UITableViewDelegate>
@end

@implementation PermSheetVC {
    NSArray<NSString *> *_names;
    NSArray<NSString *> *_icons;
    NSArray<NSString *> *_descs;
    NSMutableArray<NSNumber *> *_st;
    UITableView *_table;
    NBGlassButton *_setBtn;
    UILabel *_note;
}

- (instancetype)init {
    self = [super init];
    if (!self) return nil;
    _names = @[@"通知", @"相册", @"面容 ID"];
    _icons = @[@"bell.fill", @"photo.on.rectangle", @"faceid"];
    _descs = @[@"到期提醒与更新通知", @"选择并上传任务图片", @"解锁与快捷登录验证"];
    _st = [NSMutableArray arrayWithArray:@[@(-1), @(-1), @(-1)]];
    self.title = @"APP 权限管理";
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = CGroupBG();
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                                                            target:self action:@selector(close)];

    _table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    _table.dataSource = self;
    _table.delegate = self;
    _table.rowHeight = 56;
    _table.backgroundColor = CGroupBG();
    _table.showsVerticalScrollIndicator = NO;
    _table.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:_table];

    _setBtn = [[NBGlassButton alloc] initWithTitle:@"打开系统权限设置" primary:YES target:self action:@selector(openSettings)];
    [self.view addSubview:_setBtn];

    _note = [UILabel new];
    _note.font = F(12, UIFontWeightRegular);
    _note.textColor = CLabel3();
    _note.textAlignment = NSTextAlignmentCenter;
    _note.numberOfLines = 2;
    _note.text = RunningInLiveContainer()
        ? @"点按后会复制「LiveContainer」，粘贴到设置搜索框即可进入权限页"
        : @"点按后跳到本 App 的系统设置页";
    [self.view addSubview:_note];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refresh)
                                                 name:UIApplicationDidBecomeActiveNotification object:nil];
    [self refresh];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = self.view.bounds.size.width;
    CGFloat h = self.view.bounds.size.height;
    CGFloat safe = self.view.safeAreaInsets.bottom + 16;
    CGFloat noteH = 32, btnH = 56, gap = 10, pad = 18;
    _note.frame = CGRectMake(pad, h - safe - noteH, w - pad * 2, noteH);
    _setBtn.frame = CGRectMake(pad, h - safe - noteH - gap - btnH, w - pad * 2, btnH);
    _table.frame = CGRectMake(0, 0, w, h - safe - noteH - gap - btnH - 8);
}

- (void)close { [self dismissViewControllerAnimated:YES completion:nil]; }

- (void)openSettings { OpenPermissionSettings(); }

- (void)refresh {
    [[UNUserNotificationCenter currentNotificationCenter] getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *s) {
        NSInteger code = 0;
        if (s.authorizationStatus == UNAuthorizationStatusAuthorized ||
            s.authorizationStatus == UNAuthorizationStatusProvisional ||
            s.authorizationStatus == UNAuthorizationStatusEphemeral) code = 2;
        else if (s.authorizationStatus == UNAuthorizationStatusDenied) code = 1;
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_st[0] = @(code);
            [self->_table reloadData];
        });
    }];

    PHAuthorizationStatus ps = [PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelReadWrite];
    if (ps == PHAuthorizationStatusAuthorized) _st[1] = @2;
    else if (ps == PHAuthorizationStatusLimited) _st[1] = @3;
    else if (ps == PHAuthorizationStatusDenied || ps == PHAuthorizationStatusRestricted) _st[1] = @1;
    else _st[1] = @0;

    LAContext *ctx = [LAContext new];
    NSError *err = nil;
    _st[2] = @([ctx canEvaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics error:&err] ? 2 : 0);

    [_table reloadData];
}

- (NSString *)textFor:(NSInteger)code row:(NSInteger)row {
    if (code < 0) return @"检查中";
    if (row == 0 && RunningInLiveContainer() && code != 2) return @"由 LC 管理";
    if (code == 2) return (row == 2 ? @"可验证" : @"已允许");
    if (code == 3) return @"部分照片";
    if (code == 1) return @"已拒绝";
    return (row == 2 ? @"未设置" : @"未请求");
}

- (UIColor *)colorFor:(NSInteger)code {
    if (code == 2) return CLabel2();
    if (code == 1) return DY(210,45,45, 255,105,105);
    return CLabel3();
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 1; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return _names.count; }

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return RunningInLiveContainer()
        ? @"当前在 LiveContainer 内运行，这些权限记在 LiveContainer 名下；相机/相册等就地申请，通知要去 LC 的通知设置里开。"
        : @"点一下未授权的项即可申请；已拒绝的需要到系统设置里手动打开。";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *c = [tableView dequeueReusableCellWithIdentifier:@"p"];
    if (!c) c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"p"];
    NSInteger code = _st[indexPath.row].integerValue;
    c.textLabel.text = _names[indexPath.row];
    c.textLabel.font = F(16, UIFontWeightRegular);
    c.textLabel.textColor = CLabel();
    c.detailTextLabel.text = _descs[indexPath.row];
    c.detailTextLabel.font = F(12, UIFontWeightRegular);
    c.detailTextLabel.textColor = CLabel3();
    c.imageView.image = [UIImage systemImageNamed:_icons[indexPath.row]];
    c.imageView.tintColor = CPurple();
    UILabel *v = (UILabel *)[c.contentView viewWithTag:7802];
    if (!v) {
        v = [UILabel new];
        v.tag = 7802;
        v.font = F(15, UIFontWeightRegular);
        v.textAlignment = NSTextAlignmentRight;
        [c.contentView addSubview:v];
    }
    v.text = [self textFor:code row:indexPath.row];
    v.textColor = [self colorFor:code];
    [v sizeToFit];
    CGFloat w = c.contentView.bounds.size.width;
    v.frame = CGRectMake(w - v.bounds.size.width - 20, (56 - v.bounds.size.height) / 2, v.bounds.size.width, v.bounds.size.height);
    v.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    c.accessoryType = UITableViewCellAccessoryNone;
    c.selectionStyle = UITableViewCellSelectionStyleDefault;
    return c;
}

- (void)toSettings {
    NBConfirm(@"需要到设置里打开", @"系统只会询问一次，再次开启需要手动进入设置。", @"去设置", NO, ^{ OpenPermissionSettings(); });
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSInteger row = indexPath.row;
    NSInteger code = _st[row].integerValue;

    if (code == 2) { NTToast(@"该项已授权"); return; }
    if (code == 1) { [self toSettings]; return; }

    if (row == 0 && RunningInLiveContainer()) {
        NBConfirm(@"通知由 LiveContainer 管理",
                  @"通知授权记在宿主 LC 名下，App 自己既查不到也申请不到。到 LiveContainer 的通知设置里打开即可。",
                  @"去设置", NO, ^{ OpenPermissionSettings(); });
        return;
    }
    if (row == 0) {
        [[UNUserNotificationCenter currentNotificationCenter]
         requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge)
         completionHandler:^(BOOL ok, NSError *e) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self refresh];
                NTToast(ok ? @"通知已开启" : @"未获得通知权限");
            });
        }];
        return;
    }
    if (row == 1) {
        if (code == 3) { [self toSettings]; return; }
        [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelReadWrite handler:^(PHAuthorizationStatus s) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self refresh];
                NTToast(s == PHAuthorizationStatusAuthorized || s == PHAuthorizationStatusLimited ? @"相册已授权" : @"未获得相册权限");
            });
        }];
        return;
    }
    LAContext *ctx = [LAContext new];
    NSError *err = nil;
    if (![ctx canEvaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics error:&err]) {
        NTToast(@"设备未设置面容 ID 或密码");
        return;
    }
    [ctx evaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics localizedReason:@"验证面容 ID 是否可用" reply:^(BOOL ok, NSError *e) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self refresh];
            NTToast(ok ? @"验证通过" : @"验证未通过");
        });
    }];
}

@end

static void ShowPermSheet(UIViewController *from) {
    if (!from) return;
    PermSheetVC *vc = [PermSheetVC new];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    nav.modalTransitionStyle = UIModalTransitionStyleCoverVertical;
    UISheetPresentationController *sc = nav.sheetPresentationController;
    if (sc) {
        if (@available(iOS 16.0, *)) {
            sc.detents = @[[UISheetPresentationControllerDetent customDetentWithIdentifier:@"nbPerm"
                resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> ctx) { return 560; }]];
        } else {
            sc.detents = @[UISheetPresentationControllerDetent.mediumDetent];
        }
        sc.prefersGrabberVisible = YES;
        sc.preferredCornerRadius = 24;
        sc.prefersScrollingExpandsWhenScrolledToEdge = NO;
    }
    [from presentViewController:nav animated:YES completion:nil];
}

@interface SettingsVC : UITableViewController
@end

@implementation SettingsVC {
    NSInteger _notifySt;   // -1 未知 / 0 未决定 / 1 已拒绝 / 2 已允许 / 3 受限
}

- (instancetype)init {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    _notifySt = -1;
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"设置";
    self.tableView.backgroundColor = CGroupBG();
    self.tableView.rowHeight = 52;
    self.tableView.tableFooterView = [UIView new];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(verUpdated) name:NBAppVerChanged object:nil];
    NBAppVerRefresh(nil);
}

- (void)verUpdated { [self.tableView reloadData]; }

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshNotifyStatus];
    [self.tableView reloadData];
}

- (void)refreshNotifyStatus {
    __weak typeof(self) ws = self;
    NBGetNotifyStatus(^(NSInteger st) {
        SettingsVC *s = ws;
        if (!s) return;
        if (s->_notifySt == st) return;
        s->_notifySt = st;
        [s.tableView reloadSections:[NSIndexSet indexSetWithIndex:1] withRowAnimation:UITableViewRowAnimationNone];
    });
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 7; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 3;
    if (section == 1) return 2;
    if (section == 2) return 2;
    if (section == 3) return 4;
    if (section == 4) return 5;
    return 1;
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return section == 0 ? 8 : 28;
}

- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    return 0.01;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 1) return 64;
    if (indexPath.section == 4 && indexPath.row == 4) return 64;
    return 52;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *u = UserInfo();
    UITableViewCell *c = [tableView dequeueReusableCellWithIdentifier:@"s"];
    if (!c) c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"s"];
    c.textLabel.font = F(16, UIFontWeightRegular);
    c.textLabel.textColor = CLabel();
    c.detailTextLabel.font = F(15, UIFontWeightRegular);
    c.detailTextLabel.textColor = CLabel2();
    c.accessoryType = UITableViewCellAccessoryNone;
    c.selectionStyle = UITableViewCellSelectionStyleDefault;
    c.detailTextLabel.text = @"";
    UIButton *oldMb = (UIButton *)[c.contentView viewWithTag:7701];
    if (oldMb) oldMb.hidden = YES;

    if (indexPath.section == 1) return [self remindCell:indexPath tableView:tableView];

    NSString *t = @"", *v = @"";
    BOOL arrow = YES;

    if (indexPath.section == 0) {
        if (indexPath.row == 0) {
            t = @"昵称";
            v = NBS(u, @"name"); if (!v.length) v = @"未设置";
        } else if (indexPath.row == 1) {
            t = @"手机号";
            v = PhoneShow();
        } else {
            t = @"登录密码";
            v = @"••••••";
        }
    } else if (indexPath.section == 2) {
        if (indexPath.row == 0) {
            t = @"色彩模式";
            v = AppearanceName(AppearanceMode());
        } else {
            t = @"解锁设置";
            v = LockOn() ? @"面容 ID" : @"未启用";
        }
    } else if (indexPath.section == 3) {
        NSArray *k = @[@"用户协议", @"隐私政策", @"已收集个人信息清单", @"与第三方共享个人信息清单"];
        t = k[indexPath.row];
    } else if (indexPath.section == 4) {
        if (indexPath.row == 0) {
            t = @"更新源";
            v = NBSourceHost();
        } else if (indexPath.row == 1) {
            t = @"助手版本";
            v = [NSString stringWithFormat:@"v%@", kAppVersion];
        } else if (indexPath.row == 2) {
            t = @"记事本版本";
            v = @"";
        } else if (indexPath.row == 3) {
            t = @"APP权限管理";
            v = RunningInLiveContainer() ? @"LiveContainer" : @"独立安装";
        } else {
            t = @"清除缓存";
        }
    } else if (indexPath.section == 5) {
        t = @"切换账号";
    } else {
        t = @"退出登录"; arrow = NO;
    }

    if (indexPath.section == 4 && indexPath.row == 4) {
        UITableViewCell *sc = [tableView dequeueReusableCellWithIdentifier:@"sc"];
        if (!sc) sc = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"sc"];
        sc.textLabel.font = F(16, UIFontWeightRegular);
        sc.textLabel.textColor = CLabel();
        sc.textLabel.text = @"清除缓存";
        sc.detailTextLabel.font = F(12, UIFontWeightRegular);
        sc.detailTextLabel.textColor = CLabel3();
        sc.detailTextLabel.text = @"包括：图片、数据等";
        sc.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        sc.selectionStyle = UITableViewCellSelectionStyleDefault;
        return sc;
    }

    c.textLabel.text = t;
    c.detailTextLabel.text = v;
    c.accessoryType = arrow ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;

    if (indexPath.section == 2 && indexPath.row == 0) {
        UIButton *mb = (UIButton *)[c.contentView viewWithTag:7701];
        if (![mb isKindOfClass:UIButton.class]) {
            mb = [UIButton buttonWithType:UIButtonTypeSystem];
            mb.tag = 7701;
            mb.backgroundColor = UIColor.clearColor;
            [c.contentView addSubview:mb];
        }
        mb.frame = c.contentView.bounds;
        mb.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        mb.hidden = NO;
        mb.showsMenuAsPrimaryAction = YES;
        mb.menu = [self appearanceMenu];
        return c;
    }

    if (indexPath.section == 6) {
        UITableViewCell *lc = [tableView dequeueReusableCellWithIdentifier:@"lo"];
        if (!lc) lc = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"lo"];
        lc.textLabel.text = @"退出登录";
        lc.textLabel.font = F(16, UIFontWeightRegular);
        lc.textLabel.textColor = DY(210,45,45, 255,105,105);
        lc.textLabel.textAlignment = NSTextAlignmentCenter;
        lc.accessoryType = UITableViewCellAccessoryNone;
        lc.selectionStyle = UITableViewCellSelectionStyleDefault;
        return lc;
    }
    c.textLabel.textAlignment = NSTextAlignmentLeft;
    return c;
}

- (UITableViewCell *)remindCell:(NSIndexPath *)ip tableView:(UITableView *)tv {
    BOOL due = ip.row == 0;
    NSString *rid = due ? @"srem" : @"snewrem";
    UITableViewCell *rc = [tv dequeueReusableCellWithIdentifier:rid];
    if (!rc) rc = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:rid];
    rc.textLabel.text = due ? @"到期提醒" : @"新头条提醒";
    rc.textLabel.font = F(16, UIFontWeightRegular);
    rc.textLabel.textColor = CLabel();
    BOOL ok = (_notifySt == 2 || _notifySt == 3);
    if (_notifySt == 4) {
        rc.detailTextLabel.text = @"由 LiveContainer 管理 · 点此设置";
        rc.detailTextLabel.textColor = CLabel3();
        rc.selectionStyle = UITableViewCellSelectionStyleDefault;
    } else if (ok) {
        rc.detailTextLabel.text = due ? @"头条截止前 1 小时通知我" : @"打开 App 或后台刷新时发现新头条就提醒";
        rc.detailTextLabel.textColor = CLabel3();
        rc.selectionStyle = UITableViewCellSelectionStyleNone;
    } else {
        rc.detailTextLabel.text = (_notifySt < 0) ? @"正在检查系统通知权限…"
                                 : (_notifySt == 0 ? @"系统通知未授权 · 点此开启" : @"系统通知已关闭 · 点此去设置开启");
        rc.detailTextLabel.textColor = COrange();
        rc.selectionStyle = UITableViewCellSelectionStyleDefault;
    }
    rc.detailTextLabel.font = F(12, UIFontWeightRegular);
    rc.accessoryType = UITableViewCellAccessoryNone;
    NSInteger tag = due ? 720 : 721;
    UISwitch *sw = (UISwitch *)[rc.accessoryView viewWithTag:tag];
    if (![sw isKindOfClass:UISwitch.class]) {
        sw = [UISwitch new];
        sw.tag = tag;
        SEL act = due ? @selector(remindToggle:) : @selector(newTaskToggle:);
        [sw addTarget:self action:act forControlEvents:UIControlEventValueChanged];
        rc.accessoryView = sw;
    }
    sw.on = due ? RemindOn() : NewTaskRemindOn();
    return rc;
}

- (void)remindToggle:(UISwitch *)sw {
    SetRemindOn(sw.isOn);
    if (sw.isOn) {
        NTToast(@"已开启：截止前 1 小时提醒");
        id cached = NBCacheLoad(@"tasks");
        if ([cached isKindOfClass:NSArray.class]) NBReminderSync(cached);
        if (_notifySt == 4 || RunningInLiveContainer()) {
            [self refreshNotifyStatus];
            return;
        }
        UNUserNotificationCenter *c = [UNUserNotificationCenter currentNotificationCenter];
        [c requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge)
                         completionHandler:^(BOOL granted, NSError *e) {
            dispatch_async(dispatch_get_main_queue(), ^{
                __weak typeof(self) ws = self;
                NBGetNotifyStatus(^(NSInteger st) {
                    SettingsVC *s = ws;
                    if (!s) return;
                    s->_notifySt = st;
                    [s.tableView reloadSections:[NSIndexSet indexSetWithIndex:1] withRowAnimation:UITableViewRowAnimationNone];
                });
                if (!granted) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        NBShowNotifyDeniedGuide(nil, nil);
                    });
                }
            });
        }];
    } else {
        NTToast(@"已关闭到期提醒");
        [self refreshNotifyStatus];
    }
}

- (void)newTaskToggle:(UISwitch *)sw {
    SetNewTaskRemindOn(sw.isOn);
    NBScheduleBGRefresh();
    if (sw.isOn) {
        NTToast(@"已开启：新头条发布提醒");
        if (_notifySt == 4 || RunningInLiveContainer()) {
            [self refreshNotifyStatus];
            return;
        }
        UNUserNotificationCenter *c = [UNUserNotificationCenter currentNotificationCenter];
        [c requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge)
                         completionHandler:^(BOOL granted, NSError *e) {
            dispatch_async(dispatch_get_main_queue(), ^{
                __weak typeof(self) ws = self;
                NBGetNotifyStatus(^(NSInteger st) {
                    SettingsVC *s = ws;
                    if (!s) return;
                    s->_notifySt = st;
                    [s.tableView reloadSections:[NSIndexSet indexSetWithIndex:1] withRowAnimation:UITableViewRowAnimationNone];
                });
                if (!granted) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        NBShowNotifyDeniedGuide(nil, nil);
                    });
                }
            });
        }];
    } else {
        NTToast(@"已关闭新头条提醒");
        [self refreshNotifyStatus];
    }
}

- (UIMenu *)appearanceMenu {
    NSArray *names = @[@"跟随系统", @"浅色", @"深色"];
    NSInteger cur = AppearanceMode();
    NSMutableArray *acts = [NSMutableArray array];
    for (NSInteger i = 0; i < 3; i++) {
        UIAction *a = [UIAction actionWithTitle:names[i] image:nil identifier:nil handler:^(UIAction *act) {
            SetAppearanceMode(i);
            [self.tableView reloadData];
        }];
        if (i == cur) a.state = UIMenuElementStateOn;
        [acts addObject:a];
    }
    return [UIMenu menuWithTitle:@"色彩模式" children:acts];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSString *host = kHost;

    if (indexPath.section == 0) {
        if (indexPath.row == 0) { [self openNickPanel]; return; }
        if (indexPath.row == 1) { [self openPhonePanel]; return; }
        [self openPwdPanel];
        return;
    }

    if (indexPath.section == 1) {
        if (_notifySt != 2 && _notifySt != 3) OpenPermissionSettings();
        return;
    }

    if (indexPath.section == 2) {
        if (indexPath.row == 1) [self toggleLock];
        return;
    }

    if (indexPath.section == 3) {
        NSDictionary *u = UserInfo();
        if (indexPath.row == 0) {
            [self.navigationController pushViewController:[[WebDocVC alloc] initWithTitle:@"用户协议" url:[host stringByAppendingString:@"/jsb-files/app/wxb-user-protocol.html"]] animated:YES];
        } else if (indexPath.row == 1) {
            [self.navigationController pushViewController:[[WebDocVC alloc] initWithTitle:@"隐私政策" url:[host stringByAppendingString:@"/jsb-files/app/wxb-secret.html"]] animated:YES];
        } else if (indexPath.row == 2) {
            NSString *un = NBS(u, @"userName");
            NSString *nm = NBS(u, @"name");
            NSString *ph = NBS(u, @"telephone");
            NSString *url = [NSString stringWithFormat:@"%@/jsb-files/app/wxb-grxx.html?username=%@&telephone=%@&name=%@&unitName=&regionName=",
                             host, un ?: @"", ph ?: @"", nm ?: @""];
            [self.navigationController pushViewController:[[WebDocVC alloc] initWithTitle:@"已收集个人信息清单" url:url] animated:YES];
        } else {
            [self.navigationController pushViewController:[[WebDocVC alloc] initWithTitle:@"与第三方共享个人信息清单" url:[host stringByAppendingString:@"/jsb-files/app/wxb-sdk.html"]] animated:YES];
        }
        return;
    }

    if (indexPath.section == 4) {
        if (indexPath.row == 0) {
            [self editSource];
        } else if (indexPath.row == 1) {
            [self runUpdateCheck:NBSourceURL()];
        } else if (indexPath.row == 2) {
            [self openMainPanel];
        } else if (indexPath.row == 3) {
            ShowPermSheet(self);
        } else {
            [self clearCache];
        }
        return;
    }

    if (indexPath.section == 5) {
        [self.navigationController pushViewController:[AccountsVC new] animated:YES];
        return;
    }

    [self confirmLogout:@"退出登录" msg:@"退出后需要重新输入账号"];
}

- (void)toggleLock {
    if (LockOn()) {
        SetLockOn(NO);
        [self.tableView reloadData];
        NTToast(@"已关闭");
        return;
    }
    LAContext *ctx = [LAContext new];
    NSError *err = nil;
    if (![ctx canEvaluatePolicy:LAPolicyDeviceOwnerAuthentication error:&err]) {
        NTToast(@"设备未设置面容 ID 或密码");
        return;
    }
    [ctx evaluatePolicy:LAPolicyDeviceOwnerAuthentication localizedReason:@"开启解锁保护" reply:^(BOOL ok, NSError *e) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!ok) { NTToast(@"验证未通过"); return; }
            SetLockOn(YES);
            [self.tableView reloadData];
            NTToast(@"已开启");
        });
    }];
}

- (void)fetchSource:(void (^)(NSDictionary *, NSString *))done {
    NBLoadSource(done);
}

- (NSString *)downloadURLIn:(NSDictionary *)src bundle:(NSString *)bid {
    NSArray *apps = src[@"apps"];
    if (![apps isKindOfClass:NSArray.class]) return nil;
    for (id a in apps) {
        if (![a isKindOfClass:NSDictionary.class]) continue;
        if (![NBS(a, @"bundleIdentifier") isEqualToString:bid]) continue;
        NSArray *vs = [(NSDictionary *)a objectForKey:@"versions"];
        if ([vs isKindOfClass:NSArray.class] && vs.count) {
            id v0 = vs.firstObject;
            if ([v0 isKindOfClass:NSDictionary.class]) return NBS(v0, @"downloadURL");
        }
    }
    return nil;
}

- (NSDictionary *)nativeAppInSource:(NSDictionary *)src {
    // 本机 bundle id 在侧载器里可能被改写，所以按「bundle id → .native 后缀 → 名字含助手」三级兜底
    NSArray *apps = src[@"apps"];
    if (![apps isKindOfClass:NSArray.class]) return nil;
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier] ?: @"";
    NSDictionary *suf = nil, *nm = nil;
    for (id a in apps) {
        if (![a isKindOfClass:NSDictionary.class]) continue;
        NSString *b = NBS(a, @"bundleIdentifier");
        if (b.length && bid.length && [b isEqualToString:bid]) return a;
        if (!suf && [b.lowercaseString hasSuffix:@".native"]) suf = a;
        if (!nm && [NBS(a, @"name") containsString:@"助手"]) nm = a;
    }
    return suf ?: nm;
}

- (void)openURLString:(NSString *)s {
    NSURL *u = [NSURL URLWithString:s ?: @""];
    if (!u.scheme.length) { NTToast(@"地址无效"); return; }
    [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
}

- (BOOL)canOpen:(NSString *)u {
    NSURL *x = u.length ? [NSURL URLWithString:u] : nil;
    return x && [[UIApplication sharedApplication] canOpenURL:x];
}
- (NSString *)pctEnc:(NSString *)s {
    NSMutableCharacterSet *set = [NSMutableCharacterSet alphanumericCharacterSet];
    [set addCharactersInString:@":/?&=.-_~%#"];
    return [s stringByAddingPercentEncodingWithAllowedCharacters:set] ?: s;
}
// 把安装包直链交给手机里实际装的侧载工具去装：只装一个就直接调起，装了多个才让人挑
- (void)installIPA:(NSString *)ipa {
    NSString *u = [ipa stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!u.length) { NTToast(@"没有可用的安装包地址"); return; }
    NSString *e = [self pctEnc:u];
    NSMutableArray *chans = [NSMutableArray array];   // 探测顺序固定：LiveContainer → SideStore → AltStore
    if ([self canOpen:@"livecontainer://"])
        [chans addObject:@[@"LiveContainer", [@"livecontainer://install?url=" stringByAppendingString:e]]];
    for (NSArray *pr in @[@[@"SideStore", @"sidestore://install?url="], @[@"AltStore", @"altstore://install?url="]]) {
        NSString *full = [pr[1] stringByAppendingString:e];
        if ([self canOpen:full]) [chans addObject:@[pr[0], full]];
    }
    if (chans.count == 1) {
        [[UIApplication sharedApplication] openURL:[NSURL URLWithString:chans[0][1]] options:@{} completionHandler:nil];
        return;
    }
    NSString *msg = chans.count > 1
        ? [NSString stringWithFormat:@"检测到 %lu 个侧载工具，选一个来装", (unsigned long)chans.count]
        : @"没检测到 SideStore / AltStore / LiveContainer，可直接下载安装包";
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"选择安装方式" message:msg
                                                            preferredStyle:UIAlertControllerStyleAlert];
    for (NSArray *pr in chans) {
        NSString *full = pr[1];
        NSString *title = [pr[0] stringByAppendingString:@" 安装"];
        [ac addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [[UIApplication sharedApplication] openURL:[NSURL URLWithString:full] options:@{} completionHandler:nil];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:@"下载安装包" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self openURLString:u];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

// 平台信息放在 platforms 里（userInfo 必须全是字符串，否则 SideStore 解码会失败）
- (NSDictionary *)platformIn:(NSDictionary *)src key:(NSString *)key {
    if (![src isKindOfClass:NSDictionary.class] || !key.length) return nil;
    id pf = src[@"platforms"];
    if ([pf isKindOfClass:NSDictionary.class]) {
        id o = [(NSDictionary *)pf objectForKey:key];
        if ([o isKindOfClass:NSDictionary.class]) return o;
    }
    id ui = src[@"userInfo"];   // 兼容旧格式（userInfo 里直接放字典）
    if ([ui isKindOfClass:NSDictionary.class]) {
        id o = [(NSDictionary *)ui objectForKey:key];
        if ([o isKindOfClass:NSDictionary.class]) return o;
    }
    return nil;
}

- (NSString *)versionIn:(NSDictionary *)src bundle:(NSString *)bid apiKey:(NSString *)key {
    if (key.length) {
        NSString *v = NBS([self platformIn:src key:key], @"version");
        return v.length ? v : @"";
    }
    NSArray *apps = src[@"apps"];
    if ([apps isKindOfClass:NSArray.class]) {
        for (id a in apps) {
            if (![a isKindOfClass:NSDictionary.class]) continue;
            if (![NBS(a, @"bundleIdentifier") isEqualToString:bid]) continue;
            NSArray *vs = [(NSDictionary *)a objectForKey:@"versions"];
            if ([vs isKindOfClass:NSArray.class] && vs.count) {
                id v0 = vs.firstObject;
                if ([v0 isKindOfClass:NSDictionary.class]) return NBS(v0, @"version");
            }
        }
    }
    return @"";
}

// 鸿蒙版走自建分发页：手机浏览器打开 → 识别设备 → 一键下载 → 系统安装 → 企业应用管理允许
- (void)guideHarmony:(NSString *)page {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"鸿蒙版安装"
        message:@"① 在鸿蒙手机上用华为浏览器打开这个页面\n② 点【一键安装】，系统弹【是否允许安装应用】时点【安装】\n③ 首次打开若提示无法运行，去【设置 → 企业应用管理】允许一次"
        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"复制链接" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [UIPasteboard generalPasteboard].string = page;
        NTToast(@"已复制，发到鸿蒙手机浏览器打开");
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"在这台设备打开" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self openURLString:page];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"备用通道" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self openURLString:kHarmonyOfficial];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)openMainPanel {
    NTToast(@"正在获取最新版本");
    [self fetchSource:^(NSDictionary *src, NSString *detail) {
        NSString *nb  = [self downloadURLIn:src bundle:@"com.fuzhou.news.notepad"] ?: kPortIPA;
        NSString *and = kDownloadPage, *hm = kHarmonyPage;
        NSString *a1 = NBS([self platformIn:src key:@"android"], @"url");
        NSString *h1 = NBS([self platformIn:src key:@"harmony"], @"url");
        if (a1.length) and = a1;
        // 只认网页入口；源里若还是 .hap 直链，忽略（hap 在鸿蒙上点不开）
        if (h1.length && ![h1.lowercaseString hasSuffix:@".hap"]) hm = h1;
        // 版本号全部以刚拉到的源为准，拉不到才回落本机常量
        NSString *vn = [self versionIn:src bundle:@"com.fuzhou.news.notepad" apiKey:nil];
        NSString *vd = [self versionIn:src bundle:nil apiKey:@"android"];
        NSString *vh = [self versionIn:src bundle:nil apiKey:@"harmony"];
        if (!vn.length) vn = NBAppVer();

        NSString *(^suffix)(NSString *, NSString *) = ^NSString *(NSString *base, NSString *v) {
            return v.length ? [NSString stringWithFormat:@"%@  v%@", base, v] : base;
        };

        NSString *sub = src ? @"版本号取自更新源，点哪一项就下载对应的最新安装包"
                            : [NSString stringWithFormat:@"更新源暂时连不上，下面显示的是内置兜底版本号。\n%@", detail ?: @""];
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"记事本安装包"
                                                                   message:sub
                                                            preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:suffix(@"记事本 · 苹果版", vn) style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
            [self installIPA:nb];
        }]];
        [ac addAction:[UIAlertAction actionWithTitle:suffix(@"记事本 · 安卓版", vd) style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
            [self openURLString:and];
        }]];
        [ac addAction:[UIAlertAction actionWithTitle:suffix(@"记事本 · 鸿蒙版", vh) style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
            [self guideHarmony:hm];
        }]];
        [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:ac animated:YES completion:nil];
    }];
}


static NSString *const kPrefSideloadChannel = @"nb.sideload.channel";

- (NSArray *)sideloadChannels {   // 顺序：LiveContainer → SideStore → AltStore
    NSMutableArray *a = [NSMutableArray array];
    for (NSArray *pr in @[@[@"LiveContainer", @"livecontainer"], @[@"SideStore", @"sidestore"], @[@"AltStore", @"altstore"]])
        if ([self canOpen:[pr[1] stringByAppendingString:@"://"]]) [a addObject:pr];
    return a;
}
- (void)openSource:(NSString *)src via:(NSString *)scheme {
    NSString *u = [[scheme stringByAppendingString:@"://source?url="] stringByAppendingString:[self pctEnc:src]];
    NSURL *x = [NSURL URLWithString:u];
    if (x) [[UIApplication sharedApplication] openURL:x options:@{} completionHandler:nil];
}
// 把当前源加进侧载工具的源列表；remember=YES 时记下这次选的工具
- (void)askAddSource:(NSString *)src remember:(BOOL)remember {
    NSString *s0 = [src stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!s0.length) s0 = NBSourceURL();
    NSArray *chans = [self sideloadChannels];
    if (!chans.count) { NTToast(@"没检测到 LiveContainer / SideStore / AltStore"); return; }
    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:kPrefSideloadChannel];
    if (remember && saved.length) {
        for (NSArray *pr in chans) if ([pr[1] isEqualToString:saved]) { [self openSource:s0 via:saved]; return; }
    }
    if (chans.count == 1) {
        if (remember) [[NSUserDefaults standardUserDefaults] setObject:chans[0][1] forKey:kPrefSideloadChannel];
        [self openSource:s0 via:chans[0][1]];
        return;
    }
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"选择侧载工具"
                                                               message:[NSString stringWithFormat:@"检测到 %lu 个，选一个把源加进去", (unsigned long)chans.count]
                                                        preferredStyle:UIAlertControllerStyleAlert];
    for (NSArray *pr in chans) {
        NSString *key = pr[1];
        [ac addAction:[UIAlertAction actionWithTitle:[pr[0] stringByAppendingString:@" 添加源"] style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            if (remember) [[NSUserDefaults standardUserDefaults] setObject:key forKey:kPrefSideloadChannel];
            [self openSource:s0 via:key];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)editSource {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"更新源" message:@"留空即恢复默认源" preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = NBSourceURL();
        tf.placeholder = kSourceURL;
        tf.keyboardType = UIKeyboardTypeURL;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"添加到侧载源" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        [self askAddSource:ac.textFields.firstObject.text remember:NO];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        UITextField *tf = ac.textFields.firstObject;
        NSString *nv = [tf.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NBSourceSet(nv);
        [self.tableView reloadData];
        NTToast(@"已保存");
        NSString *cur = nv.length ? nv : NBSourceURL();
        UIAlertController *ask = [UIAlertController alertControllerWithTitle:@"添加到侧载工具源？"
                                                                    message:@"把当前源加进侧载工具，以后在那边就能直接看到并安装"
                                                             preferredStyle:UIAlertControllerStyleAlert];
        [ask addAction:[UIAlertAction actionWithTitle:@"添加" style:UIAlertActionStyleDefault handler:^(UIAlertAction *y) {
            [self askAddSource:cur remember:NO];
        }]];
        [ask addAction:[UIAlertAction actionWithTitle:@"添加并记住选择" style:UIAlertActionStyleDefault handler:^(UIAlertAction *y) {
            [self askAddSource:cur remember:YES];
        }]];
        [ask addAction:[UIAlertAction actionWithTitle:@"暂不添加" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:ask animated:YES completion:nil];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)runUpdateCheck:(NSString *)src {
    NTToast(@"正在检查更新");
    if (!NBSourceURL().length) { NTToast(@"更新源地址无效"); return; }
    NBLoadSource(^(NSDictionary *j, NSString *detail) {
        NSString *lv = NBS(j, @"version");
        NSString *lu = NBS(j, @"url");
        if (!lv.length && [j isKindOfClass:NSDictionary.class]) {
            // 源格式（AltStore）：取源里「本机」那条应用的最新版本
            NSDictionary *app = [self nativeAppInSource:j];
            lu = [self downloadURLIn:j bundle:NBS(app, @"bundleIdentifier")] ?: NBSourceURL();
            NSArray *vs = [app isKindOfClass:NSDictionary.class] ? [app objectForKey:@"versions"] : nil;
            if ([vs isKindOfClass:NSArray.class] && vs.count) {
                id v0 = vs.firstObject;
                if ([v0 isKindOfClass:NSDictionary.class]) {
                    lv = NBS(v0, @"version");
                    lu = NBS(v0, @"downloadURL") ?: lu;
                }
            }
            if (!lv.length) lv = NBS([j objectForKey:@"userInfo"], @"native");
            if (!lv.length) lv = NBS([j objectForKey:@"platforms"][@"native"], @"version");
        }
        if (!lv.length) {
            NSString *msg;
            if ([j isKindOfClass:NSDictionary.class])
                msg = [NSString stringWithFormat:@"已连上更新源，但里面没有本机的版本信息。\n\n本机标识：%@", [[NSBundle mainBundle] bundleIdentifier] ?: @"?"];
            else
                msg = [NSString stringWithFormat:@"所有线路都没拿到更新源。\n\n%@", detail.length ? detail : @"请检查网络后重试。"];
            UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"检查失败" message:msg preferredStyle:UIAlertControllerStyleAlert];
            [ac addAction:[UIAlertAction actionWithTitle:@"修改更新源" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
                [self editSource];
            }]];
            [ac addAction:[UIAlertAction actionWithTitle:@"重试" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
                [self runUpdateCheck:src];
            }]];
            [ac addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:ac animated:YES completion:nil];
            return;
        }
        if (VerCmp(lv, kAppVersion) > 0) {
            NSString *note = NBS(j, @"note");
            NSString *msg = [NSString stringWithFormat:@"发现新版本 v%@\n记事本助手当前 v%@%@", lv, kAppVersion, note.length ? [@"\n" stringByAppendingString:note] : @""];
            UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"版本更新" message:msg preferredStyle:UIAlertControllerStyleAlert];
            NSString *u = lu;
            if (u.length) {
                [ac addAction:[UIAlertAction actionWithTitle:@"立即更新" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
                    [self installIPA:u];
                }]];
            }
            [ac addAction:[UIAlertAction actionWithTitle:@"稍后" style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:ac animated:YES completion:nil];
        } else {
            NSString *msg = [NSString stringWithFormat:@"记事本助手 v%@\n\n已是最新版本", kAppVersion];
            UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"版本更新" message:msg preferredStyle:UIAlertControllerStyleAlert];
            [ac addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:ac animated:YES completion:nil];
        }
    });
}

- (void)openNickPanel {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"修改昵称" message:@"昵称将显示在积分排行与账号列表里" preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = NBS(UserInfo(), @"name");
        tf.placeholder = @"请输入昵称";
        tf.font = [UIFont systemFontOfSize:15];
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *v = [ac.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!v.length) { NTToast(@"请输入昵称"); return; }
        NSMutableDictionary *u = [UserInfo() mutableCopy];
        u[@"name"] = v;
        SetUserInfo(u);
        NSDictionary *cu = UserInfo();
        NSString *un = NBS(cu, @"username");
        NSString *tk = NBS(cu, @"token");
        if (un.length && tk.length) {
            NSMutableDictionary *r = [cu mutableCopy];
            r[@"token"] = tk;
            AcctSync(r);
        }
        [API post:@"user/wapreq/updateNickName" body:@{@"name": v} done:^(id json, NSError *e) {}];
        NTToast(@"已保存");
        [self.tableView reloadData];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)openPwdPanel {
    ShowPwdSheet(self, 0);
}

- (void)openPhonePanel {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"修改手机号" message:@"验证码会发送到新号码，用于确认是本人操作" preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"新手机号";
        tf.keyboardType = UIKeyboardTypeNumberPad;
        tf.font = [UIFont systemFontOfSize:15];
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"短信验证码";
        tf.keyboardType = UIKeyboardTypeNumberPad;
        tf.font = [UIFont systemFontOfSize:15];
    }];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"发送验证码" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *ph = [ac.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (ph.length != 11 || ![ph hasPrefix:@"1"]) { NTToast(@"请输入正确的手机号"); return; }
        [API postLogin:@"login/sendSmsCode" body:@{@"phoneNum": RSAEncrypt(ph)} done:^(id json, NSError *e) {
            if (e) { NTToast(@"网络异常"); return; }
            if (NBI(json, @"code") != 1) {
                NSString *m = NBS(json, @"message");
                NTToast(m.length ? m : @"发送失败");
                return;
            }
            NTToast(@"验证码已发送");
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [ws openPhonePanel];
            });
        }];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *ph = [ac.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSString *cd = [ac.textFields.lastObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (ph.length != 11 || ![ph hasPrefix:@"1"]) { NTToast(@"请输入正确的手机号"); return; }
        if (cd.length < 4) { NTToast(@"请输入短信验证码"); return; }
        if ([ph isEqualToString:NBS(UserInfo(), @"telephone")]) { NTToast(@"新手机号与当前相同"); return; }
        [API postForm:@"user/updatePhone" body:@{@"telephone": ph, @"smsCode": cd} done:^(id json, NSError *e) {
            if (e) { NTToast(@"网络异常"); return; }
            if (NBI(json, @"code") != 1) {
                NSString *m = NBS(json, @"message");
                NTToast(m.length ? m : @"修改失败");
                return;
            }
            NSMutableDictionary *m = [UserInfo() mutableCopy];
            m[@"telephone"] = ph;
            NBPhoneSave(ph);
            SetUserInfo(m);
            AcctSync(m);
            NTToast(@"手机号已修改");
            [self.tableView reloadData];
        }];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)clearCache {
    NSURLCache *sc = NSURLCache.sharedURLCache;
    NSUInteger bytes = sc.currentDiskUsage + sc.currentMemoryUsage + (NSUInteger)NBImgCacheBytes();
    NSString *sz = bytes > 1024 * 1024 ? [NSString stringWithFormat:@"%.1f MB", bytes / 1048576.0] : [NSString stringWithFormat:@"%lu KB", (unsigned long)(bytes / 1024)];
    NBConfirm(@"清除缓存", [NSString stringWithFormat:@"当前缓存 %@，清除后需重新加载图片。", sz], @"清除", YES, ^{
        [sc removeAllCachedResponses];
        NBImageCacheClear();
        NBCacheClear();
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *tmp = NSTemporaryDirectory();
        for (NSString *f in [fm contentsOfDirectoryAtPath:tmp error:nil]) {
            [fm removeItemAtPath:[tmp stringByAppendingPathComponent:f] error:nil];
        }
        NSSet *types = [NSSet setWithObjects:WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeOfflineWebApplicationCache, nil];
        [[WKWebsiteDataStore defaultDataStore] removeDataOfTypes:types modifiedSince:[NSDate dateWithTimeIntervalSince1970:0] completionHandler:^{}];
        NTToast(@"已清理");
    });
}

- (void)confirmLogout:(NSString *)title msg:(NSString *)msg {
    NBConfirm(title, msg, title, YES, ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:@"NBLogout" object:nil];
    });
}

@end

#pragma mark - 我的

@interface MeHeadCell : UITableViewCell
@property (nonatomic, strong) UIView *av;
@property (nonatomic, strong) UILabel *ch;
@property (nonatomic, strong) UILabel *nm;
@property (nonatomic, strong) UILabel *role;
@end

@implementation MeHeadCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (!self) return nil;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    _av = [UIView new];
    _av.backgroundColor = CBlue();
    [self.contentView addSubview:_av];
    _ch = [UILabel new];
    _ch.font = F(24, UIFontWeightSemibold);
    _ch.textColor = UIColor.whiteColor;
    _ch.textAlignment = NSTextAlignmentCenter;
    [_av addSubview:_ch];
    _nm = [UILabel new];
    _nm.font = F(20, UIFontWeightSemibold);
    _nm.textColor = CLabel();
    [self.contentView addSubview:_nm];
    _role = [UILabel new];
    _role.font = F(12, UIFontWeightRegular);
    _role.textColor = CLabel3();
    _role.text = @"普通用户";
    [self.contentView addSubview:_role];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat h = self.contentView.bounds.size.height;
    _av.frame = CGRectMake(20, (h - 56) / 2, 56, 56);
    _av.layer.cornerRadius = 28;
    _ch.frame = _av.bounds;
    _nm.frame = CGRectMake(90, h / 2 - 24, self.contentView.bounds.size.width - 110, 26);
    _role.frame = CGRectMake(90, h / 2 + 4, self.contentView.bounds.size.width - 110, 18);
}

@end

#pragma mark - 账号簿

@interface AccountDetailVC : UITableViewController
@property (nonatomic, copy) void (^onChanged)(void);
- (instancetype)initWithRow:(NSDictionary *)row;
@end

@implementation AccountDetailVC {
    NSDictionary *_row;
    NSString *_rankText;
    NSString *_scoreText;
    BOOL _done;
    UIView *_headView;
    CGFloat _headW;
    UIView *_avView;
    UILabel *_nmLabel;
    UILabel *_acLabel;
}

- (instancetype)initWithRow:(NSDictionary *)row {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) _row = [row copy];
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"账号详情";
    self.tableView.backgroundColor = CGroupBG();
    self.tableView.rowHeight = 52;
    self.tableView.tableFooterView = [UIView new];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                                                           target:self action:@selector(closeMe)];
    [self buildHead];
    [self loadRank];
}

- (void)closeMe { [self dismissViewControllerAnimated:YES completion:nil]; }

- (void)buildHead {
    UIView *h = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 390, 180)];

    UIView *av = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 64, 64)];
    av.backgroundColor = CBlue();
    av.layer.cornerRadius = 32;
    av.layer.cornerCurve = kCACornerCurveContinuous;
    UILabel *ch = [[UILabel alloc] initWithFrame:av.bounds];
    ch.textAlignment = NSTextAlignmentCenter;
    ch.font = F(26, UIFontWeightSemibold);
    ch.textColor = UIColor.whiteColor;
    ch.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    NSString *nm = NBS(_row, @"n");
    ch.text = nm.length ? [nm substringToIndex:1] : @"?";
    [av addSubview:ch];
    [h addSubview:av];

    UILabel *n = [[UILabel alloc] initWithFrame:CGRectZero];
    n.textAlignment = NSTextAlignmentCenter;
    n.font = F(19, UIFontWeightSemibold);
    n.textColor = CLabel();
    n.text = nm.length ? nm : @"未命名";
    [h addSubview:n];

    UILabel *u = [[UILabel alloc] initWithFrame:CGRectZero];
    u.textAlignment = NSTextAlignmentCenter;
    u.font = F(13, UIFontWeightRegular);
    u.textColor = CLabel3();
    u.text = NBS(_row, @"u");
    [h addSubview:u];

    _headView = h;
    _avView = av;
    _nmLabel = n;
    _acLabel = u;
    _headW = -1;
    self.tableView.tableHeaderView = h;
    [self layoutHead];
}

// 头部按当前真实宽度居中：宽度在弹出后才会定下来，viewDidLoad 里拿到的可能还是旧值。
// 注意：这里会重新赋值 tableHeaderView，而赋值本身会再次触发 viewDidLayoutSubviews，
// 所以必须先记下已排过的宽度，宽度没变就直接返回，否则会无限递归把主线程卡死。
- (void)layoutHead {
    if (!_headView) return;
    CGFloat w = self.tableView.bounds.size.width;
    if (w < 100) w = self.view.bounds.size.width;
    if (w < 100) return;
    if (fabs(_headW - w) < 0.5) return;
    _headW = w;
    _headView.frame = CGRectMake(0, 0, w, 180);
    _avView.frame = CGRectMake((w - 64) / 2, 34, 64, 64);
    _nmLabel.frame = CGRectMake(16, 108, w - 32, 26);
    _acLabel.frame = CGRectMake(16, 138, w - 32, 18);
    self.tableView.tableHeaderView = _headView;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutHead];
}

- (void)loadRank {
    NSString *sk = SessKey();
    NSString *uid = NBS(_row, @"id");
    NSString *acct = NBS(_row, @"u");
    typeof(self) s = self;
    [API post:@"integralController/wapreq/userIntegralRankListV2" body:@{@"pageNo": @1, @"pageSize": @50} done:^(id json, NSError *e) {
        if (![sk isEqualToString:SessKey()]) return;
        s->_done = YES;
        if (NBI(json, @"code") == 1) {
            NSArray *list = NBA(NBV(json[@"data"], @"list"));
            for (NSInteger i = 0; i < (NSInteger)list.count; i++) {
                NSDictionary *it = list[i];
                if (![it isKindOfClass:NSDictionary.class]) continue;
                BOOL hit = uid.length ? [NBS(it, @"userId") isEqualToString:uid]
                                      : [NBS(it, @"userName") isEqualToString:acct];
                if (!hit) continue;
                s->_rankText = [NSString stringWithFormat:@"第 %ld 名", (long)(i + 1)];
                NSString *sc = NBS(it, @"integralSum");
                s->_scoreText = sc.length ? [sc stringByAppendingString:@" 分"] : @"—";
                break;
            }
        }
        [s.tableView reloadData];
    }];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 3; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 3;
    if (section == 1) return 2;
    return 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return @"账号信息";
    if (section == 1) return @"队内排行";
    return nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 1) return @"排名与积分取自队内积分排行前 50 名，不在榜内显示「未上榜」。";
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *c = [tableView dequeueReusableCellWithIdentifier:@"ad"];
    if (!c) c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"ad"];
    c.textLabel.font = F(16, UIFontWeightRegular);
    c.textLabel.textColor = CLabel();
    c.textLabel.textAlignment = NSTextAlignmentLeft;
    c.detailTextLabel.font = F(15, UIFontWeightRegular);
    c.detailTextLabel.textColor = CLabel2();
    c.accessoryType = UITableViewCellAccessoryNone;
    c.selectionStyle = UITableViewCellSelectionStyleNone;

    if (indexPath.section == 0) {
        if (indexPath.row == 0) {
            c.textLabel.text = @"姓名";
            c.detailTextLabel.text = NBS(_row, @"n").length ? NBS(_row, @"n") : @"—";
        } else if (indexPath.row == 1) {
            c.textLabel.text = @"工号";
            c.detailTextLabel.text = NBS(_row, @"u").length ? NBS(_row, @"u") : @"—";
            c.selectionStyle = UITableViewCellSelectionStyleDefault;
        } else {
            c.textLabel.text = @"收录时间";
            NSTimeInterval t = [[_row objectForKey:@"t"] doubleValue];
            if (t > 0) {
                NSDateFormatter *f = [NSDateFormatter new];
                f.dateFormat = @"yyyy年M月d日 HH:mm";
                c.detailTextLabel.text = [f stringFromDate:[NSDate dateWithTimeIntervalSince1970:t]];
            } else {
                c.detailTextLabel.text = @"—";
            }
        }
        return c;
    }

    if (indexPath.section == 1) {
        if (indexPath.row == 0) {
            c.textLabel.text = @"队内排名";
            c.detailTextLabel.text = _rankText.length ? _rankText : (_done ? @"未上榜" : @"读取中…");
        } else {
            c.textLabel.text = @"积分合计";
            c.detailTextLabel.text = _scoreText.length ? _scoreText : (_done ? @"—" : @"读取中…");
        }
        return c;
    }

    c.textLabel.text = @"从账号簿删除";
    c.textLabel.textAlignment = NSTextAlignmentCenter;
    c.textLabel.textColor = [UIColor systemRedColor];
    c.selectionStyle = UITableViewCellSelectionStyleDefault;
    return c;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0 && indexPath.row == 1) {
        NSString *u = NBS(_row, @"u");
        if (!u.length) return;
        UIPasteboard.generalPasteboard.string = u;
        NTToast([NSString stringWithFormat:@"已复制 %@", u]);
        return;
    }
    if (indexPath.section != 2) return;

    NSString *nm = NBS(_row, @"n");
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"删除这个账号？"
                                                              message:[NSString stringWithFormat:@"%@ 将从账号簿移除，之后可以重新收录。", nm.length ? nm : NBS(_row, @"u")]
                                                       preferredStyle:UIAlertControllerStyleActionSheet];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    typeof(self) ws = self;
    [a addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
        NSString *u = NBS(ws->_row, @"u");
        NSMutableArray *all = NBBookLoad();
        for (NSInteger i = 0; i < (NSInteger)all.count; i++) {
            if ([NBS(all[i], @"u") isEqualToString:u]) { [all removeObjectAtIndex:i]; break; }
        }
        NBBookStore(all);
        if (ws.onChanged) ws.onChanged();
        [ws dismissViewControllerAnimated:YES completion:nil];
        NTToast(@"已删除");
    }]];
    a.popoverPresentationController.sourceView = tableView;
    a.popoverPresentationController.sourceRect = [tableView rectForRowAtIndexPath:indexPath];
    [self presentViewController:a animated:YES completion:nil];
}

@end

static void ShowAccountDetail(UIViewController *from, NSDictionary *row, void (^changed)(void)) {
    if (!from || !row) return;
    AccountDetailVC *vc = [[AccountDetailVC alloc] initWithRow:row];
    vc.onChanged = changed;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    UISheetPresentationController *sc = nav.sheetPresentationController;
    if (sc) {
        if (@available(iOS 16.0, *)) {
            sc.detents = @[[UISheetPresentationControllerDetent customDetentWithIdentifier:@"nbAcc"
                resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> ctx) { return 600; }],
                UISheetPresentationControllerDetent.largeDetent];
        } else {
            sc.detents = @[UISheetPresentationControllerDetent.mediumDetent, UISheetPresentationControllerDetent.largeDetent];
        }
        sc.prefersGrabberVisible = YES;
        sc.preferredCornerRadius = 24;
        sc.prefersScrollingExpandsWhenScrolledToEdge = YES;
    }
    [from presentViewController:nav animated:YES completion:nil];
}

@interface AccountBookVC : UITableViewController <UISearchResultsUpdating>
@end

@implementation AccountBookVC {
    NSMutableArray *_all;
    NSMutableArray *_rows;
    UISearchController *_sc;
}

- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"账号簿";
    self.tableView.backgroundColor = CGroupBG();
    self.tableView.rowHeight = 56;
    _all = [NSMutableArray array];
    _rows = [NSMutableArray array];

    UISearchController *sc = [[UISearchController alloc] initWithSearchResultsController:nil];
    sc.searchResultsUpdater = self;
    sc.obscuresBackgroundDuringPresentation = NO;
    sc.searchBar.placeholder = @"搜姓名或工号";
    self.navigationItem.searchController = sc;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    _sc = sc;

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd
                                                                                           target:self action:@selector(addOne)];

    [self reload];
    [self importRank];
}

- (void)reload {
    [_all setArray:NBBookLoad()];
    [self filter];
}

- (void)filter {
    NSString *q = NBTrim(_sc.searchBar.text);
    [_rows removeAllObjects];
    for (NSDictionary *d in _all) {
        if (!q.length) { [_rows addObject:d]; continue; }
        NSString *n = NBS(d, @"n"), *u = NBS(d, @"u");
        BOOL hit = [n rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound
                || [u rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound;
        if (hit) [_rows addObject:d];
    }
    [self emptyHint];
    [self.tableView reloadData];
}

- (void)emptyHint {
    if (_rows.count) { self.tableView.backgroundView = nil; return; }
    UILabel *e = [[UILabel alloc] init];
    e.numberOfLines = 0;
    e.textAlignment = NSTextAlignmentCenter;
    e.font = F(14, UIFontWeightRegular);
    e.textColor = CLabel3();
    e.text = @"还没有记录\n打开头条数据或队内排行会自动收录\n也可以点右上角 + 手动添加";
    self.tableView.backgroundView = e;
}

- (void)updateSearchResultsForSearchController:(UISearchController *)sc { [self filter]; }

// 队内积分排行里的人都带姓名与工号，进页面就先收一遍
- (void)importRank {
    NSString *sk = SessKey();
    typeof(self) ws = self;
    [API post:@"integralController/wapreq/userIntegralRankListV2" body:@{@"pageNo": @1, @"pageSize": @50} done:^(id json, NSError *e) {
        if (![sk isEqualToString:SessKey()]) return;
        if (NBI(json, @"code") != 1) return;
        for (NSDictionary *it in NBA(NBV(json[@"data"], @"list")))
            NBBookLearnFull(NBS(it, @"name"), NBS(it, @"userName"), NBS(it, @"userId"));
        [ws reload];
    }];
}

- (void)addOne {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"添加账号"
                                                              message:@"填姓名和工号，之后可按姓名搜到"
                                                       preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *t) {
        t.placeholder = @"姓名 / 昵称";
        t.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [a addTextFieldWithConfigurationHandler:^(UITextField *t) {
        t.placeholder = @"工号，如 12401209207";
        t.keyboardType = UIKeyboardTypeNumberPad;
        t.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    typeof(self) ws = self;
    [a addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        NSString *n = NBTrim(a.textFields.firstObject.text);
        NSString *u = NBTrim(a.textFields.lastObject.text);
        if (!u.length) { NTToast(@"工号不能为空"); return; }
        NBBookLearn(n, u);
        [ws reload];
        NTToast(@"已加入账号簿");
    }]];
    [self presentViewController:a animated:YES completion:nil];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 1; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return _rows.count; }

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return _rows.count ? [NSString stringWithFormat:@"%ld 人", (long)_rows.count] : nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (_rows.count) return @"点一下看详情（工号可在详情里复制）；左滑可删除。打开头条数据、队内排行时会自动收录。";
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *c = [tableView dequeueReusableCellWithIdentifier:@"bk"];
    if (!c) c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"bk"];
    NSDictionary *d = _rows[indexPath.row];
    c.textLabel.text = NBS(d, @"n");
    c.textLabel.font = F(16, UIFontWeightRegular);
    c.textLabel.textColor = CLabel();
    c.detailTextLabel.text = NBS(d, @"u");
    c.detailTextLabel.font = F(13, UIFontWeightRegular);
    c.detailTextLabel.textColor = CLabel3();
    c.selectionStyle = UITableViewCellSelectionStyleDefault;
    c.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return c;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row >= (NSInteger)_rows.count) return;
    NSDictionary *row = _rows[indexPath.row];
    typeof(self) ws = self;
    ShowAccountDetail(self, row, ^{ [ws reload]; });
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *row = _rows[indexPath.row];
    typeof(self) ws = self;
    UIContextualAction *del = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
                                                                      title:@"删除"
                                                                    handler:^(UIContextualAction *a, UIView *v, void (^done)(BOOL)) {
        NSMutableArray *all = NBBookLoad();
        for (NSInteger i = 0; i < (NSInteger)all.count; i++) {
            if ([NBS(all[i], @"u") isEqualToString:NBS(row, @"u")]) { [all removeObjectAtIndex:i]; break; }
        }
        NBBookStore(all);
        [ws reload];
        done(YES);
    }];
    return [UISwipeActionsConfiguration configurationWithActions:@[del]];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reload];
}

@end

@interface MeVC : UITableViewController
@end

@implementation MeVC {
    NSInteger _nNotice;
    NSInteger _nFb;
    UIView *_setBar;
    UIButton *_setGear;
}

- (instancetype)init {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"我的";
    self.tableView.backgroundColor = CGroupBG();
    self.tableView.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
    self.tableView.tableFooterView = [UIView new];
    [self buildSettingButton];
}

- (void)buildSettingButton {
    if (_setBar) return;
    CGFloat w = self.view.bounds.size.width;
    if (w < 100) w = 440;

    UIToolbar *bar = [[UIToolbar alloc] initWithFrame:CGRectMake(0, 0, w, 130)];
    bar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    bar.translucent = YES;
    bar.backgroundColor = UIColor.clearColor;
    bar.barTintColor = UIColor.clearColor;
    [bar setBackgroundImage:[UIImage new] forToolbarPosition:UIBarPositionAny barMetrics:UIBarMetricsDefault];
    [bar setShadowImage:[UIImage new] forToolbarPosition:UIBarPositionAny];

    UIBarButtonItem *f1 = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil];
    UIBarButtonItem *f2 = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil];
    UIBarButtonItem *gear = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"gearshape.fill"] style:UIBarButtonItemStylePlain target:self action:@selector(openSettings)];
    gear.accessibilityLabel = @"设置";
    bar.items = @[f1, gear, f2];

    _setBar = bar;
    self.tableView.tableFooterView = bar;
    self.tableView.alwaysBounceVertical = NO;
}

- (void)openSettings {
    [self.navigationController pushViewController:[SettingsVC new] animated:YES];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.tableView reloadData];
    [self loadBadges];
}

// 源公告里的未读也算进「消息通知」的角标
static NSInteger NBNewsUnread(void) {
    NSArray *cached = [[NSUserDefaults standardUserDefaults] arrayForKey:kNewsCacheKey] ?: @[];
    NSInteger n = 0;
    for (NSDictionary *r in NBNewsRows(cached)) if (![r[@"isRead"] boolValue]) n++;
    return n;
}

- (void)loadBadges {
    typeof(self) s = self;
    s->_nNotice = NBNewsUnread();
    [s.tableView reloadData];
    [API post:@"notice/isNotReadCount" body:@{} done:^(id json, NSError *e) {
        if (NBI(json, @"code") != 1) return;
        id v = NBV(json, @"data");
        NSInteger server = [v respondsToSelector:@selector(integerValue)] ? [v integerValue] : 0;
        s->_nNotice = server + NBNewsUnread();
        [s.tableView reloadData];
    }];
    [API post:@"wxbFeedback/wapreq/unreadFeedbackCount" body:@{} done:^(id json, NSError *e) {
        if (NBI(json, @"code") != 1) return;
        id v = NBV(json, @"data");
        s->_nFb = [v respondsToSelector:@selector(integerValue)] ? [v integerValue] : 0;
        [s.tableView reloadData];
    }];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 3; }

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) return 92;
    return 52;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 1;
    if (section == 1) return 4;
    return 2;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 1) return @"账号";
    if (section == 2) return @"消息";
    return nil;
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    if (section == 0) return 8;
    return UITableViewAutomaticDimension;
}

- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    return 0.01;
}

- (void)longCopy:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    UITableViewCell *c = (UITableViewCell *)g.view;
    NSIndexPath *ip = [self.tableView indexPathForCell:c];
    if (!ip || ip.section != 1 || ip.row > 2) return;
    NSDictionary *u = UserInfo();
    NSString *v = @"";
    if (ip.row == 0) v = NBS(u, @"telephone");
    else if (ip.row == 1) {
        v = NBS(u, @"userName");
        if (!v.length) v = NBS(u, @"account");
        if (!v.length) v = NBS(u, @"username");
    } else v = NBS(u, @"userId");
    if (!v.length) { NTToast(@"没有可复制的内容"); return; }
    UIPasteboard.generalPasteboard.string = v;
    NTToast([NSString stringWithFormat:@"已复制 %@", v]);
    c.contentView.backgroundColor = [CBlue() colorWithAlphaComponent:0.12];
    [UIView animateWithDuration:0.45 delay:0.1 options:0 animations:^{
        c.contentView.backgroundColor = UIColor.clearColor;
    } completion:nil];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *u = UserInfo();
    UITableViewCell *c = [tableView dequeueReusableCellWithIdentifier:@"me"];
    if (!c) c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"me"];
    c.accessoryType = UITableViewCellAccessoryNone;
    c.selectionStyle = UITableViewCellSelectionStyleNone;
    c.textLabel.font = F(16, UIFontWeightRegular);
    c.textLabel.textColor = CLabel();
    c.textLabel.textAlignment = NSTextAlignmentLeft;
    c.detailTextLabel.font = F(15, UIFontWeightRegular);
    c.detailTextLabel.textColor = CLabel2();

    if (indexPath.section == 0) {
        MeHeadCell *h = [tableView dequeueReusableCellWithIdentifier:@"head"];
        if (!h) h = [[MeHeadCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"head"];
        NSString *nm = NBS(u, @"nickname");
        if (!nm.length) nm = NBS(u, @"name");
        if (!nm.length) nm = @"未命名";
        h.nm.text = nm;
        h.ch.text = nm.length ? [nm substringToIndex:1] : @"?";
        return h;
    }

    if (indexPath.section == 1 && indexPath.row == 3) {
        c.textLabel.text = @"账号簿";
        c.detailTextLabel.text = [NSString stringWithFormat:@"%ld 人", (long)NBBookLoad().count];
        c.textLabel.font = F(16, UIFontWeightRegular);
        c.textLabel.textColor = CLabel();
        c.detailTextLabel.font = F(15, UIFontWeightRegular);
        c.detailTextLabel.textColor = CLabel2();
        c.selectionStyle = UITableViewCellSelectionStyleDefault;
        c.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return c;
    }

    if (indexPath.section == 1) {
        NSArray *k = @[@"手机号码", @"账号", @"用户编号"];
        if (indexPath.row >= (NSInteger)k.count) return c;
        c.textLabel.text = k[indexPath.row];
        NSString *v = @"—";
        if (indexPath.row == 0) {
            v = PhoneShow();
        } else if (indexPath.row == 1) {
            v = NBS(u, @"userName");
            if (!v.length) v = NBS(u, @"account");
            if (!v.length) v = NBS(u, @"username");
            if (!v.length) v = @"—";
        } else {
            v = NBS(u, @"userId");
            if (!v.length) v = @"—";
        }
        c.detailTextLabel.text = v;
        BOOL has = NO;
        for (UIGestureRecognizer *g in c.gestureRecognizers) {
            if ([g isKindOfClass:[UILongPressGestureRecognizer class]]) has = YES;
        }
        if (!has) {
            UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(longCopy:)];
            lp.minimumPressDuration = 0.35;
            [c addGestureRecognizer:lp];
        }
        return c;
    }

    if (indexPath.section == 2) {
        NSArray *k3 = @[@"消息通知", @"我的反馈"];
        if (indexPath.row < (NSInteger)k3.count) {
            c.textLabel.text = k3[indexPath.row];
            NSInteger n = indexPath.row == 0 ? _nNotice : _nFb;
            c.detailTextLabel.text = n > 0 ? [NSString stringWithFormat:@"%ld 条未读", (long)n] : nil;
            c.detailTextLabel.textColor = n > 0 ? [UIColor systemRedColor] : CLabel2();
            c.selectionStyle = UITableViewCellSelectionStyleDefault;
            c.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        }
        return c;
    }
    return c;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 1 && indexPath.row == 3) {
        [self.navigationController pushViewController:[AccountBookVC new] animated:YES];
        return;
    }
    if (indexPath.section != 2) return;
    if (indexPath.row == 0) [self.navigationController pushViewController:[NoticeVC new] animated:YES];
    if (indexPath.row == 1) [self.navigationController pushViewController:[FeedbackListVC new] animated:YES];
}


@end

// 系统导航容器
static UINavigationController *NBSysNav(UIViewController *root) {
    UINavigationController *n = [[UINavigationController alloc] initWithRootViewController:root];
    // 三级页与主页面统一：栏底完全透明，不再自己画一层灰玻璃底与分隔线
    UINavigationBarAppearance *ap = [[UINavigationBarAppearance alloc] init];
    [ap configureWithTransparentBackground];
    ap.titleTextAttributes = @{NSForegroundColorAttributeName: CLabel()};
    UINavigationBar *bar = n.navigationBar;
    bar.standardAppearance = ap;
    bar.scrollEdgeAppearance = ap;
    bar.compactAppearance = ap;
    bar.tintColor = CBlue();
    return n;
}

#pragma mark - AppDelegate

@interface AppDelegate : UIResponder <UIApplicationDelegate, UNUserNotificationCenterDelegate>
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) UITabBarController *tabs;
@property (nonatomic, assign) BOOL locked;
@property (nonatomic, assign) BOOL lockShowing;
@property (nonatomic, strong) NSTimer *ka;
@end

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.overrideUserInterfaceStyle = AppearanceStyle();
    ApplyAppearance();
    [UNUserNotificationCenter currentNotificationCenter].delegate = self;

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(onLogin) name:@"NBLogin" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(onLogout) name:@"NBLogout" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(lockOff) name:@"NBLockOpen" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appBackground) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appActive) name:UIApplicationDidBecomeActiveNotification object:nil];

    [[UIApplication sharedApplication] setMinimumBackgroundFetchInterval:15 * 60];
    if (@available(iOS 13.0, *)) {
        [[BGTaskScheduler sharedScheduler] registerForTaskWithIdentifier:kBGRefreshId usingQueue:nil launchHandler:^(BGTask *task) {
            __block BOOL fin = NO;
            void (^end)(BOOL) = ^(BOOL ok) {
                if (fin) return;
                fin = YES;
                [task setTaskCompletedWithSuccess:ok];
            };
            NBScheduleBGRefresh();
            task.expirationHandler = ^{ end(NO); };
            NBBackgroundRefresh(^(BOOL ok) { end(ok); });
        }];
    }
    NBScheduleBGRefresh();

    NSUserDefaults *df0 = [NSUserDefaults standardUserDefaults];
    NSString *legacyTk = [df0 stringForKey:@"nb.token"];
    if (legacyTk.length && !NBS(UserInfo(), @"token").length) {
        NSMutableDictionary *m0 = [UserInfo() mutableCopy] ?: [NSMutableDictionary dictionary];
        m0[@"token"] = legacyTk;
        SetUserInfo(m0);
    }
    AcctRepair();
    AcctDedupe();
    if (API.token.length) {
        NSMutableDictionary *cu = [UserInfo() mutableCopy];
        cu[@"token"] = API.token;
        AcctSync(cu);
    }
    if (API.token.length) [self showTabs];
    NSString *t0 = API.token, *u0 = NBS(UserInfo(), @"userId");
    NSString *skL = SessKey();
    if (t0.length && u0.length) {
        [API verify:t0 done:^(BOOL ok, NSString *owner) {
            if (![skL isEqualToString:SessKey()]) return; // 期间登录/切过号，作废
            if (!ok || !owner.length) return;
            if ([owner isEqualToString:u0]) return;
            // token 属主就是真相：旧记录里的 userId 写错了就按属主更正，不做登出
            NSMutableDictionary *m1 = [UserInfo() mutableCopy];
            m1[@"userId"] = owner;
            SetSession(m1, t0);
            NSMutableDictionary *r1 = [m1 mutableCopy];
            r1[@"token"] = t0;
            AcctMapId(owner, AcctUserName(m1));
            AcctSync(r1);
            [[NSUserDefaults standardUserDefaults] synchronize];
        }];
    }
    else [self showLogin];

    if (API.token.length && LockOn()) self.locked = YES;

    [self.window makeKeyAndVisible];
    [self startKeepAlive];
    if (self.locked) [self showLock];
    if (API.token.length) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NBAskNotifyAuthIfNeeded();
        });
    }
    return YES;
}

// 前台也把到期提醒弹出来（否则前台静默）
- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
    if (@available(iOS 14.0, *)) {
        completionHandler(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionSound | UNNotificationPresentationOptionList);
    } else {
        completionHandler(UNNotificationPresentationOptionAlert | UNNotificationPresentationOptionSound);
    }
}

// 长按图标的快捷入口
- (void)application:(UIApplication *)application performActionForShortcutItem:(UIApplicationShortcutItem *)shortcutItem completionHandler:(void (^)(BOOL))completionHandler {
    [self handleShortcut:shortcutItem.type];
    completionHandler(YES);
}

- (void)handleShortcut:(NSString *)type {
    if (!self.tabs) return;
    if ([type isEqualToString:@"nb.tasks"]) {
        self.tabs.selectedIndex = 0;
    } else if ([type isEqualToString:@"nb.stats"]) {
        self.tabs.selectedIndex = 1;
    } else if ([type isEqualToString:@"nb.settings"]) {
        self.tabs.selectedIndex = 2;
        UINavigationController *n = (UINavigationController *)self.tabs.selectedViewController;
        if ([n isKindOfClass:UINavigationController.class]) {
            [n popToRootViewControllerAnimated:NO];
            [n pushViewController:[SettingsVC new] animated:NO];
        }
    }
}

- (void)appBackground {
    [self.ka invalidate];
    self.ka = nil;
    NBScheduleBGRefresh();
    if (API.token.length && LockOn()) self.locked = YES;
}

- (void)application:(UIApplication *)application performFetchWithCompletionHandler:(void (^)(UIBackgroundFetchResult))completionHandler {
    __block BOOL fin = NO;
    void (^end)(UIBackgroundFetchResult) = ^(UIBackgroundFetchResult r) {
        if (fin) return;
        fin = YES;
        completionHandler(r);
    };
    NBBackgroundRefresh(^(BOOL ok) {
        end(ok ? UIBackgroundFetchResultNewData : UIBackgroundFetchResultNoData);
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        end(UIBackgroundFetchResultNoData);
    });
}

- (void)appActive {
    if (API.token.length) { [self ping]; [self startKeepAlive]; }
    if (self.locked) [self showLock];
    ApplyAppearance();
    id cached = NBCacheLoad(@"tasks");
    if ([cached isKindOfClass:NSArray.class]) {
        NBReminderSync(cached);
        NBNewTaskNotify(cached);
    }
    NBAskNotifyAuthIfNeeded();
}

- (void)lockOff {
    self.locked = NO;
    self.lockShowing = NO;
    UIViewController *root = self.window.rootViewController;
    if (root.presentedViewController) [root dismissViewControllerAnimated:YES completion:nil];
}

- (void)showLock {
    if (self.lockShowing) return;
    UIViewController *root = self.window.rootViewController;
    if (!root || root.presentedViewController) return;
    self.lockShowing = YES;
    LockVC *l = [LockVC new];
    l.modalPresentationStyle = UIModalPresentationFullScreen;
    [root presentViewController:l animated:NO completion:nil];
}

- (void)ping {
    if (!API.token.length) return;
    [API silentPost:@"integralController/wapreq/myIntegralRankInfo" body:@{} done:nil];
}

- (void)startKeepAlive {
    [self.ka invalidate];
    self.ka = nil;
    if (!API.token.length) return;
    __weak typeof(self) ws = self;
    self.ka = [NSTimer scheduledTimerWithTimeInterval:420 repeats:YES block:^(NSTimer *t){ [ws ping]; }];
}

- (void)onLogin {
    self.locked = NO;
    [[NSURLCache sharedURLCache] removeAllCachedResponses];
    UIViewController *root = self.window.rootViewController;
    if (root.presentedViewController) [root dismissViewControllerAnimated:NO completion:nil];
    self.tabs = nil;
    [self showTabs];
    [self startKeepAlive];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        NBAskNotifyAuthIfNeeded();
        NBScheduleBGRefresh();
    });
}
- (void)onLogout {
    [self.ka invalidate];
    self.ka = nil;
    [API setToken:@""];
    SetUserInfo(@{});
    [[NSURLCache sharedURLCache] removeAllCachedResponses];
    self.locked = NO;
    [self showLogin];
}

- (void)showLogin {
    LoginVC *vc = [LoginVC new];
    UINavigationController *n = [[UINavigationController alloc] initWithRootViewController:vc];
    n.navigationBarHidden = YES;
    self.window.rootViewController = n;
}

- (void)showTabs {
    if (!self.tabs) {
        UITabBarController *t = [UITabBarController new];
        t.tabBar.tintColor = CBlue();
        t.viewControllers = @[
            NBSysNav([TasksVC new]),
            NBSysNav([StatsVC new]),
            NBSysNav([MeVC new]),
        ];
        t.viewControllers[0].tabBarItem = [[UITabBarItem alloc] initWithTitle:@"头条" image:[UIImage systemImageNamed:@"checklist"] tag:0];
        t.viewControllers[1].tabBarItem = [[UITabBarItem alloc] initWithTitle:@"统计" image:[UIImage systemImageNamed:@"chart.bar"] tag:1];
        t.viewControllers[2].tabBarItem = [[UITabBarItem alloc] initWithTitle:@"我的" image:[UIImage systemImageNamed:@"person"] tag:2];
        self.tabs = t;
    }
    self.window.rootViewController = self.tabs;
}

@end

int main(int argc, char *argv[]) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(AppDelegate.class)); }
}