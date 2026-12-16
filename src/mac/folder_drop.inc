// Both lazy WebKit bundles register their own drag destinations. Give the
// editor window first refusal on folders, leaving all other drops to WebKit.
// Check once on entry rather than inspecting the filesystem on mouse moves.
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    NSView *root = self.window.contentView;
    _folderDrag = root != self && [root respondsToSelector:@selector(draggingEntered:)] &&
        [root draggingEntered:sender] == NSDragOperationCopy;
    return _folderDrag ? NSDragOperationCopy : [super draggingEntered:sender];
}

- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
    return _folderDrag ? (sender.draggingSourceOperationMask & NSDragOperationCopy) : [super draggingUpdated:sender];
}

- (void)draggingExited:(id<NSDraggingInfo>)sender {
    if (!_folderDrag) [super draggingExited:sender];
    _folderDrag = NO;
}

- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender {
    return _folderDrag || [super prepareForDragOperation:sender];
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    return _folderDrag ? [self.window.contentView performDragOperation:sender] : [super performDragOperation:sender];
}

- (void)concludeDragOperation:(id<NSDraggingInfo>)sender {
    if (!_folderDrag) [super concludeDragOperation:sender];
    _folderDrag = NO;
}
