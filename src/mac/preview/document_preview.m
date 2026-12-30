#import <WebKit/WebKit.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>
#import <zlib.h>
#include "../diagram_blocks.inc"

// Keep the handler independent of the web view. WKWebViewConfiguration
// retains its handlers for the lifetime of the configuration.
@interface LTPreviewFiles : NSObject <WKURLSchemeHandler, WKScriptMessageHandler, WKScriptMessageHandlerWithReply>
@property(nonatomic) BOOL tableOpen;
@property(nonatomic, copy) NSString *format;
@property(nonatomic, copy) NSURL *documentURL;
@property(atomic, copy) NSDictionary<NSString *, NSData *> *images;
@property(nonatomic, strong) NSMutableSet<id<WKURLSchemeTask>> *pending;
@end

@implementation LTPreviewFiles

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message
                 replyHandler:(void (^)(id, NSString *))reply {
    LTRenderDiagram(message, reply);
}

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    if (message.frameInfo.isMainFrame && [message.body isKindOfClass:NSNumber.class])
        self.tableOpen = [message.body boolValue];
}

- (NSData *)readResource:(NSString *)path {
    NSData *draft = self.images[path];
    if (draft) return draft;
    if (!path.isAbsolutePath) return nil;
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return nil;
    NSFileHandle *handle = [[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size > 32 * 1024 * 1024) return nil;
    return [handle readDataUpToLength:(NSUInteger)st.st_size error:nil];
}

- (void)respond:(id<WKURLSchemeTask>)task data:(NSData *)data type:(NSString *)type {
    if (!data) {
        [task didFailWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorFileDoesNotExist userInfo:nil]];
        return;
    }
    NSURLResponse *response = [[NSURLResponse alloc] initWithURL:task.request.URL MIMEType:type
                                         expectedContentLength:data.length textEncodingName:nil];
    [task didReceiveResponse:response];
    [task didReceiveData:data];
    [task didFinish];
}

- (void)webView:(WKWebView *)view startURLSchemeTask:(id<WKURLSchemeTask>)task {
    NSURL *url = task.request.URL;
    if ([url isEqual:self.documentURL]) {
        NSString *resources = [self.format isEqualToString:@"mermaid"]
            ? @"style-src 'unsafe-inline'; img-src data: blob:; "
            : @"style-src 'unsafe-inline' lightning-preview: https: http:; "
               "img-src lightning-preview: data: blob: https: http:; font-src lightning-preview: data: https: http:; ";
        NSString *shell = [NSString stringWithFormat:@"<!doctype html><html><head><meta charset=utf-8>"
            "<meta name=referrer content=no-referrer>"
            "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; %@"
            "base-uri 'none'; form-action 'none'\">"
            "<meta name=color-scheme content=\"light dark\"></head><body></body></html>", resources];
        [self respond:task data:[shell dataUsingEncoding:NSUTF8StringEncoding] type:@"text/html"];
        return;
    }
    NSString *path = url.path;
    NSDictionary *types = @{@"css": @"text/css", @"jpg": @"image/jpeg", @"jpeg": @"image/jpeg",
        @"png": @"image/png", @"webp": @"image/webp", @"gif": @"image/gif", @"svg": @"image/svg+xml",
        @"heic": @"image/heic", @"avif": @"image/avif", @"bmp": @"image/bmp", @"ico": @"image/x-icon",
        @"woff": @"font/woff", @"woff2": @"font/woff2", @"ttf": @"font/ttf", @"otf": @"font/otf"};
    NSString *type = path.length ? types[path.pathExtension.lowercaseString] : nil;
    if (!type || ![url.host isEqualToString:@"local"]) {
        [self respond:task data:nil type:nil];
        return;
    }
    [self.pending addObject:task];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSData *data = [self readResource:path];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![self.pending containsObject:task]) return;
            [self.pending removeObject:task];
            [self respond:task data:data type:type];
        });
    });
}

- (void)webView:(WKWebView *)view stopURLSchemeTask:(id<WKURLSchemeTask>)task {
    [self.pending removeObject:task];
}
@end

@protocol LTPreviewHost <NSObject>
- (void)previewView:(NSView *)view openURL:(NSURL *)url;
@end

@interface LTDocumentPreview : WKWebView <WKNavigationDelegate>
@property(nonatomic, copy) NSString *source;
@property(nonatomic, copy) NSString *errorMessage;
@property(nonatomic) BOOL markdown;
@property(nonatomic, copy) NSArray<NSString *> *controlLabels;
@property(nonatomic) BOOL ready;
@property(nonatomic) BOOL installed;
@property(nonatomic) BOOL rendering;
@property(nonatomic, strong) LTPreviewFiles *files;
@property(nonatomic, weak) id<LTPreviewHost> previewTarget;
@property(nonatomic, copy) id pendingFragment;
@property(nonatomic, weak) NSTextField *errorLabel;
@end

@implementation LTDocumentPreview {
    BOOL _fileDrag;
}
#include "../file_drop.inc"

// The host loads this principal class only when a preview becomes visible.
+ (instancetype)previewWithOptions:(NSDictionary *)options {
    LTPreviewFiles *files = [LTPreviewFiles new];
    // Use the document's full path so WebKit resolves ../, absolute paths
    // and references nested in stylesheets against their actual locations.
    NSURLComponents *base = [NSURLComponents new];
    base.scheme = @"lightning-preview";
    base.host = @"local";
    base.path = [options[@"documentURL"] path] ?: @"/";
    files.documentURL = base.URL;
    files.format = options[@"format"];
    files.images = options[@"images"];
    files.pending = [NSMutableSet set];
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    config.defaultWebpagePreferences.allowsContentJavaScript = NO;
    config.preferences.javaScriptCanOpenWindowsAutomatically = NO;
    BOOL markdown = [files.format isEqualToString:@"markdown"];
    if (markdown || [files.format isEqualToString:@"mermaid"]) {
        LTInstallGraphics(config, WKContentWorld.defaultClientWorld, files);
    }
    if (markdown) {
        if (@available(macOS 12.3, *)) {
            config.preferences.elementFullscreenEnabled = YES;
        }
        [config.userContentController addScriptMessageHandler:files contentWorld:WKContentWorld.defaultClientWorld
                                                       name:@"previewTable"];
    }
    [config setURLSchemeHandler:files forURLScheme:@"lightning-preview"];
    LTDocumentPreview *view = [[self alloc] initWithFrame:NSZeroRect configuration:config];
    view.navigationDelegate = view;
    view.files = files;
    view.source = options[@"source"];
    view.markdown = markdown;
    view.controlLabels = options[@"controlLabels"];
    view.previewTarget = options[@"previewTarget"];
    view.errorMessage = options[@"error"];
    [view loadRequest:[NSURLRequest requestWithURL:files.documentURL]];
    return view;
}

- (void)webView:(WKWebView *)view decidePolicyForNavigationAction:(WKNavigationAction *)action
decisionHandler:(void (^)(WKNavigationActionPolicy))decide {
    NSURL *url = action.request.URL;
    NSURL *document = self.files.documentURL;
    BOOL allowed = action.targetFrame.mainFrame &&
        ((!self.ready && [url isEqual:document]) ||
         [url.absoluteString hasPrefix:[document.absoluteString stringByAppendingString:@"#"]]);
    decide(allowed ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
    // Never replace the preview with an external page. Route explicit
    // clicks after WebKit finishes the callback, as opening a tab tears down this view.
    if (allowed || !url || !action.targetFrame.mainFrame ||
        action.navigationType != WKNavigationTypeLinkActivated) return;
    __weak LTDocumentPreview *weakView = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        LTDocumentPreview *preview = weakView;
        if (preview.window) [preview.previewTarget previewView:preview openURL:url];
    });
}

- (void)scrollToFragment:(id)fragment {
    if (!self.installed || self.rendering) {
        self.pendingFragment = fragment;
        return;
    }
    self.pendingFragment = nil;
    [self callAsyncJavaScript:@"(typeof id === 'number' ? document.body.querySelectorAll(':scope > :is(h1,h2,h3,h4,h5,h6)')[id] : (document.getElementById(id) || document.getElementsByName(id)[0]))?.scrollIntoView()"
                    arguments:@{@"id":fragment} inFrame:nil inContentWorld:WKContentWorld.defaultClientWorld
            completionHandler:nil];
}

- (NSString *)resource:(NSString *)name {
    NSString *path = [[NSBundle bundleForClass:self.class] pathForResource:name ofType:@"gz"];
    if (!path) return nil;
    gzFile file = gzopen(path.fileSystemRepresentation, "rb");
    if (!file) return nil;
    NSMutableData *data = [NSMutableData data];
    char buffer[8192];
    int count;
    while ((count = gzread(file, buffer, sizeof(buffer))) > 0) [data appendBytes:buffer length:count];
    int result = gzclose(file);
    if (count < 0 || result != Z_OK) return nil;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

- (void)showError {
    if (self.errorLabel) return;
    NSTextField *label = [NSTextField wrappingLabelWithString:self.errorMessage];
    label.frame = NSInsetRect(self.bounds, 24, 24);
    label.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self addSubview:label];
    self.errorLabel = label;
}

- (void)webView:(WKWebView *)view didFinishNavigation:(WKNavigation *)navigation {
    self.ready = YES;
    [self renderLatest];
}

// The host intercepts Escape before WebKit. Consume it only when a table
// is open, leaving ordinary preview dismissal synchronous.
- (NSNumber *)dismissTable {
    if (!self.files.tableOpen) return nil;
    [self callAsyncJavaScript:@"globalThis.closePreviewTable()" arguments:@{} inFrame:nil
               inContentWorld:WKContentWorld.defaultClientWorld completionHandler:nil];
    return @YES;
}

- (void)updateControlLabels:(NSArray<NSString *> *)labels {
    if (!self.markdown) return;
    self.controlLabels = labels;
    if (self.installed || self.rendering) {
        [self callAsyncJavaScript:@"globalThis.setControlLabels?.(labels)" arguments:@{@"labels": labels}
                         inFrame:nil inContentWorld:WKContentWorld.defaultClientWorld completionHandler:nil];
    }
}

- (void)updatePreview:(NSDictionary *)options {
    if (!options) { [self showError]; return; }
    self.files.images = options[@"images"];
    self.source = options[@"source"];
    [self renderLatest];
}

// Install the libraries once per view. While WebKit is busy, retain only
// the newest pending revision instead of enqueuing every edit over IPC.
- (void)renderLatest {
    if (!self.ready || !self.source || self.rendering) return;
    NSString *script = @"globalThis.renderPreview(source)";
    NSMutableDictionary *arguments = [@{@"source": self.source} mutableCopy];
    if (!self.installed) {
        NSString *marked = self.markdown ? [self resource:@"markdown.js"] : @"";
        BOOL svg = [self.files.format isEqualToString:@"svg"];
        BOOL diagram = [self.files.format isEqualToString:@"mermaid"];
        NSString *purify = svg || diagram ? @"" : [self resource:@"purify.js"];
        NSString *render = [self resource:@"render.js"];
        NSString *css = self.markdown ? [self resource:@"markdown.css"] : @"";
        NSString *controls = self.markdown ? [self resource:@"markdown_controls.js"] : @"";
        if (!marked || !purify || !render || !css || !controls) { [self showError]; return; }
        arguments[@"stylesheet"] = self.markdown ? css : NSNull.null;
        if (self.markdown) arguments[@"controlLabels"] = self.controlLabels;
        arguments[@"svg"] = @(svg);
        arguments[@"diagram"] = @(diagram);
        if (svg) arguments[@"imageError"] = self.errorMessage;
        script = [@[marked, purify, controls, @"globalThis.renderPreview = (source) => {\n", render,
                    @"}", script] componentsJoinedByString:@"\n;\n"];
    }
    self.rendering = YES;
    self.source = nil;
    __weak typeof(self) weakView = self;
    [self callAsyncJavaScript:script arguments:arguments inFrame:nil inContentWorld:WKContentWorld.defaultClientWorld
            completionHandler:^(id result, NSError *error) {
        LTDocumentPreview *preview = weakView;
        preview.rendering = NO;
        preview.installed = !error;
        if (error) [preview showError];
        else [preview.errorLabel removeFromSuperview];
        [preview renderLatest];
        if (!error && preview.pendingFragment) [preview scrollToFragment:preview.pendingFragment];
    }];
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView { [self showError]; }
- (void)webView:(WKWebView *)view didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    if (error.code != NSURLErrorCancelled) [self showError];
}
- (void)webView:(WKWebView *)view didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    if (error.code != NSURLErrorCancelled) [self showError];
}
@end
