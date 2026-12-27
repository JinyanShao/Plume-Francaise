#import "PlumeCandidateWindow.h"
#import "ConversionEngine.h"
#import <InputMethodKit/InputMethodKit.h>
#import <QuartzCore/QuartzCore.h>

static CGFloat MeasureLabelWidth(NSString *text, NSFont *font) {
    if (text.length == 0)
        return 0.0;
    // NSTextField labelWithString: adds ~2pt horizontal cell padding on each side;
    // adding 8pt prevents short words like "au" from truncating to "...".
    return ceil([text sizeWithAttributes:@{ NSFontAttributeName : font }].width) + 8.0;
}

static NSWindowCollectionBehavior PlumePanelCollectionBehavior(void) {
    return NSWindowCollectionBehaviorCanJoinAllSpaces |
           NSWindowCollectionBehaviorFullScreenAuxiliary |
           NSWindowCollectionBehaviorTransient |
           NSWindowCollectionBehaviorIgnoresCycle;
}

static void ConfigureGlassView(NSVisualEffectView *view, CGFloat cornerRadius) {
    view.material = NSVisualEffectMaterialPopover;
    view.state = NSVisualEffectStateActive;
    view.wantsLayer = YES;
    view.layer.cornerRadius = cornerRadius;
    if (@available(macOS 10.15, *)) {
        view.layer.cornerCurve = kCACornerCurveContinuous;
    }
    view.layer.masksToBounds = YES;
    view.layer.borderWidth = 0.0;
}

static void EnsureAgentUnhiddenWithoutActivation(void) {
    // If LaunchServices started the IME hidden (e.g. login/-j) or the user invoked Hide Others,
    // AppKit refuses to map NSPanel windows onscreen until unhideWithoutActivation is called.
    if (NSApp && NSApp.isHidden) {
        [NSApp unhideWithoutActivation];
    }
}

static BOOL IsRunningHeadlessTest(void) {
    return NSClassFromString(@"XCTestCase") != nil;
}

static BOOL HasValidCaretRect(NSRect r) {
    if (!isfinite(r.origin.x) || !isfinite(r.origin.y) ||
        !isfinite(r.size.width) || !isfinite(r.size.height)) {
        return NO;
    }
    if (r.size.height <= 0 || r.size.height >= 400) {
        return NO;
    }
    if (r.origin.x == 0 && r.origin.y == 0) {
        return NO;
    }
    return !NSEqualRects(r, NSZeroRect);
}

static NSRect sLastValidCaretRect = NSZeroRect;
static __weak id sLastCaretClient = nil;
static NSUInteger sLastSelectedLocation = NSNotFound;
static CFAbsoluteTime sLastCaretTimestamp = 0;

static NSWindowLevel WindowLevelForClient(id client) {
    NSInteger level = NSPopUpMenuWindowLevel;
    if (client && [client respondsToSelector:@selector(windowLevel)]) {
        @try {
            CGWindowLevel clientLevel = [(id<IMKTextInput>)client windowLevel];
            if ((NSInteger)clientLevel + 1 > level) {
                level = (NSInteger)clientLevel + 1;
            }
        } @catch (NSException *ignored) {
        }
    }
    return level;
}

@interface PlumeRoundedFillView : NSView
@property(nonatomic, strong) NSColor *fillColor;
@property(nonatomic, assign) CGFloat cornerRadius;
@end

@implementation PlumeRoundedFillView
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    if (self.fillColor) {
        [self.fillColor setFill];
        [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:self.cornerRadius yRadius:self.cornerRadius] fill];
    }
}
@end

@interface PlumeScrollableEffectView : NSVisualEffectView
@property(nonatomic, copy) void (^onScrollPageDelta)(NSInteger delta);
@property(nonatomic, assign) NSTimeInterval lastScrollTime;
@end

@implementation PlumeScrollableEffectView
- (void)scrollWheel:(NSEvent *)event {
    if (!self.onScrollPageDelta) {
        [super scrollWheel:event];
        return;
    }
    CGFloat dy = event.scrollingDeltaY;
    if (fabs(dy) < 2.0)
        return;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - self.lastScrollTime < 0.18)
        return;
    self.lastScrollTime = now;
    self.onScrollPageDelta(dy < 0 ? 1 : -1);
}
@end

static NSScreen *ScreenForRect(NSRect rect) {
    for (NSScreen *s in NSScreen.screens) {
        if (NSIntersectsRect(s.frame, rect) || NSPointInRect(rect.origin, s.frame)) {
            return s;
        }
    }
    return [NSScreen mainScreen] ?: NSScreen.screens.firstObject;
}

static NSRect CaretRectForClient(id client, BOOL hasMarkedTextHint) {
    NSRect caretRect = NSZeroRect;
    NSRange markedRange = NSMakeRange(NSNotFound, 0);
    NSRange selectedRange = NSMakeRange(NSNotFound, 0);

    if (hasMarkedTextHint) {
        if (client && [client respondsToSelector:@selector(attributesForCharacterIndex:lineHeightRectangle:)]) {
            @try {
                [client attributesForCharacterIndex:0 lineHeightRectangle:&caretRect];
            } @catch (NSException *ignored) {
                caretRect = NSZeroRect;
            }
        }
        if (!HasValidCaretRect(caretRect)) {
            if (client && [client respondsToSelector:@selector(markedRange)]) {
                @try {
                    markedRange = [client markedRange];
                } @catch (NSException *ignored) {
                    markedRange = NSMakeRange(NSNotFound, 0);
                }
            }
            if (client && [client respondsToSelector:@selector(firstRectForCharacterRange:actualRange:)]) {
                NSUInteger queryIdx = (markedRange.location != NSNotFound) ? markedRange.location : 0;
                @try {
                    caretRect = [client firstRectForCharacterRange:NSMakeRange(queryIdx, 0) actualRange:NULL];
                } @catch (NSException *ignored) {
                    caretRect = NSZeroRect;
                }
            }
        }
    } else {
        if (client && [client respondsToSelector:@selector(selectedRange)]) {
            @try {
                selectedRange = [client selectedRange];
            } @catch (NSException *ignored) {
                selectedRange = NSMakeRange(NSNotFound, 0);
            }
        }
        // When showing post-commit UI (grammar pill), markedText is empty: query selectedRange.location
        // first, then fall back to index 0 for attributesForCharacterIndex: per IMKInputSession.h.
        if (selectedRange.location != NSNotFound && client && [client respondsToSelector:@selector(firstRectForCharacterRange:actualRange:)]) {
            @try {
                caretRect = [client firstRectForCharacterRange:NSMakeRange(selectedRange.location, 0) actualRange:NULL];
            } @catch (NSException *ignored) {
                caretRect = NSZeroRect;
            }
        }
        if (!HasValidCaretRect(caretRect) &&
            client && [client respondsToSelector:@selector(attributesForCharacterIndex:lineHeightRectangle:)]) {
            @try {
                [client attributesForCharacterIndex:0 lineHeightRectangle:&caretRect];
            } @catch (NSException *ignored) {
                caretRect = NSZeroRect;
            }
        }
        if (!HasValidCaretRect(caretRect) &&
            sLastCaretClient == client &&
            sLastSelectedLocation == selectedRange.location &&
            (CFAbsoluteTimeGetCurrent() - sLastCaretTimestamp) < 2.0 &&
            HasValidCaretRect(sLastValidCaretRect)) {
            caretRect = sLastValidCaretRect;
        }
    }

    if (HasValidCaretRect(caretRect)) {
        sLastValidCaretRect = caretRect;
        sLastCaretClient = client;
        sLastSelectedLocation = selectedRange.location;
        sLastCaretTimestamp = CFAbsoluteTimeGetCurrent();
        return caretRect;
    }

    NSPoint mouse = [NSEvent mouseLocation];
    NSScreen *screen = ScreenForRect(NSMakeRect(mouse.x, mouse.y, 1, 1));
    NSRect vis = screen ? screen.visibleFrame : NSMakeRect(0, 0, 1280, 800);
    CGFloat x = MIN(MAX(mouse.x, NSMinX(vis) + 20), NSMaxX(vis) - 200);
    CGFloat y = MIN(MAX(mouse.y, NSMinY(vis) + 60), NSMaxY(vis) - 40);
    return NSMakeRect(x, y, 2, 18);
}

static NSPoint PositionWindowNearCaret(NSRect caretRect, NSSize windowSize) {
    NSScreen *screen = ScreenForRect(caretRect);
    NSRect vis = screen ? screen.visibleFrame : NSMakeRect(0, 0, 1280, 800);
    CGFloat x = caretRect.origin.x;
    if (x + windowSize.width > NSMaxX(vis) - 8) {
        x = NSMaxX(vis) - windowSize.width - 8;
    }
    if (x < NSMinX(vis) + 8) {
        x = NSMinX(vis) + 8;
    }

    CGFloat y = caretRect.origin.y - windowSize.height - 4;
    if (y < NSMinY(vis) + 4) {
        y = NSMaxY(caretRect) + 4;
        if (y + windowSize.height > NSMaxY(vis) - 4) {
            y = NSMaxY(vis) - windowSize.height - 4;
        }
    }
    return NSMakePoint(x, y);
}

#pragma mark - PlumeCandidateRowView

@interface PlumeCandidateRowView : NSView

@property(nonatomic, copy) NSString *rawCandidate;
@property(nonatomic, copy) void (^onClick)(NSString *rawCandidate);
@property(nonatomic, assign) BOOL selected;
@property(nonatomic, assign) BOOL hovered;

@end

@implementation PlumeCandidateRowView

- (BOOL)acceptsFirstMouse:(NSEvent *)event {
    return YES;
}

- (BOOL)shouldDelayWindowOrderingForEvent:(NSEvent *)event {
    return NO;
}

- (NSView *)hitTest:(NSPoint)point {
    NSPoint local = [self convertPoint:point fromView:self.superview];
    return NSPointInRect(local, self.bounds) ? self : nil;
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *area in self.trackingAreas) {
        [self removeTrackingArea:area];
    }
    NSTrackingArea *ta = [[NSTrackingArea alloc] initWithRect:self.bounds
                                                     options:(NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingAssumeInside)
                                                       owner:self
                                                    userInfo:nil];
    [self addTrackingArea:ta];
}

- (void)mouseEntered:(NSEvent *)event {
    self.hovered = YES;
    [self setNeedsDisplay:YES];
}

- (void)mouseExited:(NSEvent *)event {
    self.hovered = NO;
    [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)event {
    self.hovered = YES;
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)event {
    BOOL inside = YES;
    if (event) {
        NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
        inside = NSPointInRect(pt, self.bounds);
    }
    if (inside && self.onClick && self.rawCandidate.length > 0) {
        self.onClick(self.rawCandidate);
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    if (self.selected) {
        [[NSColor controlAccentColor] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 4, 1) xRadius:6 yRadius:6] fill];
    } else if (self.hovered) {
        [[[NSColor labelColor] colorWithAlphaComponent:0.08] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 4, 1) xRadius:6 yRadius:6] fill];
    }
}

@end

#pragma mark - PlumeCandidatePanel

@implementation PlumeCandidatePanel {
    NSPanel *_panel;
    PlumeScrollableEffectView *_bgView;
    BOOL _panelVisible;
}

+ (instancetype)sharedPanel {
    static PlumeCandidatePanel *panel = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        panel = [[PlumeCandidatePanel alloc] init];
    });
    return panel;
}

- (void)pagePrevClicked:(id)sender {
    if (self.onPageDelta) {
        self.onPageDelta(-1);
    }
}

- (void)pageNextClicked:(id)sender {
    if (self.onPageDelta) {
        self.onPageDelta(1);
    }
}

- (void)ensurePanelCreated {
    if (_panel || IsRunningHeadlessTest())
        return;
    _panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 220, 40)
                                        styleMask:(NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel)
                                          backing:NSBackingStoreBuffered
                                            defer:NO];
    _panel.level = NSPopUpMenuWindowLevel;
    _panel.worksWhenModal = YES;
    _panel.opaque = NO;
    _panel.backgroundColor = [NSColor clearColor];
    _panel.hasShadow = YES;
    _panel.hidesOnDeactivate = NO;
    _panel.collectionBehavior = PlumePanelCollectionBehavior();

    _bgView = [[PlumeScrollableEffectView alloc] initWithFrame:NSMakeRect(0, 0, 220, 40)];
    __weak __typeof__(self) weakSelf = self;
    _bgView.onScrollPageDelta = ^(NSInteger delta) {
        if (weakSelf.onPageDelta) {
            weakSelf.onPageDelta(delta);
        }
    };
    ConfigureGlassView(_bgView, 10.0);
    _panel.contentView = _bgView;
}

- (BOOL)isPanelVisible {
    return _panelVisible;
}

- (void)hidePanel {
    _panelVisible = NO;
    if (_panel) {
        [_panel orderOut:nil];
    }
}

- (void)showCandidates:(NSArray<NSString *> *)candidates
         selectedIndex:(NSInteger)selectedIndex
            showDigits:(BOOL)showDigits
     autoCommitDefault:(BOOL)autoCommitDefault
             forClient:(id)client {
    if (candidates.count == 0) {
        [self hidePanel];
        return;
    }

    _panelVisible = YES;
    if (IsRunningHeadlessTest()) {
        return;
    }
    [self ensurePanelCreated];

    const NSInteger pageSize = 9;
    NSInteger clampedSelected = MAX(0, MIN(selectedIndex, (NSInteger)candidates.count - 1));
    NSInteger pageStart = (clampedSelected / pageSize) * pageSize;
    NSInteger visibleCount = MIN((NSInteger)candidates.count - pageStart, pageSize);
    BOOL hasPagination = ((NSInteger)candidates.count > pageSize);

    const CGFloat rowHeight = 26.0;
    const CGFloat outerPadV = 4.0;
    const CGFloat footerHeight = hasPagination ? 20.0 : 0.0;
    const CGFloat badgeWidth = showDigits ? 22.0 : 0.0;

    NSFont *wordFont = [NSFont systemFontOfSize:13.5 weight:NSFontWeightRegular];
    NSFont *noteFont = [NSFont systemFontOfSize:11.5 weight:NSFontWeightRegular];
    NSFont *badgeFont = [NSFont monospacedDigitSystemFontOfSize:10.5 weight:NSFontWeightMedium];

    NSMutableArray<NSArray<NSString *> *> *rows = [NSMutableArray arrayWithCapacity:visibleCount];
    CGFloat maxContentWidth = 148.0;

    for (NSInteger i = 0; i < visibleCount; i++) {
        NSString *raw = candidates[pageStart + i];
        NSArray<NSString *> *parts = [raw componentsSeparatedByString:PlumeCandidateAnnotationSeparator];
        NSString *word = parts.firstObject ?: raw;
        NSString *note = (parts.count > 1) ? parts[1] : @"";
        [rows addObject:@[ raw, word, note ]];

        CGFloat wWord = MeasureLabelWidth(word, wordFont);
        CGFloat wNote = note.length > 0 ? MeasureLabelWidth(note, noteFont) : 0.0;
        CGFloat rowW = 10.0 + badgeWidth + wWord + (wNote > 0 ? 12.0 + wNote : 0.0) + 10.0;
        if (rowW > maxContentWidth) {
            maxContentWidth = rowW;
        }
    }

    CGFloat panelWidth = MIN(MAX(ceil(maxContentWidth), 160.0), 460.0);
    CGFloat panelHeight = visibleCount * rowHeight + outerPadV * 2.0 + footerHeight;

    [_bgView.subviews makeObjectsPerformSelector:@selector(removeFromSuperview)];
    _bgView.frame = NSMakeRect(0, 0, panelWidth, panelHeight);

    __weak __typeof__(self) weakSelf = self;
    for (NSInteger i = 0; i < visibleCount; i++) {
        NSArray<NSString *> *row = rows[i];
        NSString *raw = row[0];
        NSString *word = row[1];
        NSString *note = row[2];

        BOOL isSelected = ((pageStart + i) == clampedSelected) && (autoCommitDefault || showDigits);
        CGFloat rowY = panelHeight - outerPadV - (i + 1) * rowHeight;

        PlumeCandidateRowView *rowView = [[PlumeCandidateRowView alloc] initWithFrame:NSMakeRect(0, rowY, panelWidth, rowHeight)];
        rowView.rawCandidate = raw;
        rowView.selected = isSelected;
        rowView.onClick = ^(NSString *clickedRaw) {
            if (weakSelf.onSelectCandidate) {
                weakSelf.onSelectCandidate(clickedRaw);
            }
        };

        CGFloat cursorX = 10.0;
        if (showDigits) {
            PlumeRoundedFillView *badgeBg = [[PlumeRoundedFillView alloc] initWithFrame:NSMakeRect(cursorX, 5.0, 16.0, 16.0)];
            badgeBg.cornerRadius = 4.0;
            badgeBg.fillColor = isSelected
                ? [[NSColor whiteColor] colorWithAlphaComponent:0.22]
                : [[NSColor labelColor] colorWithAlphaComponent:0.07];
            NSTextField *badge = [NSTextField labelWithString:[NSString stringWithFormat:@"%ld", (long)(i + 1)]];
            badge.font = badgeFont;
            badge.alignment = NSTextAlignmentCenter;
            badge.textColor = isSelected ? [NSColor whiteColor] : [NSColor secondaryLabelColor];
            badge.frame = NSMakeRect(0, 0, 16.0, 16.0);
            [badgeBg addSubview:badge];
            [rowView addSubview:badgeBg];
            cursorX += badgeWidth;
        }

        CGFloat measuredWord = MeasureLabelWidth(word, wordFont);
        CGFloat wordWidth = 0.0;
        CGFloat noteWidth = 0.0;
        if (note.length > 0) {
            CGFloat measuredNote = MeasureLabelWidth(note, noteFont);
            CGFloat gap = 8.0;
            CGFloat avail = MAX(80.0, panelWidth - cursorX - 10.0 - gap);
            if (measuredWord + measuredNote <= avail) {
                wordWidth = measuredWord;
                noteWidth = measuredNote;
            } else {
                CGFloat maxWordW = MAX(40.0, floor(avail * 0.56));
                wordWidth = MIN(measuredWord, maxWordW);
                noteWidth = MAX(32.0, avail - wordWidth);
                if (wordWidth + noteWidth > avail) {
                    wordWidth = MAX(40.0, avail - noteWidth);
                }
            }

            NSTextField *noteLabel = [NSTextField labelWithString:note];
            noteLabel.font = noteFont;
            noteLabel.lineBreakMode = NSLineBreakByTruncatingTail;
            noteLabel.alignment = NSTextAlignmentRight;
            noteLabel.textColor = isSelected ? [[NSColor whiteColor] colorWithAlphaComponent:0.88] : [NSColor secondaryLabelColor];
            noteLabel.frame = NSMakeRect(panelWidth - noteWidth - 10.0, 5.0, noteWidth, 16.0);
            [rowView addSubview:noteLabel];
        } else {
            wordWidth = MAX(40.0, panelWidth - cursorX - 10.0);
        }

        NSTextField *wordLabel = [NSTextField labelWithString:word];
        wordLabel.font = wordFont;
        wordLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        wordLabel.textColor = isSelected ? [NSColor whiteColor] : [NSColor labelColor];
        wordLabel.frame = NSMakeRect(cursorX, 4.0, wordWidth, 18.0);
        [rowView addSubview:wordLabel];

        [_bgView addSubview:rowView];
    }

    if (hasPagination) {
        NSInteger totalPages = ((NSInteger)candidates.count + pageSize - 1) / pageSize;
        NSInteger currentPage = (clampedSelected / pageSize) + 1;

        NSButton *prevBtn = [NSButton buttonWithTitle:@"◀" target:self action:@selector(pagePrevClicked:)];
        prevBtn.bordered = NO;
        prevBtn.font = [NSFont systemFontOfSize:10.0 weight:NSFontWeightMedium];
        prevBtn.frame = NSMakeRect(8.0, 2.0, 18.0, 16.0);
        prevBtn.enabled = (currentPage > 1);
        [_bgView addSubview:prevBtn];

        NSButton *nextBtn = [NSButton buttonWithTitle:@"▶" target:self action:@selector(pageNextClicked:)];
        nextBtn.bordered = NO;
        nextBtn.font = [NSFont systemFontOfSize:10.0 weight:NSFontWeightMedium];
        nextBtn.frame = NSMakeRect(panelWidth - 26.0, 2.0, 18.0, 16.0);
        nextBtn.enabled = (currentPage < totalPages);
        [_bgView addSubview:nextBtn];

        NSTextField *pageLabel = [NSTextField labelWithString:[NSString stringWithFormat:@"%ld/%ld  ·  ↑↓", (long)currentPage, (long)totalPages]];
        pageLabel.font = [NSFont systemFontOfSize:10.5 weight:NSFontWeightMedium];
        pageLabel.textColor = [NSColor secondaryLabelColor];
        pageLabel.alignment = NSTextAlignmentCenter;
        pageLabel.frame = NSMakeRect(26.0, 3.0, panelWidth - 52.0, 14.0);
        [_bgView addSubview:pageLabel];
    }

    _panel.level = WindowLevelForClient(client);
    NSRect caretRect = CaretRectForClient(client, YES);
    NSPoint origin = PositionWindowNearCaret(caretRect, NSMakeSize(panelWidth, panelHeight));
    EnsureAgentUnhiddenWithoutActivation();
    [_panel setFrame:NSMakeRect(origin.x, origin.y, panelWidth, panelHeight) display:YES];
    [_panel displayIfNeeded];
    [_panel orderFrontRegardless];
}

@end

#pragma mark - PlumeGrammarPillPanel

@interface PlumeGrammarPillView : NSView
@property(nonatomic, copy) void (^onAccept)(void);
@end

@implementation PlumeGrammarPillView

- (BOOL)acceptsFirstMouse:(NSEvent *)event {
    return YES;
}

- (BOOL)shouldDelayWindowOrderingForEvent:(NSEvent *)event {
    return NO;
}

- (NSView *)hitTest:(NSPoint)point {
    NSPoint local = [self convertPoint:point fromView:self.superview];
    return NSPointInRect(local, self.bounds) ? self : nil;
}

- (void)mouseDown:(NSEvent *)event {
}

- (void)mouseUp:(NSEvent *)event {
    BOOL inside = YES;
    if (event) {
        NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
        inside = NSPointInRect(pt, self.bounds);
    }
    if (inside && self.onAccept) {
        self.onAccept();
    }
}
@end

@implementation PlumeGrammarPillPanel {
    NSPanel *_panel;
    NSVisualEffectView *_bgView;
    BOOL _pillVisible;
    NSUInteger _token;
}

+ (instancetype)sharedPill {
    static PlumeGrammarPillPanel *pill = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        pill = [[PlumeGrammarPillPanel alloc] init];
    });
    return pill;
}

- (void)ensurePillCreated {
    if (_panel || IsRunningHeadlessTest())
        return;
    _panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 220, 28)
                                        styleMask:(NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel)
                                          backing:NSBackingStoreBuffered
                                            defer:NO];
    _panel.level = NSPopUpMenuWindowLevel;
    _panel.worksWhenModal = YES;
    _panel.opaque = NO;
    _panel.backgroundColor = [NSColor clearColor];
    _panel.hasShadow = YES;
    _panel.hidesOnDeactivate = NO;
    _panel.collectionBehavior = PlumePanelCollectionBehavior();

    _bgView = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, 220, 28)];
    ConfigureGlassView(_bgView, 14.0);
    _panel.contentView = _bgView;
}

- (BOOL)isPillVisible {
    return _pillVisible;
}

- (void)hidePill {
    _pillVisible = NO;
    _token++;
    if (_panel) {
        [_panel orderOut:nil];
    }
}

- (void)dismissClicked:(id)sender {
    [self hidePill];
    if (self.onDismiss) {
        self.onDismiss();
    }
}

- (void)showSuggestion:(NSString *)suggestion reason:(NSString *)reason forClient:(id)client {
    if (suggestion.length == 0) {
        [self hidePill];
        return;
    }
    _pillVisible = YES;
    _token++;
    NSUInteger activeToken = _token;

    if (IsRunningHeadlessTest()) {
        return;
    }
    [self ensurePillCreated];

    NSFont *tabFont = [NSFont systemFontOfSize:10.5 weight:NSFontWeightSemibold];
    NSFont *suggFont = [NSFont systemFontOfSize:12.5 weight:NSFontWeightSemibold];
    NSFont *reasonFont = [NSFont systemFontOfSize:11.5 weight:NSFontWeightRegular];

    CGFloat tabW = 48.0;
    CGFloat suggW = MeasureLabelWidth(suggestion, suggFont);
    NSString *reasonText = reason.length > 0 ? [NSString stringWithFormat:@"· %@", reason] : @"";
    CGFloat reasonW = reasonText.length > 0 ? MeasureLabelWidth(reasonText, reasonFont) : 0.0;

    CGFloat totalW = MIN(MAX(8.0 + tabW + 8.0 + suggW + (reasonW > 0 ? 4.0 + reasonW : 0.0) + 26.0, 140.0), 440.0);
    CGFloat pillH = 28.0;

    [_bgView.subviews makeObjectsPerformSelector:@selector(removeFromSuperview)];
    _bgView.frame = NSMakeRect(0, 0, totalW, pillH);

    __weak __typeof__(self) weakSelf = self;
    PlumeGrammarPillView *clickArea = [[PlumeGrammarPillView alloc] initWithFrame:NSMakeRect(0, 0, totalW - 22.0, pillH)];
    clickArea.onAccept = ^{
        [weakSelf hidePill];
        if (weakSelf.onAccept) {
            weakSelf.onAccept();
        }
    };

    PlumeRoundedFillView *tabBg = [[PlumeRoundedFillView alloc] initWithFrame:NSMakeRect(8.0, 5.0, tabW, 18.0)];
    tabBg.cornerRadius = 6.0;
    tabBg.fillColor = [[NSColor controlAccentColor] colorWithAlphaComponent:0.14];
    NSTextField *tabBadge = [NSTextField labelWithString:@"Tab ⇥"];
    tabBadge.font = tabFont;
    tabBadge.alignment = NSTextAlignmentCenter;
    tabBadge.textColor = [NSColor controlAccentColor];
    tabBadge.frame = NSMakeRect(0, 0, tabW, 18.0);
    [tabBg addSubview:tabBadge];
    [clickArea addSubview:tabBg];

    CGFloat x = 8.0 + tabW + 8.0;
    CGFloat maxSuggW = MIN(suggW, MAX(24.0, totalW - x - 26.0));
    NSTextField *suggLabel = [NSTextField labelWithString:suggestion];
    suggLabel.font = suggFont;
    suggLabel.textColor = [NSColor labelColor];
    suggLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    suggLabel.frame = NSMakeRect(x, 5.0, maxSuggW, 18.0);
    [clickArea addSubview:suggLabel];
    x += maxSuggW + 4.0;

    if (reasonText.length > 0 && x < totalW - 36.0) {
        NSTextField *reasonLabel = [NSTextField labelWithString:reasonText];
        reasonLabel.font = reasonFont;
        reasonLabel.textColor = [NSColor secondaryLabelColor];
        reasonLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        reasonLabel.frame = NSMakeRect(x, 6.0, totalW - x - 24.0, 16.0);
        [clickArea addSubview:reasonLabel];
    }

    [_bgView addSubview:clickArea];

    NSButton *closeBtn = [NSButton buttonWithTitle:@"×" target:self action:@selector(dismissClicked:)];
    closeBtn.bordered = NO;
    closeBtn.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
    closeBtn.frame = NSMakeRect(totalW - 22.0, 4.0, 18.0, 20.0);
    [_bgView addSubview:closeBtn];

    _panel.level = WindowLevelForClient(client);
    NSRect caretRect = CaretRectForClient(client, NO);
    NSPoint origin = PositionWindowNearCaret(caretRect, NSMakeSize(totalW, pillH));
    EnsureAgentUnhiddenWithoutActivation();
    [_panel setFrame:NSMakeRect(origin.x, origin.y, totalW, pillH) display:YES];
    [_panel displayIfNeeded];
    [_panel orderFrontRegardless];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong __typeof__(weakSelf) strongSelf = weakSelf;
        if (strongSelf && strongSelf->_token == activeToken && strongSelf->_pillVisible) {
            [strongSelf hidePill];
            if (strongSelf.onDismiss) {
                strongSelf.onDismiss();
            }
        }
    });
}

@end
