#import <Cocoa/Cocoa.h>
#import <QuickLookUI/QuickLookUI.h>
#import <WebKit/WebKit.h>
#include <sys/stat.h>

@interface _WKInspector : NSObject
- (void)show;
@end

@interface WKWebView (AWInspector)
@property (nonatomic, readonly) _WKInspector *_inspector;
@end

static const CGFloat kDefaultWindowSize = 896;
static const CGFloat kMinWindowWidth = 160;
static const CGFloat kMinWindowHeight = 103;
static const CGFloat kFitWindowMinHeight = 0;
static const CGFloat kCompactWindowWidth = 560;
static const CGFloat kMenuIconSize = 18;

static const CGFloat kDefaultGlassCornerRadius = 26;

@interface AWPreviewItem : NSObject <QLPreviewItem>
@property (strong) NSURL *previewItemURL;
@end

@implementation AWPreviewItem
@end

@interface AWWindow : NSWindow <QLPreviewPanelDataSource>
@property (strong) NSArray<AWPreviewItem *> *previewItems;
@end

@implementation AWWindow
- (BOOL)hasKeyAppearance { return YES; }
- (BOOL)acceptsPreviewPanelControl:(QLPreviewPanel *)panel { return self.previewItems.count > 0; }
- (void)beginPreviewPanelControl:(QLPreviewPanel *)panel { panel.dataSource = self; }
- (void)endPreviewPanelControl:(QLPreviewPanel *)panel { panel.dataSource = nil; }
- (NSInteger)numberOfPreviewItemsInPreviewPanel:(QLPreviewPanel *)panel { return self.previewItems.count; }
- (id<QLPreviewItem>)previewPanel:(QLPreviewPanel *)panel previewItemAtIndex:(NSInteger)index {
    return index >= 0 && index < self.previewItems.count ? self.previewItems[index] : nil;
}
@end

@interface AWApp : NSObject <NSApplicationDelegate, NSWindowDelegate, WKScriptMessageHandlerWithReply, WKUIDelegate, WKNavigationDelegate, WKDownloadDelegate, NSDraggingSource>
@property (strong) AWWindow *window;
@property (strong) WKWebView *webView;
@property (strong) NSGlassEffectView *glass;
@property CGFloat glassCornerRadius;
@property (strong) AWWindow *sidebarWindow;
@property (strong) WKWebView *sidebarWebView;
@property (strong) NSGlassEffectView *sidebarGlass;
@property (copy) NSString *sidebarFrame;
@property (copy) NSString *fileDragPath;
@property BOOL fileDragActive;
@property (copy) NSArray<NSPasteboardType> *webDropTypes;
@end

static NSString *AgentBaseName(NSString *name) {
    NSString *lower = name.lowercaseString;
    NSRange dash = [lower rangeOfString:@"-" options:NSBackwardsSearch];
    if (dash.location == NSNotFound) return lower;
    NSString *suffix = [lower substringFromIndex:dash.location + 1];
    if (suffix.length == 0) return lower;
    NSCharacterSet *nonDigits = NSCharacterSet.decimalDigitCharacterSet.invertedSet;
    if ([suffix rangeOfCharacterFromSet:nonDigits].location != NSNotFound) return lower;
    return [lower substringToIndex:dash.location];
}

static NSString *ArrowKey(unichar key) {
    return [NSString stringWithCharacters:&key length:1];
}

static NSImage *MenuImage(NSImage *image) {
    image.size = NSMakeSize(kMenuIconSize, kMenuIconSize);
    return image;
}

static NSImage *RgbaImage(NSArray<NSNumber *> *rgba) {
    NSInteger side = (NSInteger)sqrt(rgba.count / 4);
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL pixelsWide:side pixelsHigh:side bitsPerSample:8 samplesPerPixel:4
        hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace
        bitmapFormat:NSBitmapFormatAlphaNonpremultiplied bytesPerRow:side * 4 bitsPerPixel:32];
    unsigned char *data = rep.bitmapData;
    for (NSUInteger i = 0; i < (NSUInteger)(side * side * 4); i++) data[i] = rgba[i].unsignedCharValue;
    NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize(side, side)];
    [image addRepresentation:rep];
    return MenuImage(image);
}

@implementation AWApp

#pragma mark Menus

- (NSMenuItem *)item:(NSString *)title payload:(NSDictionary *)payload key:(NSString *)key mods:(NSEventModifierFlags)mods {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:@selector(menuAction:) keyEquivalent:key ?: @""];
    item.keyEquivalentModifierMask = mods;
    item.target = self;
    item.representedObject = payload;
    return item;
}

- (NSMenuItem *)action:(NSString *)action title:(NSString *)title key:(NSString *)key mods:(NSEventModifierFlags)mods {
    return [self item:title payload:@{ @"action": action } key:key mods:mods];
}

- (NSMenuItem *)submenu:(NSString *)title items:(NSArray<NSMenuItem *> *)items {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:title];
    menu.autoenablesItems = NO;
    for (NSMenuItem *item in items) [menu addItem:item];
    NSMenuItem *holder = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
    holder.submenu = menu;
    return holder;
}

- (void)setImage:(NSImage *)image on:(NSMenuItem *)item {
    item.image = image;
    if (@available(macOS 27.0, *)) item.preferredImageVisibility = NSMenuItemImageVisibilityVisible;
}

- (void)popUp:(NSArray<NSMenuItem *> *)items at:(NSDictionary *)payload {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@""];
    menu.autoenablesItems = NO;
    for (NSMenuItem *item in items) [menu addItem:item];
    NSView *view = [payload[@"sidebarWindow"] boolValue] ? self.sidebarWebView : self.webView;
    CGFloat x = [payload[@"x"] doubleValue];
    CGFloat y = [payload[@"y"] doubleValue];
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(x, view.isFlipped ? y : view.bounds.size.height - y) inView:view];
}

- (void)dispatchMenuAction:(NSDictionary *)payload {
    NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    NSString *detail = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    NSString *script = [NSString stringWithFormat:@"window.dispatchEvent(new CustomEvent('native-menu-action', { detail: %@ }));", detail];
    [self.webView evaluateJavaScript:script completionHandler:nil];
}

- (void)menuAction:(NSMenuItem *)sender {
    [self dispatchMenuAction:sender.representedObject];
}

- (void)pasteAsFile:(id)sender {
    NSPasteboard *pasteboard = NSPasteboard.generalPasteboard;
    if ([pasteboard availableTypeFromArray:@[NSPasteboardTypeFileURL, NSPasteboardTypeTIFF, NSPasteboardTypePNG]]) {
        [NSApp sendAction:@selector(paste:) to:nil from:sender];
        return;
    }
    NSString *text = [pasteboard stringForType:NSPasteboardTypeString];
    if (text.length) [self dispatchMenuAction:@{ @"action": @"pasteAsFile", @"text": text }];
}

- (void)showTimelineHeaderMenu:(NSDictionary *)p {
    BOOL active = [p[@"sessionActive"] boolValue];
    NSDictionary *icons = p[@"agentIcons"] ?: @{};
    NSMenuItem *(^agentItem)(NSString *, NSString *) = ^NSMenuItem *(NSString *mode, NSString *agent) {
        NSMenuItem *item = [self item:agent payload:@{ @"action": @"agent", @"mode": mode, @"agent": agent } key:nil mods:0];
        NSArray *rgba = icons[AgentBaseName(agent)];
        [self setImage:(rgba ? RgbaImage(rgba) : MenuImage([NSImage imageNamed:NSImageNameUser])) on:item];
        return item;
    };
    NSMutableArray *add = [NSMutableArray array];
    for (NSString *agent in p[@"addAgents"]) [add addObject:agentItem(@"add", agent)];
    NSMutableArray *remove = [NSMutableArray array];
    for (NSString *agent in p[@"removeAgents"]) [remove addObject:agentItem(@"remove", agent)];
    NSMenuItem *addMenu = [self submenu:@"Add Agent" items:add];
    addMenu.enabled = active && add.count > 0;
    [self setImage:MenuImage([NSImage imageNamed:NSImageNameAddTemplate]) on:addMenu];
    NSMenuItem *removeMenu = [self submenu:@"Remove Agent" items:remove];
    removeMenu.enabled = active && remove.count > 0;
    [self setImage:MenuImage([NSImage imageNamed:NSImageNameRemoveTemplate]) on:removeMenu];
    NSMutableArray *panes = [NSMutableArray array];
    NSMenuItem *terminalPane = [self item:@"terminal" payload:@{ @"action": @"openPane", @"target": @"terminal" } key:@"t" mods:NSEventModifierFlagCommand];
    [self setImage:MenuImage([NSImage imageWithSystemSymbolName:@"terminal" accessibilityDescription:nil]) on:terminalPane];
    [panes addObject:terminalPane];
    for (NSString *agent in p[@"removeAgents"]) {
        NSMenuItem *item = [self item:agent payload:@{ @"action": @"openPane", @"target": agent } key:nil mods:0];
        NSArray *rgba = icons[AgentBaseName(agent)];
        [self setImage:(rgba ? RgbaImage(rgba) : MenuImage([NSImage imageNamed:NSImageNameUser])) on:item];
        [panes addObject:item];
    }
    NSMenuItem *paneMenu = [self submenu:@"tmux pane" items:panes];
    paneMenu.enabled = active;
    [self setImage:MenuImage([NSImage imageWithSystemSymbolName:@"terminal" accessibilityDescription:nil]) on:paneMenu];
    NSMutableArray *trees = [NSMutableArray array];
    for (NSDictionary *tree in p[@"worktrees"]) {
        NSMenuItem *item = [self item:tree[@"branch"] payload:@{ @"action": @"gitTree", @"tree": tree[@"path"] } key:nil mods:0];
        item.state = [tree[@"path"] isEqualToString:p[@"gitTree"]] ? NSControlStateValueOn : NSControlStateValueOff;
        [trees addObject:item];
    }
    NSMutableArray *repositories = [NSMutableArray array];
    for (NSDictionary *repo in p[@"repositories"]) {
        NSString *path = repo[@"path"];
        NSMenuItem *item = [self item:(path.length ? path : @"Root") payload:@{ @"action": @"gitRepository", @"repo": path } key:nil mods:0];
        item.state = [path isEqualToString:p[@"gitRepository"]] ? NSControlStateValueOn : NSControlStateValueOff;
        [repositories addObject:item];
    }
    NSMenuItem *repositoryMenu = [self submenu:@"Repository" items:repositories];
    repositoryMenu.enabled = repositories.count > 1;
    NSMenuItem *treeMenu = [self submenu:@"Worktree" items:trees];
    treeMenu.enabled = trees.count > 1;
    [self setImage:MenuImage([NSImage imageWithSystemSymbolName:@"arrow.triangle.branch" accessibilityDescription:nil]) on:treeMenu];

    NSEventModifierFlags cmd = NSEventModifierFlagCommand, opt = NSEventModifierFlagOption;
    NSMenuItem *follow = [self action:@"gitFollow" title:@"Follow changes" key:nil mods:0];
    follow.state = [p[@"gitFollow"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
    follow.enabled = repositories.count > 0;
    NSMenuItem *pin = [self action:@"gitPin" title:@"Pin changes" key:@"p" mods:cmd | NSEventModifierFlagShift];
    pin.state = [p[@"gitSummaryPinned"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
    pin.enabled = trees.count > 0;

    NSMenuItem *shell = [self action:@"openShell" title:@"Terminal" key:@"t" mods:cmd | opt];
    [self setImage:MenuImage([NSWorkspace.sharedWorkspace iconForFile:@"/System/Applications/Utilities/Terminal.app"]) on:shell];
    NSMenuItem *finder = [self action:@"openFinder" title:@"Finder" key:@"r" mods:cmd | opt];
    [self setImage:MenuImage([NSWorkspace.sharedWorkspace iconForFile:@"/System/Library/CoreServices/Finder.app"]) on:finder];

    [self popUp:@[
        addMenu, removeMenu, paneMenu, NSMenuItem.separatorItem,
        follow, pin, NSMenuItem.separatorItem, repositoryMenu, treeMenu, NSMenuItem.separatorItem,
        shell, finder,
        [self action:@"revealLog" title:@"Reveal Log" key:@"l" mods:cmd | opt],
        [self action:@"openInBrowser" title:@"Open in Browser" key:@"o" mods:cmd | opt],
        NSMenuItem.separatorItem,
        [self action:@"search" title:@"Search" key:@"f" mods:cmd],
        [self action:@"exportHtml" title:@"Export as HTML" key:nil mods:0],
        [self action:@"exportJsonl" title:@"Export as JSONL" key:nil mods:0],
    ] at:p];
}

- (void)showAppearanceMenu:(NSDictionary *)p {
    NSEventModifierFlags cmd = NSEventModifierFlagCommand, opt = NSEventModifierFlagOption, shift = NSEventModifierFlagShift;
    NSString *theme = p[@"themeDesktop"];
    NSMutableArray *themes = [NSMutableArray array];
    for (NSArray *pair in @[ @[ @"system", @"System" ], @[ @"light", @"Light" ], @[ @"dark", @"Dark" ] ]) {
        NSMenuItem *item = [self item:pair[1] payload:@{ @"action": @"theme", @"theme": pair[0] } key:nil mods:0];
        item.state = [theme isEqualToString:pair[0]] ? NSControlStateValueOn : NSControlStateValueOff;
        [themes addObject:item];
    }
    NSMenuItem *resetZoom = [self item:@"Reset Zoom" payload:@{ @"action": @"textSize", @"mode": @"actual" } key:@"0" mods:cmd];
    resetZoom.enabled = [p[@"textSize"] integerValue] != [p[@"textSizeDefault"] integerValue];
    BOOL sideBarAvailable = [p[@"sideBarAvailable"] boolValue];
    NSMenuItem *sideBarItem = [self action:@"toggleSideBar" title:@"Toggle Side Bar" key:@"e" mods:cmd];
    sideBarItem.enabled = sideBarAvailable;
    NSMenuItem *sideBarOutward = [self action:@"toggleSideBarOutward" title:@"Toggle Side Bar Outward" key:@"e" mods:cmd | opt];
    sideBarOutward.enabled = sideBarAvailable && ![p[@"sideBarIndependent"] boolValue];
    NSMenuItem *sideBarIndependent = [self action:@"toggleSideBarIndependent" title:@"Independent Side Bar" key:@"e" mods:cmd | NSEventModifierFlagControl];
    sideBarIndependent.state = [p[@"sideBarIndependent"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
    sideBarIndependent.enabled = sideBarAvailable && ![p[@"autoWindowHeight"] boolValue];
    NSMenuItem *swapSideBarPosition = [self action:@"swapSideBarPosition" title:@"Swap Side Bar Side" key:@"e" mods:cmd | shift];
    swapSideBarPosition.enabled = sideBarAvailable;
    NSMenuItem *swapGitRepoPosition = [self action:@"swapGitRepoPosition" title:@"Swap Git and Workspace" key:@"e" mods:cmd | opt | shift];
    swapGitRepoPosition.enabled = sideBarAvailable;
    NSMenuItem *alwaysOnTop = [self action:@"toggleAlwaysOnTop" title:@"Always on Top" key:@"t" mods:cmd | NSEventModifierFlagControl];
    alwaysOnTop.state = [p[@"alwaysOnTop"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
    BOOL fit = [p[@"autoWindowHeight"] boolValue];
    NSMenuItem *fitHeight = [self action:@"toggleAutoWindowHeight" title:@"Enabled" key:@"h" mods:cmd | opt];
    NSMenuItem *moreFitMessages = [self action:@"increaseFitMessages" title:@"Show More Messages" key:@"]" mods:cmd | opt];
    moreFitMessages.enabled = fit;
    NSMenuItem *fewerFitMessages = [self action:@"decreaseFitMessages" title:@"Show Fewer Messages" key:@"[" mods:cmd | opt];
    fewerFitMessages.enabled = fit && [p[@"fitMessageCount"] integerValue] > 1;
    fitHeight.state = fit ? NSControlStateValueOn : NSControlStateValueOff;
    NSMenuItem *fitCollapsed = [self action:@"toggleFitCollapsed" title:@"Collapse" key:@"m" mods:cmd | opt];
    fitCollapsed.state = [p[@"fitCollapsed"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
    fitCollapsed.enabled = fit;
    NSMenuItem *selectedTargetLabel = [[NSMenuItem alloc] initWithTitle:@"For the selected target" action:nil keyEquivalent:@""];
    selectedTargetLabel.enabled = NO;

    [self popUp:@[
        [self submenu:@"Theme" items:themes],
        NSMenuItem.separatorItem,
        resetZoom,
        [self item:@"Zoom In" payload:@{ @"action": @"textSize", @"mode": @"increase" } key:@"=" mods:cmd],
        [self item:@"Zoom Out" payload:@{ @"action": @"textSize", @"mode": @"decrease" } key:@"-" mods:cmd],
        NSMenuItem.separatorItem,
        alwaysOnTop,
        [self submenu:@"Window Presets" items:@[
            [self action:@"resetWindow" title:@"Default Window" key:@"0" mods:cmd | opt],
            [self action:@"compactWindow" title:@"Compact Window" key:@"9" mods:cmd | opt],
            [self action:@"miniWindow" title:@"Mini Window" key:@"8" mods:cmd | opt],
        ]],
        [self submenu:@"Move Window" items:@[
            [self action:@"moveWindowTop" title:@"Move to Top" key:ArrowKey(NSUpArrowFunctionKey) mods:cmd | opt],
            [self action:@"moveWindowTopLeft" title:@"Move to Left" key:ArrowKey(NSLeftArrowFunctionKey) mods:cmd | opt],
            [self action:@"moveWindowTopRight" title:@"Move to Right" key:ArrowKey(NSRightArrowFunctionKey) mods:cmd | opt],
            [self action:@"moveWindowCenter" title:@"Move to Center" key:ArrowKey(NSDownArrowFunctionKey) mods:cmd | opt],
        ]],
        [self submenu:@"Timeline" items:@[
            [self action:@"messagePrevious" title:@"Previous Message" key:ArrowKey(NSUpArrowFunctionKey) mods:opt],
            [self action:@"messageNext" title:@"Next Message" key:ArrowKey(NSDownArrowFunctionKey) mods:opt],
            [self action:@"messageJumpTop" title:@"Jump to Top" key:ArrowKey(NSUpArrowFunctionKey) mods:cmd],
            [self action:@"messageJumpBottom" title:@"Jump to Bottom" key:ArrowKey(NSDownArrowFunctionKey) mods:cmd],
            NSMenuItem.separatorItem,
            selectedTargetLabel,
            [self action:@"targetMessagePrevious" title:@"Previous Message" key:ArrowKey(NSUpArrowFunctionKey) mods:opt | NSEventModifierFlagControl],
            [self action:@"targetMessageNext" title:@"Next Message" key:ArrowKey(NSDownArrowFunctionKey) mods:opt | NSEventModifierFlagControl],
        ]],
        [self submenu:@"Side Panels" items:@[
            [self action:@"toggleHub" title:@"Toggle Hub" key:@"b" mods:cmd],
            sideBarItem,
            [self action:@"toggleHubOutward" title:@"Toggle Hub Outward" key:@"b" mods:cmd | opt],
            sideBarOutward,
            sideBarIndependent,
            swapSideBarPosition,
            swapGitRepoPosition,
        ]],
        [self submenu:@"Fit Window" items:@[fitHeight, fewerFitMessages, moreFitMessages, fitCollapsed]],
        NSMenuItem.separatorItem,
        [self action:@"openHubInBrowser" title:@"Open in Browser" key:@"o" mods:cmd | opt | shift],
    ] at:p];
}

- (void)showListMenu:(NSDictionary *)p action:(NSString *)action checks:(BOOL)checks {
    NSMutableArray *items = [NSMutableArray array];
    [p[@"items"] enumerateObjectsUsingBlock:^(NSDictionary *entry, NSUInteger index, BOOL *stop) {
        if ([entry[@"section"] boolValue]) {
            NSMenuItem *label = [[NSMenuItem alloc] initWithTitle:entry[@"label"] action:nil keyEquivalent:@""];
            label.enabled = NO;
            [items addObject:label];
            return;
        }
        NSMenuItem *item = [self item:entry[@"label"] payload:@{ @"action": action, @"mode": [NSString stringWithFormat:@"%lu", (unsigned long)index] } key:nil mods:0];
        if (checks && [entry[@"current"] boolValue]) item.state = NSControlStateValueOn;
        [items addObject:item];
    }];
    [self popUp:items at:p];
}

- (void)showFileContextMenu:(NSDictionary *)p {
    NSEventModifierFlags cmd = NSEventModifierFlagCommand, opt = NSEventModifierFlagOption, shift = NSEventModifierFlagShift;
    NSMutableArray *items = [NSMutableArray array];
    NSMenuItem *copyRelative = [self action:@"copyRelativeFilePath" title:@"Copy Relative Path" key:@"c" mods:cmd | opt | shift];
    copyRelative.enabled = [p[@"canCopyRelativePath"] boolValue];
    if ([p[@"openFile"] boolValue]) [items addObject:[self action:@"openFile" title:@"Open Current File" key:@"o" mods:cmd]];
    [items addObjectsFromArray:@[
        [self action:@"quickLook" title:@"Quick Look" key:@"y" mods:cmd],
        [self action:@"revealFileInFinder" title:@"Reveal in Finder" key:@"r" mods:cmd | opt],
        NSMenuItem.separatorItem,
        [self action:@"copyFiles" title:@"Copy" key:@"c" mods:cmd],
        [self action:@"copyAbsoluteFilePath" title:@"Copy Absolute Path" key:@"c" mods:cmd | opt],
        copyRelative,
    ]];
    NSString *repositoryAction = p[@"repositoryAction"];
    if ([repositoryAction isEqualToString:@"add"] || [repositoryAction isEqualToString:@"remove"]) {
        [items addObject:NSMenuItem.separatorItem];
        BOOL add = [repositoryAction isEqualToString:@"add"];
        [items addObject:[self action:(add ? @"addRepository" : @"removeRepository") title:(add ? @"Add Repository" : @"Remove Repository") key:nil mods:0]];
    }
    [self popUp:items at:p];
}

- (void)showCommitContextMenu:(NSDictionary *)p {
    NSMutableArray *items = [NSMutableArray arrayWithArray:@[
        [self action:@"copyCommitHash" title:@"Copy Commit Hash" key:nil mods:0],
        [self action:@"copyCommitMessage" title:@"Copy Commit Message" key:nil mods:0],
    ]];
    if ([p[@"contextHash"] length]) [items addObject:[self item:@"Copy Log Entry" payload:@{ @"action": @"copyLogEntry", @"contextHash": p[@"contextHash"] } key:nil mods:0]];
    [self popUp:items at:p];
}

- (void)showTimelineContextMenu:(NSDictionary *)p {
    NSMenuItem *(^gated)(NSString *, NSString *, NSString *) = ^NSMenuItem *(NSString *action, NSString *title, NSString *flag) {
        NSMenuItem *item = [self action:action title:title key:nil mods:0];
        item.enabled = [p[flag] boolValue];
        return item;
    };
    [self popUp:@[
        [self action:@"renameTimeline" title:@"Rename" key:@"\r" mods:NSEventModifierFlagCommand],
        NSMenuItem.separatorItem,
        [self action:@"copyWorkspacePath" title:@"Copy Workspace Path" key:nil mods:0],
        NSMenuItem.separatorItem,
        gated(@"changeWorkspace", @"Change Workspace", @"changeWorkspaceEnabled"),
        gated(@"resetAgents", @"Reset Agents", @"resetAgentsEnabled"),
        NSMenuItem.separatorItem,
        gated(@"archiveTimeline", @"Archive", @"archiveEnabled"),
        gated(@"reviveTimeline", @"Revive", @"reviveEnabled"),
        gated(@"deleteTimeline", @"Delete", @"deleteEnabled"),
    ] at:p];
}

#pragma mark Window geometry

- (NSRect)screenFrame {
    return (self.window.screen ?: NSScreen.mainScreen).frame;
}

- (NSString *)placeCentered:(CGFloat)width height:(CGFloat)height scale:(double)scale {
    if (!isfinite(scale) || scale <= 0) return @"preset scale must be positive and finite";
    width *= scale;
    height *= scale;
    NSRect screen = [self screenFrame];
    NSRect frame = NSMakeRect(screen.origin.x + MAX(0, (screen.size.width - width) / 2),
                              screen.origin.y + MAX(0, (screen.size.height - height) / 2), width, height);
    [self.window setFrame:frame display:YES];
    return nil;
}

- (NSString *)setWindowHeight:(double)height compactWidthScale:(NSNumber *)compact {
    NSRect screen = [self screenFrame];
    NSRect frame = self.window.frame;
    CGFloat top = NSMaxY(frame);
    CGFloat h = MIN(MAX(height, kFitWindowMinHeight), screen.size.height);
    if (compact) {
        double scale = compact.doubleValue;
        if (!isfinite(scale) || scale <= 0) return @"preset scale must be positive and finite";
        frame.size.width = MIN(kCompactWindowWidth * scale, screen.size.width);
        frame.origin.x = screen.origin.x + MAX(0, (screen.size.width - frame.size.width) / 2);
    }
    top = MIN(top, NSMaxY(screen));
    top = MAX(top, NSMinY(screen) + h);
    frame.size.height = h;
    frame.origin.y = top - h;
    [self.window setFrame:frame display:YES];
    return nil;
}

- (NSString *)resizeFromEdge:(NSString *)edge delta:(double)delta {
    if (!isfinite(delta) || delta == 0) return @"window width delta must be a non-zero finite number";
    NSRect frame = self.window.frame;
    CGFloat next = MAX(kMinWindowWidth, frame.size.width + delta);
    if ([edge isEqualToString:@"left"]) {
        NSPoint origin = self.webView.frame.origin;
        origin.x += next - frame.size.width;
        [self.webView setFrameOrigin:origin];
        frame.origin.x -= next - frame.size.width;
    }
    else if (![edge isEqualToString:@"right"]) return [NSString stringWithFormat:@"unsupported window edge: %@", edge];
    frame.size.width = next;
    [self.window setFrame:frame display:YES];
    return nil;
}

- (NSString *)scaleFromTopCenter:(double)scale {
    if (!isfinite(scale) || scale <= 0) return @"window scale must be a positive finite number";
    NSRect frame = self.window.frame;
    CGFloat width = frame.size.width * scale, height = frame.size.height * scale;
    NSSize minimum = self.window.contentMinSize;
    if (width < minimum.width || height < minimum.height)
        return [NSString stringWithFormat:@"scaled window would fall below the minimum (%g x %g)", minimum.width, minimum.height];
    frame.origin.x -= (width - frame.size.width) / 2;
    frame.origin.y -= height - frame.size.height;
    frame.size = NSMakeSize(width, height);
    NSRect sidebarFrame = self.sidebarWindow.frame;
    NSRect parentFrame = self.window.frame;
    sidebarFrame.origin.x = frame.origin.x + (sidebarFrame.origin.x - parentFrame.origin.x) * scale;
    sidebarFrame.origin.y = NSMaxY(frame) - (NSMaxY(parentFrame) - NSMaxY(sidebarFrame)) * scale - sidebarFrame.size.height * scale;
    sidebarFrame.size.width *= scale;
    sidebarFrame.size.height *= scale;
    NSSize sidebarMinimum = self.sidebarWindow.contentMinSize;
    self.sidebarWindow.contentMinSize = NSMakeSize(sidebarMinimum.width * scale, sidebarMinimum.height * scale);
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        context.duration = [self.window animationResizeTime:frame];
        [self.window.animator setFrame:frame display:YES];
        [self.sidebarWindow.animator setFrame:sidebarFrame display:YES];
    }];
    return nil;
}

- (NSString *)setWindowCornerRadius:(double)radius {
    if (!isfinite(radius) || radius <= 0) return @"window corner radius must be a positive finite number";
    self.glassCornerRadius = round(radius);
    [self applyGlass];
    return nil;
}

- (void)moveTo:(NSString *)spot {
    NSScreen *screen = self.window.screen ?: NSScreen.mainScreen;
    NSRect full = screen.frame;
    NSRect frame = self.window.frame;
    if ([spot isEqualToString:@"top"]) frame.origin.y = NSMaxY(screen.visibleFrame) - frame.size.height;
    else if ([spot isEqualToString:@"left"]) frame.origin.x = full.origin.x;
    else if ([spot isEqualToString:@"right"]) frame.origin.x = full.origin.x + MAX(0, full.size.width - frame.size.width);
    else {
        frame.origin.x = full.origin.x + MAX(0, (full.size.width - frame.size.width) / 2);
        frame.origin.y = full.origin.y + MAX(0, (full.size.height - frame.size.height) / 2);
    }
    [self.window setFrameOrigin:frame.origin];
}

#pragma mark Native commands

- (NSString *)openExternalURL:(NSString *)raw {
    NSURL *url = [NSURL URLWithString:raw];
    NSString *scheme = url.scheme.lowercaseString;
    if (!url || !([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) || url.host.length == 0)
        return @"external URL must be an absolute http or https URL";
    return [NSWorkspace.sharedWorkspace openURL:url] ? nil : @"macOS URL opener failed";
}

- (NSString *)armFileDrag:(NSDictionary *)args view:(WKWebView *)view {
    if (view != self.webView) return nil;
    if (![args isKindOfClass:NSDictionary.class]) return @"Invalid file drag path";
    NSString *path = args[@"path"];
    if (![path isKindOfClass:NSString.class] || !path.isAbsolutePath) return @"Invalid file drag path";
    if (self.fileDragActive || (NSEvent.pressedMouseButtons & 1) == 0) return nil;
    self.fileDragPath = path;
    return nil;
}

- (BOOL)startFileDrag:(NSEvent *)event {
    NSString *path = self.fileDragPath;
    if (!path.length || self.fileDragActive || event.window != self.webView.window) return NO;
    self.fileDragPath = nil;
    struct stat info;
    if (lstat(path.fileSystemRepresentation, &info) != 0) return NO;
    NSImage *icon = [NSWorkspace.sharedWorkspace iconForFile:path];
    icon.size = NSMakeSize(32, 32);
    NSDraggingItem *item = [[NSDraggingItem alloc] initWithPasteboardWriter:[NSURL fileURLWithPath:path]];
    NSPoint loc = [self.webView convertPoint:event.locationInWindow fromView:nil];
    [item setDraggingFrame:NSMakeRect(loc.x - 16, loc.y - 16, 32, 32) contents:icon];
    self.fileDragActive = YES;
    self.webDropTypes = self.webView.registeredDraggedTypes;
    [self.webView unregisterDraggedTypes];
    if ([self.webView beginDraggingSessionWithItems:@[item] event:event source:self]) {
        [self.webView evaluateJavaScript:@"document.getElementById('deskTimelineFrame')?.contentWindow?.getSelection()?.removeAllRanges()" completionHandler:nil];
        return YES;
    }
    [self endFileDrag];
    return NO;
}

- (void)endFileDrag {
    self.fileDragActive = NO;
    self.fileDragPath = nil;
    [self.webView registerForDraggedTypes:self.webDropTypes];
}

- (NSDragOperation)draggingSession:(NSDraggingSession *)session sourceOperationMaskForDraggingContext:(NSDraggingContext)context {
    return NSDragOperationCopy;
}

- (void)draggingSession:(NSDraggingSession *)session endedAtPoint:(NSPoint)screenPoint operation:(NSDragOperation)operation {
    [self endFileDrag];
}

- (NSString *)copyFiles:(NSArray<NSString *> *)paths {
    if (paths.count == 0) return @"No files selected";
    NSMutableArray *urls = [NSMutableArray array];
    for (NSString *path in paths) {
        if (!path.isAbsolutePath) return [NSString stringWithFormat:@"Not an absolute file path: %@", path];
        struct stat info;
        if (lstat(path.fileSystemRepresentation, &info) != 0)
            return [NSString stringWithFormat:@"Cannot copy %@: %s", path, strerror(errno)];
        [urls addObject:[NSURL fileURLWithPath:path]];
    }
    NSPasteboard *pasteboard = NSPasteboard.generalPasteboard;
    [pasteboard clearContents];
    return [pasteboard writeObjects:urls] ? nil : @"Failed to copy files to clipboard";
}

- (NSString *)openQuickLook:(NSArray<NSString *> *)paths {
    if (![paths isKindOfClass:NSArray.class] || paths.count == 0) return @"No files to preview";
    NSMutableArray<AWPreviewItem *> *items = [NSMutableArray array];
    for (id value in paths) {
        if (![value isKindOfClass:NSString.class] || ![value isAbsolutePath]) return @"Invalid Quick Look path";
        BOOL directory = NO;
        if (![NSFileManager.defaultManager fileExistsAtPath:value isDirectory:&directory] || directory) continue;
        AWPreviewItem *item = [AWPreviewItem new];
        item.previewItemURL = [NSURL fileURLWithPath:value];
        [items addObject:item];
    }
    if (items.count == 0) return @"File not found";
    AWWindow *window = NSApp.mainWindow == self.sidebarWindow ? self.sidebarWindow : self.window;
    window.previewItems = items;
    QLPreviewPanel *panel = QLPreviewPanel.sharedPreviewPanel;
    [panel updateController];
    [panel reloadData];
    panel.currentPreviewItemIndex = 0;
    [panel makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    return nil;
}

- (NSString *)run:(NSString *)cmd args:(NSDictionary *)a {
    NSDictionary *p = a[@"payload"];
    if ([cmd isEqualToString:@"show_hub_error"]) { [self showHubError:a[@"message"]]; return nil; }
    if ([cmd isEqualToString:@"open_external_url"]) return [self openExternalURL:a[@"url"]];
    if ([cmd isEqualToString:@"copy_files_to_clipboard"]) return [self copyFiles:a[@"paths"]];
    if ([cmd isEqualToString:@"open_quick_look"]) return [self openQuickLook:a[@"paths"]];
    if ([cmd isEqualToString:@"show_timeline_header_menu"]) { [self showTimelineHeaderMenu:p]; return nil; }
    if ([cmd isEqualToString:@"show_appearance_menu"]) { [self showAppearanceMenu:p]; return nil; }
    if ([cmd isEqualToString:@"show_timeline_switcher_menu"]) { [self showListMenu:p action:@"switchTimeline" checks:YES]; return nil; }
    if ([cmd isEqualToString:@"show_file_context_menu"]) { [self showFileContextMenu:p]; return nil; }
    if ([cmd isEqualToString:@"show_link_context_menu"]) {
        [self popUp:@[[self item:@"Copy URL" payload:@{ @"action": @"copyLinkURL", @"url": p[@"url"] } key:nil mods:0]] at:p];
        return nil;
    }
    if ([cmd isEqualToString:@"show_message_context_menu"]) {
        NSMenuItem *copy = [self item:@"Copy" payload:@{ @"action": @"copyMessage", @"contextHash": p[@"contextHash"] } key:nil mods:0];
        NSMenuItem *log = [self item:@"Copy Log Entry" payload:@{ @"action": @"copyLogEntry", @"contextHash": p[@"contextHash"] } key:nil mods:0];
        NSMutableArray *items = [NSMutableArray arrayWithArray:@[copy, log]];
        if ([p[@"agent"] boolValue]) {
            NSMenuItem *native = [self item:@"Copy Native Log Entry" payload:@{ @"action": @"copyNativeLogEntry", @"contextHash": p[@"contextHash"] } key:nil mods:0];
            native.enabled = [p[@"nativeLogAvailable"] boolValue];
            [items addObject:native];
        }
        [self popUp:items at:p];
        return nil;
    }
    if ([cmd isEqualToString:@"show_commit_context_menu"]) { [self showCommitContextMenu:p]; return nil; }
    if ([cmd isEqualToString:@"show_timeline_context_menu"]) { [self showTimelineContextMenu:p]; return nil; }
    if ([cmd isEqualToString:@"present_hub"]) {
        if ([a[@"empty"] boolValue]) {
            NSString *error = [self placeCentered:360 height:120 scale:[a[@"scale"] doubleValue]];
            if (error) return error;
        }
        [self.window makeKeyAndOrderFront:nil];
        [self.window makeFirstResponder:self.webView];
        [NSApp activate];
        return nil;
    }
    if ([cmd isEqualToString:@"reset_window_geometry"]) return [self placeCentered:kDefaultWindowSize height:kDefaultWindowSize scale:[a[@"scale"] doubleValue]];
    if ([cmd isEqualToString:@"compact_window_geometry"]) return [self placeCentered:kCompactWindowWidth height:kDefaultWindowSize scale:[a[@"scale"] doubleValue]];
    if ([cmd isEqualToString:@"mini_window_geometry"]) return [self placeCentered:kCompactWindowWidth height:kCompactWindowWidth scale:[a[@"scale"] doubleValue]];
    if ([cmd isEqualToString:@"set_window_height"]) {
        NSNumber *compact = a[@"compactWidthScale"] == NSNull.null ? nil : a[@"compactWidthScale"];
        return [self setWindowHeight:[a[@"height"] doubleValue] compactWidthScale:compact];
    }
    if ([cmd isEqualToString:@"resize_window_from_edge"]) return [self resizeFromEdge:a[@"edge"] delta:[a[@"delta"] doubleValue]];
    if ([cmd isEqualToString:@"scale_window_from_top_center"]) return [self scaleFromTopCenter:[a[@"scale"] doubleValue]];
    if ([cmd isEqualToString:@"set_window_corner_radius"]) return [self setWindowCornerRadius:[a[@"radius"] doubleValue]];
    if ([cmd isEqualToString:@"move_window_top"]) { [self moveTo:@"top"]; return nil; }
    if ([cmd isEqualToString:@"move_window_top_left"]) { [self moveTo:@"left"]; return nil; }
    if ([cmd isEqualToString:@"move_window_top_right"]) { [self moveTo:@"right"]; return nil; }
    if ([cmd isEqualToString:@"move_window_center"]) { [self moveTo:@"center"]; return nil; }
    if ([cmd isEqualToString:@"set_always_on_top"]) { self.window.level = [a[@"on"] boolValue] ? NSFloatingWindowLevel : NSNormalWindowLevel; self.sidebarWindow.level = self.window.level; return nil; }
    if ([cmd isEqualToString:@"set_fit_height_min"]) {
        self.window.contentMinSize = NSMakeSize(kMinWindowWidth, [a[@"enabled"] boolValue] ? kFitWindowMinHeight : kMinWindowHeight);
        return nil;
    }
    if ([cmd isEqualToString:@"start_dragging"]) { [self.window performWindowDragWithEvent:NSApp.currentEvent]; return nil; }
    if ([cmd isEqualToString:@"close_window"]) { [self hideApp]; return nil; }
    if ([cmd isEqualToString:@"minimize_window"]) { [self.window miniaturize:nil]; return nil; }
    if ([cmd isEqualToString:@"toggle_maximize_window"]) { [self.window zoom:nil]; return nil; }
    return [NSString stringWithFormat:@"unknown native command: %@", cmd];
}

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message
                 replyHandler:(void (^)(id, NSString *))replyHandler {
    NSString *host = message.frameInfo.securityOrigin.host;
    if (!([host isEqualToString:@"127.0.0.1"] || [host isEqualToString:@"localhost"])) {
        replyHandler(nil, @"native commands are only accepted from the Hub page");
        return;
    }
    NSDictionary *body = message.body;
    if (!message.frameInfo.isMainFrame) {
        replyHandler(nil, [body[@"cmd"] isEqualToString:@"arm_file_drag"]
            ? [self armFileDrag:body[@"args"] view:message.webView]
            : @"native commands are only accepted from the Hub page");
        return;
    }
    if ([body[@"cmd"] isEqualToString:@"get_window_viewport"]) {
        replyHandler(@{ @"rootWindow": @(message.webView == self.webView), @"width": @(self.window.contentView.bounds.size.width), @"left": @(-self.webView.frame.origin.x) }, nil);
        return;
    }
    NSString *error = [self run:body[@"cmd"] args:body[@"args"] ?: @{}];
    NSNumber *width = [body[@"cmd"] isEqualToString:@"resize_window_from_edge"] ? @(self.window.contentView.bounds.size.width) : nil;
    replyHandler(width, error);
}

#pragma mark Web view

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action
    decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    decisionHandler(action.shouldPerformDownload ? WKNavigationActionPolicyDownload : WKNavigationActionPolicyAllow);
}

- (void)webView:(WKWebView *)webView navigationAction:(WKNavigationAction *)action didBecomeDownload:(WKDownload *)download {
    download.delegate = self;
}

- (void)download:(WKDownload *)download decideDestinationUsingResponse:(NSURLResponse *)response
    suggestedFilename:(NSString *)name completionHandler:(void (^)(NSURL *))completionHandler {
    NSURL *folder = [NSFileManager.defaultManager URLsForDirectory:NSDownloadsDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *url = [folder URLByAppendingPathComponent:name];
    for (NSInteger n = 2; [NSFileManager.defaultManager fileExistsAtPath:url.path]; n++) {
        NSString *numbered = [NSString stringWithFormat:@"%@ %ld", name.stringByDeletingPathExtension, (long)n];
        if (name.pathExtension.length) numbered = [numbered stringByAppendingPathExtension:name.pathExtension];
        url = [folder URLByAppendingPathComponent:numbered];
    }
    completionHandler(url);
}

- (void)download:(WKDownload *)download didFailWithError:(NSError *)error resumeData:(NSData *)resumeData {
    NSData *json = [NSJSONSerialization dataWithJSONObject:@[ error.localizedDescription ] options:0 error:nil];
    NSString *detail = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    NSString *script = [NSString stringWithFormat:@"window.dispatchEvent(new CustomEvent('native-download-error', { detail: %@[0] }));", detail];
    [download.webView evaluateJavaScript:script inFrame:download.originatingFrame inContentWorld:WKContentWorld.pageWorld completionHandler:nil];
}

- (void)webView:(WKWebView *)webView runOpenPanelWithParameters:(WKOpenPanelParameters *)parameters
    initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(NSArray<NSURL *> *))completionHandler {
    NSOpenPanel *panel = NSOpenPanel.openPanel;
    panel.allowsMultipleSelection = parameters.allowsMultipleSelection;
    panel.canChooseDirectories = parameters.allowsDirectories;
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
        completionHandler(result == NSModalResponseOK ? panel.URLs : nil);
    }];
}

- (void)showHubError:(NSString *)message {
    NSData *json = [NSJSONSerialization dataWithJSONObject:@[ message ] options:0 error:nil];
    NSString *quoted = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    NSString *script = [NSString stringWithFormat:
        @"document.body.style.cssText='background:transparent;color:rgb(255, 255, 255);text-shadow:0 1px 4px rgba(0,0,0,0.9);box-sizing:border-box;height:100dvh;display:flex;align-items:center;justify-content:center;padding:40px;font:13px ui-monospace,monospace;white-space:pre-wrap;overflow:auto';document.body.textContent=%@[0];",
        quoted];
    [self.webView evaluateJavaScript:script completionHandler:nil];
    [self.window makeKeyAndOrderFront:nil];
}

- (WKWebView *)webView:(WKWebView *)webView createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration
    forNavigationAction:(WKNavigationAction *)action windowFeatures:(WKWindowFeatures *)features {
    NSString *host = action.sourceFrame.securityOrigin.host;
    if (![action.request.URL.absoluteString isEqualToString:@"about:blank"] ||
        !([host isEqualToString:@"127.0.0.1"] || [host isEqualToString:@"localhost"])) return nil;
    CGFloat textScale = self.glassCornerRadius / kDefaultGlassCornerRadius;
    NSSize minimum = NSMakeSize(180 * textScale, 180 * textScale);
    CGFloat width = MAX(features.width.doubleValue, minimum.width);
    CGFloat height = MAX(features.height.doubleValue, minimum.height);
    NSRect parent = self.window.frame;
    NSRect screen = self.window.screen.visibleFrame;
    CGFloat x = MIN(NSMaxX(parent) + 16, NSMaxX(screen) - width);
    CGFloat y = MAX(NSMinY(screen), NSMaxY(parent) - height);
    self.sidebarWindow = [[AWWindow alloc] initWithContentRect:NSMakeRect(x, y, width, height)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
        backing:NSBackingStoreBuffered defer:NO];
    self.sidebarWindow.level = self.window.level;
    self.sidebarWindow.collectionBehavior = NSWindowCollectionBehaviorAuxiliary;
    self.sidebarWindow.title = @"Sidebar";
    self.sidebarWindow.titleVisibility = NSWindowTitleHidden;
    self.sidebarWindow.titlebarAppearsTransparent = YES;
    self.sidebarWindow.opaque = NO;
    self.sidebarWindow.backgroundColor = NSColor.clearColor;
    self.sidebarWindow.releasedWhenClosed = NO;
    self.sidebarWindow.delegate = self;
    self.sidebarWindow.contentMinSize = minimum;
    for (NSNumber *kind in @[ @(NSWindowCloseButton), @(NSWindowMiniaturizeButton), @(NSWindowZoomButton) ])
        [self.sidebarWindow standardWindowButton:kind.integerValue].hidden = YES;
    NSView *content = self.sidebarWindow.contentView;
    self.sidebarGlass = [[NSGlassEffectView alloc] initWithFrame:content.bounds];
    self.sidebarGlass.style = NSGlassEffectViewStyleClear;
    self.sidebarGlass.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [content addSubview:self.sidebarGlass];
    self.sidebarWebView = [[WKWebView alloc] initWithFrame:content.bounds configuration:configuration];
    self.sidebarWebView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.sidebarWebView.UIDelegate = self;
    [self.sidebarWebView setValue:@NO forKey:@"drawsBackground"];
    self.sidebarWebView.underPageBackgroundColor = NSColor.clearColor;
    [content addSubview:self.sidebarWebView];
    [self applyGlass];
    self.sidebarWindow.initialFirstResponder = self.sidebarWebView;
    [self.sidebarWindow makeFirstResponder:self.sidebarWebView];
    [self.sidebarWindow orderWindow:NSWindowAbove relativeTo:self.window.windowNumber];
    if (self.sidebarFrame) [self.sidebarWindow setFrameFromString:self.sidebarFrame];
    return self.sidebarWebView;
}

- (void)webViewDidClose:(WKWebView *)webView {
    if (webView != self.sidebarWebView) return;
    self.sidebarFrame = self.sidebarWindow.stringWithSavedFrame;
    [self.sidebarWindow close];
    self.sidebarWebView = nil;
    self.sidebarWindow = nil;
    self.sidebarGlass = nil;
}

#pragma mark Glass

- (void)applyGlass {
    BOOL light = [self.window.effectiveAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] == NSAppearanceNameAqua;
    self.sidebarGlass.tintColor = light ? nil : [NSColor colorWithRed:0 green:0 blue:0 alpha:97.0 / 255.0];
    self.sidebarGlass.cornerRadius = self.glassCornerRadius;
    self.glass.cornerRadius = self.glassCornerRadius;
    self.glass.tintColor = light ? nil : [NSColor colorWithRed:0 green:0 blue:0 alpha:97.0 / 255.0];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    [self applyGlass];
}

#pragma mark Hub startup

static BOOL WaitForExit(NSTask *task, NSTimeInterval timeout) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while (task.running) {
        if (deadline.timeIntervalSinceNow <= 0) {
            [task terminate];
            return NO;
        }
        [NSThread sleepForTimeInterval:0.05];
    }
    return task.terminationStatus == 0;
}

static NSString *LoginShellPath(NSString **error) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/bin/zsh"];
    task.arguments = @[ @"-lic", @"print -r -- $PATH" ];
    NSPipe *pipe = [NSPipe pipe];
    task.standardInput = NSFileHandle.fileHandleWithNullDevice;
    task.standardOutput = pipe;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;
    if (![task launchAndReturnError:nil] || !WaitForExit(task, 5)) {
        *error = @"Failed to read shell PATH.";
        return nil;
    }
    NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
    NSString *path = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (path.length == 0 || [path containsString:@"\n"]) {
        *error = @"Failed to read shell PATH.";
        return nil;
    }
    return path;
}

static BOOL HubReady(NSInteger port) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/curl"];
    task.arguments = @[ @"-sf", @"--max-time", @"1", [NSString stringWithFormat:@"http://127.0.0.1:%ld/hub.webmanifest", (long)port] ];
    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;
    if (![task launchAndReturnError:nil]) return NO;
    NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    if (task.terminationStatus != 0) return NO;
    NSString *body = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    return [body containsString:@"\"name\": \"Agent Window\""];
}

- (void)startHub {
    void (^fail)(NSString *) = ^(NSString *message) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self showHubError:message]; });
    };
    NSString *root = @AW_REPO_ROOT;
    if (![NSFileManager.defaultManager fileExistsAtPath:[root stringByAppendingPathComponent:@"server/start"]]) {
        fail(@"Could not find the Agent Window repo.");
        return;
    }
    NSString *portFile = [root stringByAppendingPathComponent:@"server/port"];
    NSError *readError = nil;
    NSString *raw = [NSString stringWithContentsOfFile:portFile encoding:NSUTF8StringEncoding error:&readError];
    if (!raw) {
        fail([NSString stringWithFormat:@"Could not read %@: %@", portFile, readError.localizedDescription]);
        return;
    }
    NSString *trimmed = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSInteger port = trimmed.integerValue;
    if (port <= 0 || port > 65535 || ![[NSString stringWithFormat:@"%ld", (long)port] isEqualToString:trimmed]) {
        fail([NSString stringWithFormat:@"%@ does not contain a valid port", portFile]);
        return;
    }
    if (!HubReady(port)) {
        NSString *pathError = nil;
        NSString *path = LoginShellPath(&pathError);
        if (!path) {
            fail(pathError);
            return;
        }
        NSTask *hub = [NSTask new];
        hub.executableURL = [NSURL fileURLWithPath:[root stringByAppendingPathComponent:@"server/start"]];
        hub.currentDirectoryURL = [NSURL fileURLWithPath:root];
        NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
        env[@"PATH"] = path;
        hub.environment = env;
        hub.standardOutput = NSFileHandle.fileHandleWithNullDevice;
        NSPipe *stderrPipe = [NSPipe pipe];
        hub.standardError = stderrPipe;
        NSError *launchError = nil;
        if (![hub launchAndReturnError:&launchError]) {
            fail([NSString stringWithFormat:@"Failed to start Hub: %@", launchError.localizedDescription]);
            return;
        }
        if (!WaitForExit(hub, 8)) {
            NSData *detail = [stderrPipe.fileHandleForReading readDataToEndOfFile];
            NSString *text = [[[NSString alloc] initWithData:detail encoding:NSUTF8StringEncoding]
                stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            fail([NSString stringWithFormat:@"Hub failed to start on port %ld\n\n%@", (long)port, text]);
            return;
        }
    }
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%ld/", (long)port]];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.webView loadRequest:[NSURLRequest requestWithURL:url]];
    });
}

#pragma mark App lifecycle

- (void)hideApp {
    [self.window orderOut:nil];
    [NSApp hide:nil];
}

- (BOOL)windowShouldClose:(NSWindow *)sender {
    if (sender == self.sidebarWindow) {
        [self.sidebarWebView evaluateJavaScript:@"window.dispatchEvent(new Event('pagehide'))" completionHandler:nil];
        return NO;
    }
    [self hideApp];
    return NO;
}

- (void)windowDidResize:(NSNotification *)notification {
    if (notification.object != self.window) return;
    NSString *script = [NSString stringWithFormat:@"window.dispatchEvent(new CustomEvent('native-window-resize', { detail: { width: %.3f, left: %.3f } }));", self.window.contentView.bounds.size.width, -self.webView.frame.origin.x];
    [self.webView evaluateJavaScript:script completionHandler:nil];
}

- (void)windowDidBecomeKey:(NSNotification *)notification {
    [self.glass setNeedsDisplay:YES];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)visible {
    if (!visible) {
        [NSApp unhide:nil];
        if (self.window.miniaturized) [self.window deminiaturize:nil];
        [self.window makeKeyAndOrderFront:nil];
        [NSApp activate];
    }
    return YES;
}

- (void)showWebInspector:(id)sender {
    [self.webView._inspector show];
}

- (void)buildMainMenu {
    NSString *name = @"Agent Window";
    NSEventModifierFlags cmd = NSEventModifierFlagCommand;
    NSMenu *bar = [NSMenu new];

    NSMenu *app = [[NSMenu alloc] initWithTitle:name];
    [app addItemWithTitle:[@"About " stringByAppendingString:name] action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [app addItem:NSMenuItem.separatorItem];
    NSMenuItem *services = [app addItemWithTitle:@"Services" action:nil keyEquivalent:@""];
    services.submenu = [NSMenu new];
    NSApp.servicesMenu = services.submenu;
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:[@"Hide " stringByAppendingString:name] action:@selector(hide:) keyEquivalent:@"h"];
    [app addItemWithTitle:@"Hide Others" action:@selector(hideOtherApplications:) keyEquivalent:@"h"].keyEquivalentModifierMask = cmd | NSEventModifierFlagOption;
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:[@"Quit " stringByAppendingString:name] action:@selector(terminate:) keyEquivalent:@"q"];

    NSMenu *file = [[NSMenu alloc] initWithTitle:@"File"];
    [file addItemWithTitle:@"Close Window" action:@selector(performClose:) keyEquivalent:@"w"];

    NSMenu *edit = [[NSMenu alloc] initWithTitle:@"Edit"];
    [edit addItemWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z"];
    [edit addItemWithTitle:@"Redo" action:@selector(redo:) keyEquivalent:@"z"].keyEquivalentModifierMask = cmd | NSEventModifierFlagShift;
    [edit addItem:NSMenuItem.separatorItem];
    [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    NSMenuItem *pasteAsFile = [edit addItemWithTitle:@"Paste as File" action:@selector(pasteAsFile:) keyEquivalent:@"v"];
    pasteAsFile.keyEquivalentModifierMask = cmd | NSEventModifierFlagOption;
    pasteAsFile.target = self;
    [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];

    NSMenu *view = [[NSMenu alloc] initWithTitle:@"View"];
    [view addItemWithTitle:@"Enter Full Screen" action:@selector(toggleFullScreen:) keyEquivalent:@"f"].keyEquivalentModifierMask = cmd | NSEventModifierFlagControl;

    [view addItem:NSMenuItem.separatorItem];
    NSMenuItem *inspector = [view addItemWithTitle:@"Show Web Inspector" action:@selector(showWebInspector:) keyEquivalent:@""];
    inspector.target = self;

    NSMenu *window = [[NSMenu alloc] initWithTitle:@"Window"];
    [window addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [window addItemWithTitle:@"Zoom" action:@selector(performZoom:) keyEquivalent:@""];
    [window addItem:NSMenuItem.separatorItem];
    [window addItemWithTitle:@"Close Window" action:@selector(performClose:) keyEquivalent:@"w"];
    NSApp.windowsMenu = window;

    NSMenu *help = [[NSMenu alloc] initWithTitle:@"Help"];
    NSApp.helpMenu = help;

    for (NSMenu *menu in @[ app, file, edit, view, window, help ]) {
        NSMenuItem *holder = [bar addItemWithTitle:menu.title action:nil keyEquivalent:@""];
        holder.submenu = menu;
    }
    NSApp.mainMenu = bar;
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    [self buildMainMenu];

    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
        if (NSApp.keyWindow != self.window) return event;
        NSEventModifierFlags modifiers = event.modifierFlags &
            (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption | NSEventModifierFlagShift);
        if (modifiers != (NSEventModifierFlagCommand | NSEventModifierFlagControl)) return event;
        NSString *characters = event.charactersIgnoringModifiers;
        if (characters.length != 1) return event;
        unichar key = [characters characterAtIndex:0];
        if (key != NSDownArrowFunctionKey && key != NSUpArrowFunctionKey) return event;
        if (!event.isARepeat) {
            [self dispatchMenuAction:@{ @"action": key == NSDownArrowFunctionKey ? @"dockComposer" : @"centerComposer" }];
        }
        return nil;
    }];
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp handler:^NSEvent *(NSEvent *event) {
        if (event.type == NSEventTypeLeftMouseUp) {
            if (!self.fileDragActive) self.fileDragPath = nil;
            return event;
        }
        return [self startFileDrag:event] ? nil : event;
    }];

    NSRect screen = NSScreen.mainScreen.frame;
    NSRect frame = NSMakeRect(screen.origin.x + (screen.size.width - kDefaultWindowSize) / 2,
                              screen.origin.y + (screen.size.height - kDefaultWindowSize) / 2,
                              kDefaultWindowSize, kDefaultWindowSize);
    self.window = [[AWWindow alloc] initWithContentRect:frame
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                  NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
        backing:NSBackingStoreBuffered defer:NO];
    self.window.title = @"Agent Window";
    self.window.titleVisibility = NSWindowTitleHidden;
    self.window.titlebarAppearsTransparent = YES;
    self.window.opaque = NO;
    self.window.backgroundColor = NSColor.clearColor;
    self.window.contentMinSize = NSMakeSize(kMinWindowWidth, kMinWindowHeight);
    self.window.releasedWhenClosed = NO;
    self.window.delegate = self;
    for (NSNumber *kind in @[ @(NSWindowCloseButton), @(NSWindowMiniaturizeButton), @(NSWindowZoomButton) ])
        [self.window standardWindowButton:kind.integerValue].hidden = YES;

    NSView *content = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, frame.size.width, frame.size.height)];
    self.window.contentView = content;
    content.wantsLayer = YES;
    content.layer.masksToBounds = YES;

    self.glass = [[NSGlassEffectView alloc] initWithFrame:content.bounds];
    self.glass.style = NSGlassEffectViewStyleClear;
    self.glass.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.glassCornerRadius = kDefaultGlassCornerRadius;
    [content addSubview:self.glass];

    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.preferences.javaScriptCanOpenWindowsAutomatically = YES;
    [config.preferences setValue:@YES forKey:@"developerExtrasEnabled"];
    NSString *inject = [NSString stringWithContentsOfURL:[NSBundle.mainBundle URLForResource:@"inject" withExtension:@"js"]
                                                encoding:NSUTF8StringEncoding error:nil];
    [config.userContentController addUserScript:[[WKUserScript alloc] initWithSource:inject
        injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO]];
    [config.userContentController addScriptMessageHandlerWithReply:self contentWorld:WKContentWorld.pageWorld name:@"agentWindow"];

    CGFloat reserveWidth = 0;
    for (NSScreen *display in NSScreen.screens) reserveWidth = MAX(reserveWidth, display.frame.size.width);
    NSRect webFrame = content.bounds;
    webFrame.origin.x = -reserveWidth;
    webFrame.size.width += reserveWidth * 2;
    self.webView = [[WKWebView alloc] initWithFrame:webFrame configuration:config];
    self.webView.autoresizingMask = NSViewHeightSizable;
    self.webView.inspectable = YES;
    self.webView.UIDelegate = self;
    self.webView.navigationDelegate = self;
    [self.webView setValue:@NO forKey:@"drawsBackground"];
    self.webView.underPageBackgroundColor = NSColor.clearColor;
    [content addSubview:self.webView];
    [self.webView loadHTMLString:@"<!DOCTYPE html><html><head><style>*{margin:0;padding:0}html,body{height:100%;background:transparent;-webkit-user-select:none;user-select:none}</style></head><body></body></html>" baseURL:nil];

    [self applyGlass];
    [self.window addObserver:self forKeyPath:@"effectiveAppearance" options:0 context:NULL];
    [self.window makeFirstResponder:self.webView];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ [self startHub]; });
}

@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        AWApp *delegate = [AWApp new];
        app.delegate = delegate;
        app.activationPolicy = NSApplicationActivationPolicyRegular;
        [app run];
    }
    return 0;
}
