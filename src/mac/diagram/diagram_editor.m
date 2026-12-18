#import <WebKit/WebKit.h>
#import <CommonCrypto/CommonDigest.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>
#include "../diagram_blocks.inc"

// The host retains the view. Its configuration retains the handler, which
// must never retain either the view or its tab.
@protocol LTDiagramHost
- (void)diagramView:(NSView *)view event:(NSDictionary *)message;
- (void)pluginView:(NSView *)view request:(NSDictionary *)request reply:(void (^)(id, NSString *))reply;
@end

@interface LTDiagramEditor : NSObject <WKURLSchemeHandler, WKNavigationDelegate, WKScriptMessageHandler, WKScriptMessageHandlerWithReply>
@property(nonatomic, copy) NSDictionary<NSString *, NSData *> *hashes;
@property(nonatomic, copy) NSString *root;
@property(nonatomic, copy) NSString *entry;
@property(nonatomic) BOOL navigated;
@property(nonatomic) BOOL embeddedEditor;
@property(nonatomic) BOOL compressedScripts;
@property(nonatomic, weak) id<LTDiagramHost> host;
@end

// Render a single page offscreen at the map's intrinsic size. This view has
// no editor bridge, file access or scripts, and only loads a data image.
@interface LTMapPDF : WKWebView <WKNavigationDelegate>
@property(nonatomic, copy) void (^completion)(NSData *);
@end

@implementation LTMapPDF
- (void)finish:(NSData *)data {
    if (!self.completion) return;
    void (^callback)(NSData *) = self.completion;
    self.completion = nil;
    callback(data);
}
- (void)webView:(WKWebView *)web didFinishNavigation:(WKNavigation *)navigation {
    [web evaluateJavaScript:@"[document.images[0].naturalWidth,document.images[0].naturalHeight]"
        completionHandler:^(NSArray *size, NSError *error) {
        if (error || size.count != 2) { [self finish:nil]; return; }
        CGFloat width = [size[0] doubleValue], height = [size[1] doubleValue];
        if (width < 1 || height < 1 || MAX(width,height) > 14400) { [self finish:nil]; return; }
        self.frame = NSMakeRect(0, 0, width, height);
        WKPDFConfiguration *config = [WKPDFConfiguration new];
        config.rect = self.bounds;
        [self createPDFWithConfiguration:config completionHandler:^(NSData *pdf, NSError *err) {
            [self finish:err ? nil : pdf];
        }];
    }];
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)web { [self finish:nil]; }
- (void)webView:(WKWebView *)web didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error { [self finish:nil]; }
@end

@interface LTDiagramWebView : WKWebView
@property(nonatomic) LTMapPDF *pdf;
- (void)diagramCommand:(NSDictionary *)command;
@end

@implementation LTDiagramWebView {
    BOOL _fileDrag;
}
#include "../file_drop.inc"

- (void)renderMapPDF:(NSString *)svg reply:(void (^)(NSData *))reply {
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    config.defaultWebpagePreferences.allowsContentJavaScript = NO;
    LTMapPDF *pdf = [[LTMapPDF alloc] initWithFrame:NSMakeRect(0, 0, 1, 1) configuration:config];
    self.pdf = pdf;
    pdf.navigationDelegate = pdf;
    __weak LTDiagramWebView *owner = self;
    pdf.completion = ^(NSData *data) { owner.pdf = nil; reply(data); };
    NSString *base64 = [[svg dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0];
    [pdf loadHTMLString:[NSString stringWithFormat:
        @"<!doctype html><meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; img-src data:; style-src 'unsafe-inline'\">"
        "<body style='margin:0'><img style='display:block' src='data:image/svg+xml;base64,%@'>", base64] baseURL:nil];
    __weak LTMapPDF *pending = pdf;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [pending finish:nil]; });
}
- (void)diagramCommand:(NSDictionary *)command {
    [self callAsyncJavaScript:@"dispatchDiagram(command)" arguments:@{@"command":command}
                      inFrame:nil inContentWorld:WKContentWorld.pageWorld completionHandler:nil];
}
@end

@implementation LTDiagramEditor
+ (WKWebView *)editorWithHost:(id<LTDiagramHost>)host options:(NSDictionary *)options {
    LTDiagramEditor *handler = [self new];
    handler.host = host;
    handler.root = options[@"pluginRoot"];
    handler.entry = options[@"entry"];
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    config.preferences.javaScriptCanOpenWindowsAutomatically = NO;
    if (!handler.root || !handler.entry) return nil;
    handler.embeddedEditor = [options[@"embeddedEditor"] boolValue];
    handler.compressedScripts = [options[@"compressedScripts"] boolValue];
    handler.hashes = options[@"hashes"];
    if ([options[@"aiHub"] boolValue]) LTInstallGraphics(config, WKContentWorld.pageWorld, handler);
    [config.userContentController addScriptMessageHandlerWithReply:handler
        contentWorld:WKContentWorld.pageWorld name:@"pluginAPI"];
    NSURL *sdk = [[NSBundle bundleForClass:self.class] URLForResource:@"plugin_sdk" withExtension:@"js"];
    NSString *source = [NSString stringWithContentsOfURL:sdk encoding:NSUTF8StringEncoding error:nil];
    if (!source) return nil;
    WKUserScript *script = [[WKUserScript alloc] initWithSource:source injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES];
    [config.userContentController addUserScript:script];
    [config setURLSchemeHandler:handler forURLScheme:@"slplugin"];
    [config.userContentController addScriptMessageHandler:handler name:@"diagram"];
    WKWebView *view = [[LTDiagramWebView alloc] initWithFrame:NSZeroRect configuration:config];
    view.navigationDelegate = handler;
    NSURLComponents *entry = [NSURLComponents componentsWithString:@"slplugin://local/"];
    entry.path = [@"/" stringByAppendingString:handler.entry];
    NSString *path = entry.string;
    // Fail closed. Install the network block before bootstrapping either frame.
    __weak WKWebView *weakView = view;
    NSString *rules = @"[{\"trigger\":{\"url-filter\":\"^https?:\"},\"action\":{\"type\":\"block\"}},"
                       "{\"trigger\":{\"url-filter\":\"^wss?:\"},\"action\":{\"type\":\"block\"}},"
                       "{\"trigger\":{\"url-filter\":\"^file:\"},\"action\":{\"type\":\"block\"}},"
                       "{\"trigger\":{\"url-filter\":\"^ftp:\"},\"action\":{\"type\":\"block\"}}]";
    [WKContentRuleListStore.defaultStore compileContentRuleListForIdentifier:@"LightningTextOfflineDiagram"
        encodedContentRuleList:rules completionHandler:^(WKContentRuleList *list, NSError *error) {
            WKWebView *web = weakView;
            if (!web) return;
            if (!list) {
                [handler.host diagramView:web event:@{@"event":@"error"}];
                return;
            }
            [web.configuration.userContentController addContentRuleList:list];
            [web loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:path]]];
        }];
    return view;
}

// Walk the package one directory at a time. No links, parent references or
// absolute paths are followed, even if files change after installation.
- (NSData *)pluginAsset:(NSString *)path {
    int dir = open(self.root.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (dir < 0) return nil;
    NSArray *parts = [path componentsSeparatedByString:@"/"];
    for (NSUInteger i = 0; i < parts.count; ++i) {
        NSString *part = parts[i];
        if (!part.length || [part isEqual:@"."] || [part isEqual:@".."] ||
            [part rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) {
            close(dir);
            return nil;
        }
        int flags = O_NOFOLLOW | O_RDONLY | O_CLOEXEC | O_NONBLOCK;
        if (i + 1 < parts.count) flags |= O_DIRECTORY;
        int next = openat(dir, part.fileSystemRepresentation, flags);
        close(dir);
        if (next < 0) return nil;
        dir = next;
    }
    struct stat st;
    if (fstat(dir, &st) || !S_ISREG(st.st_mode) || st.st_size > 16 * 1024 * 1024) {
        close(dir);
        return nil;
    }
    NSFileHandle *file = [[NSFileHandle alloc] initWithFileDescriptor:dir closeOnDealloc:YES];
    return [file readDataUpToLength:(NSUInteger)st.st_size error:nil];
}

- (void)webView:(WKWebView *)view startURLSchemeTask:(id<WKURLSchemeTask>)task {
    NSURL *url = task.request.URL;
    NSString *path = url.path;
    NSString *type = @{@"html":@"text/html", @"js":@"application/javascript", @"css":@"text/css",
                       @"txt":@"text/plain", @"svg":@"image/svg+xml", @"png":@"image/png",
                       @"mjs":@"application/javascript", @"json":@"application/json", @"woff2":@"font/woff2",
                       @"jpg":@"image/jpeg", @"jpeg":@"image/jpeg", @"gif":@"image/gif",
                       @"woff":@"font/woff", @"webp":@"image/webp"}[path.pathExtension.lowercaseString];
    NSData *data = nil;
    if (self.root && type && [url.host isEqual:@"local"] && [path hasPrefix:@"/"]) {
        NSString *name = [path substringFromIndex:1];
        if (self.embeddedEditor && ![name isEqual:self.entry] && ![name isEqual:@"adapter.js"]) {
            NSString *stream = [@"vendor/" stringByAppendingString:[name stringByAppendingPathExtension:@"deflate"]];
            NSData *bytes = [self pluginAsset:stream];
            data = [bytes decompressedDataUsingAlgorithm:NSDataCompressionAlgorithmZlib error:NULL];
        } else if (self.compressedScripts && [name.pathExtension isEqual:@"js"]) {
            NSData *bytes = [self pluginAsset:[name stringByAppendingPathExtension:@"deflate"]];
            data = [bytes decompressedDataUsingAlgorithm:NSDataCompressionAlgorithmZlib error:NULL];
        } else {
            data = [self pluginAsset:name];
        }
        if (self.hashes && data) {
            unsigned char digest[CC_SHA256_DIGEST_LENGTH];
            CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
            if (![self.hashes[name] isEqual:[NSData dataWithBytes:digest length:sizeof digest]]) data = nil;
        }
    }
    if (!data) {
        [task didFailWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorFileDoesNotExist userInfo:nil]];
        return;
    }
    // Only the signed embedded editor may frame its local canvas. Navigation
    // below also pins the child path. Never derive this from a ZIP manifest.
    NSString *frames = self.embeddedEditor && [path isEqual:[@"/" stringByAppendingString:self.entry]]
        ? @"slplugin:" : @"'none'";
    NSString *policy = [NSString stringWithFormat:
        @"default-src 'none'; script-src slplugin:; style-src slplugin: 'unsafe-inline'; "
         "img-src slplugin: data: blob:; font-src slplugin: data:; connect-src slplugin:; "
         "frame-src %@; object-src 'none'; base-uri 'none'; form-action 'none'; worker-src 'none'", frames];
    NSDictionary *headers = @{@"Content-Type":[type stringByAppendingString:@"; charset=utf-8"],
                              @"Content-Security-Policy":policy, @"X-Content-Type-Options":@"nosniff"};
    [task didReceiveResponse:[[NSHTTPURLResponse alloc] initWithURL:url statusCode:200
                                                      HTTPVersion:@"HTTP/1.1" headerFields:headers]];
    [task didReceiveData:data];
    [task didFinish];
}

- (void)webView:(WKWebView *)view stopURLSchemeTask:(id<WKURLSchemeTask>)task {}

- (void)webView:(WKWebView *)view decidePolicyForNavigationAction:(WKNavigationAction *)action
                       decisionHandler:(void (^)(WKNavigationActionPolicy))decision {
    NSURL *url = action.request.URL;
    BOOL local = action.targetFrame && [url.scheme isEqual:@"slplugin"] && [url.host isEqual:@"local"];
    BOOL allowed = local && action.navigationType == WKNavigationTypeOther;
    if (action.targetFrame.isMainFrame) {
        allowed = allowed && !self.navigated && [url.path isEqual:[@"/" stringByAppendingString:self.entry]];
        if (allowed) self.navigated = YES;
    } else {
        allowed = allowed && self.embeddedEditor && [url.path isEqual:@"/index.html"];
    }
    decision(allowed ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    if (message.frameInfo.isMainFrame && [message.body isKindOfClass:NSDictionary.class]) {
        [self.host diagramView:message.webView event:message.body];
    }
}

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message
                 replyHandler:(void (^)(id, NSString *))reply {
    id<LTDiagramHost> host = self.host;
    if (!host || !self.root || !message.frameInfo.isMainFrame || ![message.body isKindOfClass:NSDictionary.class]) {
        reply(nil, @"PERMISSION_DENIED");
        return;
    }
    if ([message.name isEqual:@"ltMermaid"]) { LTRenderDiagram(message, reply); return; }
    [host pluginView:message.webView request:message.body reply:reply];
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)view {
    [self.host diagramView:view event:@{@"event":@"error"}];
}
@end
