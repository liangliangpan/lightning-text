// Both lazy WebKit bundles register their own drag destinations. Give the
// editor window first refusal on local files and folders, leaving all other drops to WebKit.
// Check once on entry rather than inspecting the filesystem on mouse moves.
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    NSView *root = self.window.contentView;
    _fileDrag = root != self && [root respondsToSelector:@selector(draggingEntered:)] &&
        [root draggingEntered:sender] == NSDragOperationCopy;
    return _fileDrag ? NSDragOperationCopy : [super draggingEntered:sender];
}

- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
    return _fileDrag ? (sender.draggingSourceOperationMask & NSDragOperationCopy) : [super draggingUpdated:sender];
}

- (void)draggingExited:(id<NSDraggingInfo>)sender {
    if (!_fileDrag) [super draggingExited:sender];
    _fileDrag = NO;
}

- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender {
    return _fileDrag || [super prepareForDragOperation:sender];
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    return _fileDrag ? [self.window.contentView performDragOperation:sender] : [super performDragOperation:sender];
}

- (void)concludeDragOperation:(id<NSDraggingInfo>)sender {
    if (!_fileDrag) [super concludeDragOperation:sender];
    _fileDrag = NO;
}
