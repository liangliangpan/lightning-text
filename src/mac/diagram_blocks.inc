// Shared by the two optional WebKit bundles. Only the signed AI Hub and
// Markdown previews get this handler. Documents never supply executable JS.
static void LTInstallGraphics(WKWebViewConfiguration *config, WKContentWorld *world,
                              id<WKScriptMessageHandlerWithReply> handler) {
    NSURL *url = [NSBundle.mainBundle URLForResource:@"diagram_blocks" withExtension:@"js"];
    NSString *source = [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:nil];
    if (!source) return;
    WKUserContentController *controller = config.userContentController;
    [controller addScriptMessageHandlerWithReply:handler contentWorld:world name:@"ltMermaid"];
    [controller addUserScript:[[WKUserScript alloc] initWithSource:source
        injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES inContentWorld:world]];
}

// Keep the full parser out of both application JS worlds. Render to text,
// with no diagram bindings, navigation or access to AI Hub's native bridge.
static void LTRenderDiagram(WKScriptMessage *message, void (^reply)(id, NSString *)) {
    NSDictionary *request = message.body;
    if (!message.frameInfo.isMainFrame || ![request isKindOfClass:NSDictionary.class] ||
        ![request[@"source"] isKindOfClass:NSString.class] || [request[@"source"] length] > 50000) {
        reply(nil, @"INVALID_DIAGRAM");
        return;
    }
    static WKContentWorld *engine;
    if (!engine) engine = [WKContentWorld worldWithName:@"LightningTextMermaid"];
    __weak WKWebView *weakView = message.webView;
    NSDictionary *args = @{@"source":request[@"source"], @"dark":@([request[@"dark"] isEqual:@YES])};
    void (^render)(NSString *) = ^(NSString *library) {
        WKWebView *view = weakView;
        if (!view || !library) { reply(nil, @"MERMAID_UNAVAILABLE"); return; }
        NSString *script = [library stringByAppendingString:
            @"\n;globalThis.mermaid.initialize({startOnLoad:false,securityLevel:'strict',"
             "theme:dark?'dark':'default',maxTextSize:50000,maxEdges:500});"
             "try { const result=await globalThis.mermaid.render('chart',source);"
             "return result.svg.length<=4194304 ? result.svg : ''; } catch { return ''; }"];
        [view callAsyncJavaScript:script arguments:args inFrame:nil inContentWorld:engine
            completionHandler:^(id value, NSError *error) {
                if (error || ![value isKindOfClass:NSString.class]) reply(nil, @"INVALID_DIAGRAM");
                else reply(value, nil);
            }];
    };
    if (![request[@"load"] isEqual:@YES]) { render(@""); return; }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSURL *url = [NSBundle.mainBundle URLForResource:@"mermaid.min.js" withExtension:@"xz"];
        NSData *packed = url ? [NSData dataWithContentsOfURL:url] : nil;
        NSData *data = [packed decompressedDataUsingAlgorithm:NSDataCompressionAlgorithmLZMA error:nil];
        NSString *source = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{ render(source); });
    });
}
