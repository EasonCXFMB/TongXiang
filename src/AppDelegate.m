#import "AppDelegate.h"
#import "AudioEngine.h"
#import <Cocoa/Cocoa.h>
#import <math.h>

static CGFloat const kPanelWidth = 320.0;
static CGFloat const kInnerWidth = 284.0;
static CGFloat const kRoomHeight = 132.0;

static TXChannelMode const kDefaultMode = TXChannelModeSpatial;
static double const kDefaultMacX = -0.35, kDefaultMacY = -0.10;
static double const kDefaultHPX = 0.35,  kDefaultHPY = -0.10;

static double TXDefaultDouble(NSString *key, double fallback) {
    return [[NSUserDefaults standardUserDefaults] objectForKey:key]
        ? [[NSUserDefaults standardUserDefaults] doubleForKey:key] : fallback;
}

static void TXWidth(NSView *view, CGFloat width) {
    [view.widthAnchor constraintEqualToConstant:width].active = YES;
}

static NSTextField *TXLabel(NSString *text) {
    NSTextField *field = [NSTextField labelWithString:text];
    field.font = [NSFont systemFontOfSize:12];
    field.textColor = NSColor.labelColor;
    return field;
}

static NSBox *TXSeparator(void) {
    NSBox *box = [[NSBox alloc] init];
    box.boxType = NSBoxSeparator;
    TXWidth(box, kInnerWidth);
    return box;
}

static NSView *TXRow(NSView *left, NSView *right) {
    NSView *row = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, kInnerWidth, 20)];
    left.frame  = NSMakeRect(0, 0, 180, 20);
    right.frame = NSMakeRect(184, 0, 100, 20);
    if ([right isKindOfClass:[NSTextField class]]) [(NSTextField *)right setAlignment:NSTextAlignmentRight];
    [row addSubview:left];
    [row addSubview:right];
    [row.widthAnchor constraintEqualToConstant:kInnerWidth].active = YES;
    [row.heightAnchor constraintEqualToConstant:20].active = YES;
    return row;
}

static NSTextField *TXSmallMultiline(NSString *text) {
    NSTextField *field = TXLabel(text);
    field.font = [NSFont systemFontOfSize:10];
    field.textColor = NSColor.tertiaryLabelColor;
    field.preferredMaxLayoutWidth = kInnerWidth;
    field.cell.wraps = YES;
    field.cell.scrollable = NO;
    TXWidth(field, kInnerWidth);
    return field;
}

static NSButton *TXSmallButton(NSString *title, id target, SEL action) {
    NSButton *b = [NSButton buttonWithTitle:title target:target action:action];
    b.bezelStyle = NSBezelStyleRounded;
    b.font = [NSFont systemFontOfSize:10];
    return b;
}

#pragma mark - 可拖动的空间布局视图

@interface TXRoomView : NSView
@property (nonatomic, assign) double macX, macY, homePodX, homePodY;
@property (nonatomic, copy) void (^onPositionsChanged)(double macX, double macY, double hpX, double hpY);
@end

@implementation TXRoomView {
    NSInteger _dragging;   // 0 无，1 本机，2 HomePod
}

- (instancetype)initWithFrame:(NSRect)frameRect {
    if ((self = [super initWithFrame:frameRect])) {
        _macX = kDefaultMacX; _macY = kDefaultMacY;
        _homePodX = kDefaultHPX; _homePodY = kDefaultHPY;
    }
    return self;
}

- (NSRect)plotRect { return NSInsetRect(self.bounds, 16, 14); }

- (NSPoint)pointForX:(double)x y:(double)y {
    NSRect r = [self plotRect];
    return NSMakePoint(r.origin.x + (x + 1.0) * 0.5 * r.size.width,
                       r.origin.y + (y + 1.0) * 0.5 * r.size.height);
}

- (NSPoint)normalizedForPoint:(NSPoint)p {
    NSRect r = [self plotRect];
    double x = (p.x - r.origin.x) / r.size.width * 2.0 - 1.0;
    double y = (p.y - r.origin.y) / r.size.height * 2.0 - 1.0;
    return NSMakePoint(fmin(0.92, fmax(-0.92, x)), fmin(0.92, fmax(-0.92, y)));
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect r = [self plotRect];

    NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:r xRadius:8 yRadius:8];
    [NSColor.controlBackgroundColor setFill];
    [bg fill];
    [NSColor.separatorColor setStroke];
    bg.lineWidth = 1;
    [bg stroke];

    // 网格
    CGFloat dash[] = {2.0, 4.0};
    NSBezierPath *grid = [NSBezierPath bezierPath];
    grid.lineWidth = 0.5;
    [grid setLineDash:dash count:2 phase:0];
    for (NSInteger i = -2; i <= 2; i++) {
        double v = i * 0.5;
        NSPoint a = [self pointForX:v y:-1], b = [self pointForX:v y:1];
        NSPoint c = [self pointForX:-1 y:v], d = [self pointForX:1 y:v];
        [grid moveToPoint:a]; [grid lineToPoint:b];
        [grid moveToPoint:c]; [grid lineToPoint:d];
    }
    [[NSColor.separatorColor colorWithAlphaComponent:0.65] setStroke];
    [grid stroke];

    NSPoint listener = [self pointForX:0 y:-0.85];
    NSPoint mac = [self pointForX:_macX y:_macY];
    NSPoint hp  = [self pointForX:_homePodX y:_homePodY];

    // 听音位到设备的连线
    NSBezierPath *lines = [NSBezierPath bezierPath];
    lines.lineWidth = 1;
    [lines setLineDash:dash count:2 phase:0];
    [lines moveToPoint:listener]; [lines lineToPoint:mac];
    [lines moveToPoint:listener]; [lines lineToPoint:hp];
    [[NSColor.tertiaryLabelColor colorWithAlphaComponent:0.5] setStroke];
    [lines stroke];

    // 听音位
    NSBezierPath *lc = [NSBezierPath bezierPathWithOvalInRect:
        NSMakeRect(listener.x - 6, listener.y - 6, 12, 12)];
    [NSColor.secondaryLabelColor setFill];
    [lc fill];
    NSDictionary *tipAttrs = @{NSFontAttributeName: [NSFont systemFontOfSize:9],
                               NSForegroundColorAttributeName: NSColor.tertiaryLabelColor};
    [@"听音位" drawAtPoint:NSMakePoint(listener.x - 16, listener.y - 20) withAttributes:tipAttrs];

    // 两个设备
    [self drawDeviceAt:mac selected:(_dragging == 1) color:NSColor.controlAccentColor letter:@"M" label:@"MacBook 扬声器"];
    [self drawDeviceAt:hp  selected:(_dragging == 2) color:NSColor.systemOrangeColor  letter:@"H" label:@"HomePod"];
}

- (void)drawDeviceAt:(NSPoint)p selected:(BOOL)selected
               color:(NSColor *)color letter:(NSString *)letter label:(NSString *)label {
    CGFloat radius = 13;
    NSRect circle = NSMakeRect(p.x - radius, p.y - radius, radius * 2, radius * 2);
    if (selected) {
        NSBezierPath *halo = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(circle, -4, -4)];
        [NSColor.labelColor setStroke];
        halo.lineWidth = 1.5;
        [halo stroke];
    }
    NSBezierPath *path = [NSBezierPath bezierPathWithOvalInRect:circle];
    [color setFill];
    [path fill];

    NSDictionary *letterAttrs = @{NSFontAttributeName: [NSFont boldSystemFontOfSize:10],
                                  NSForegroundColorAttributeName: NSColor.whiteColor};
    NSSize sz = [letter sizeWithAttributes:letterAttrs];
    [letter drawAtPoint:NSMakePoint(p.x - sz.width / 2, p.y - sz.height / 2) withAttributes:letterAttrs];

    NSDictionary *labelAttrs = @{NSFontAttributeName: [NSFont systemFontOfSize:9],
                                 NSForegroundColorAttributeName: NSColor.secondaryLabelColor};
    NSSize ls = [label sizeWithAttributes:labelAttrs];
    [label drawAtPoint:NSMakePoint(p.x - ls.width / 2, p.y + radius + 3) withAttributes:labelAttrs];
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    NSPoint mac = [self pointForX:_macX y:_macY];
    NSPoint hp  = [self pointForX:_homePodX y:_homePodY];
    double dm = hypot(p.x - mac.x, p.y - mac.y);
    double dh = hypot(p.x - hp.x, p.y - hp.y);
    _dragging = (dm < 22 && dm <= dh) ? 1 : ((dh < 22) ? 2 : 0);
    self.needsDisplay = YES;
}

- (void)mouseDragged:(NSEvent *)event {
    if (!_dragging) return;
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    NSPoint n = [self normalizedForPoint:p];
    if (_dragging == 1) { _macX = n.x; _macY = n.y; }
    else                { _homePodX = n.x; _homePodY = n.y; }
    if (_onPositionsChanged) _onPositionsChanged(_macX, _macY, _homePodX, _homePodY);
    self.needsDisplay = YES;
}

- (void)mouseUp:(NSEvent *)event {
    (void)event;
    _dragging = 0;
    self.needsDisplay = YES;
}

@end

#pragma mark - 面板

@interface TXPanelViewController : NSViewController
@property (nonatomic, copy) void (^onStateChanged)(void);
- (void)reload;
- (void)showMessage:(NSString *)text;
- (void)clearMessage;
- (void)startEngine:(TXAudioEngine *)engine defaults:(NSUserDefaults *)defaults;
@end

@implementation TXPanelViewController {
    NSTextField *_statusLabel;
    NSTextField *_statusDetailLabel;
    NSTextField *_outputValueLabel;
    NSTextField *_outputHintLabel;
    NSTextField *_syncValueLabel;
    NSTextField *_spatialLabel;
    NSTextField *_permissionLabel;
    NSTextField *_messageLabel;
    NSPopUpButton *_modePopup;
    TXRoomView *_roomView;
    NSSlider *_slider;
    NSButton *_mainButton;
}

- (void)loadView {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSStackView *root = [[NSStackView alloc] init];
    root.orientation = NSUserInterfaceLayoutOrientationVertical;
    root.alignment = NSLayoutAttributeLeading;
    root.spacing = 10;
    root.edgeInsets = NSEdgeInsetsMake(18, 18, 16, 18);
    TXWidth(root, kPanelWidth);
    self.view = root;

    NSTextField *title = TXLabel(@"同响");
    title.font = [NSFont systemFontOfSize:17 weight:NSFontWeightSemibold];
    _statusLabel = TXLabel(@"○ 未启用");
    _statusLabel.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    _statusLabel.textColor = NSColor.tertiaryLabelColor;
    [root addView:TXRow(title, _statusLabel) inGravity:NSStackViewGravityTop];

    _statusDetailLabel = TXSmallMultiline(@"让 HomePod 与 MacBook 扬声器同时出声");
    [root addView:_statusDetailLabel inGravity:NSStackViewGravityTop];

    [root addView:TXSeparator() inGravity:NSStackViewGravityTop];

    NSTextField *outputTitle = TXLabel(@"系统输出（隔空播放）");
    outputTitle.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    outputTitle.textColor = NSColor.secondaryLabelColor;
    _outputValueLabel = TXLabel(@"—");
    _outputValueLabel.font = [NSFont systemFontOfSize:11];
    _outputValueLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [root addView:TXRow(outputTitle, _outputValueLabel) inGravity:NSStackViewGravityTop];

    _outputHintLabel = TXSmallMultiline(@"");
    [root addView:_outputHintLabel inGravity:NSStackViewGravityTop];

    [root addView:TXSeparator() inGravity:NSStackViewGravityTop];

    NSTextField *modeTitle = TXLabel(@"声道模式");
    modeTitle.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    modeTitle.textColor = NSColor.secondaryLabelColor;
    [root addView:modeTitle inGravity:NSStackViewGravityTop];

    _modePopup = [[NSPopUpButton alloc] init];
    [_modePopup addItemsWithTitles:[TXAudioEngine channelModeNames]];
    NSInteger savedMode = [defaults objectForKey:@"TXChannelMode"]
        ? [defaults integerForKey:@"TXChannelMode"] : (NSInteger)kDefaultMode;
    [_modePopup selectItemAtIndex:fmin(fmax(savedMode, 0), (double)[TXAudioEngine channelModeNames].count - 1)];
    _modePopup.target = self;
    _modePopup.action = @selector(modeChanged:);
    TXWidth(_modePopup, kInnerWidth);
    [root addView:_modePopup inGravity:NSStackViewGravityTop];

    [root addView:TXSeparator() inGravity:NSStackViewGravityTop];

    NSTextField *roomTitle = TXLabel(@"空间布局");
    roomTitle.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    roomTitle.textColor = NSColor.secondaryLabelColor;
    [root addView:TXRow(roomTitle, TXSmallButton(@"重置", self, @selector(resetLayout))) inGravity:NSStackViewGravityTop];

    _roomView = [[TXRoomView alloc] initWithFrame:NSMakeRect(0, 0, kInnerWidth, kRoomHeight)];
    _roomView.macX = TXDefaultDouble(@"TXMacX", kDefaultMacX);
    _roomView.macY = TXDefaultDouble(@"TXMacY", kDefaultMacY);
    _roomView.homePodX = TXDefaultDouble(@"TXHomePodX", kDefaultHPX);
    _roomView.homePodY = TXDefaultDouble(@"TXHomePodY", kDefaultHPY);
    TXWidth(_roomView, kInnerWidth);
    [_roomView.heightAnchor constraintEqualToConstant:kRoomHeight].active = YES;
    __weak TXPanelViewController *weakSelf = self;
    _roomView.onPositionsChanged = ^(double macX, double macY, double hpX, double hpY) {
        [[TXAudioEngine sharedEngine] setMacPositionX:macX y:macY];
        [[TXAudioEngine sharedEngine] setHomePodPositionX:hpX y:hpY];
        NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
        [d setDouble:macX forKey:@"TXMacX"]; [d setDouble:macY forKey:@"TXMacY"];
        [d setDouble:hpX forKey:@"TXHomePodX"]; [d setDouble:hpY forKey:@"TXHomePodY"];
        [weakSelf reload];
    };
    [root addView:_roomView inGravity:NSStackViewGravityTop];

    _spatialLabel = TXSmallMultiline(@"拖动设备，左右声道与音量会跟着位置变化");
    [root addView:_spatialLabel inGravity:NSStackViewGravityTop];

    [root addView:TXSeparator() inGravity:NSStackViewGravityTop];

    NSTextField *syncTitle = TXLabel(@"同步校准");
    syncTitle.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    syncTitle.textColor = NSColor.secondaryLabelColor;
    _syncValueLabel = TXLabel(@"自动");
    _syncValueLabel.font = [NSFont systemFontOfSize:11];
    _syncValueLabel.textColor = NSColor.secondaryLabelColor;
    [root addView:TXRow(syncTitle, _syncValueLabel) inGravity:NSStackViewGravityTop];

    _slider = [[NSSlider alloc] init];
    _slider.minValue = 0;
    _slider.maxValue = 3000;
    _slider.doubleValue = [defaults doubleForKey:@"TXSyncMs"];
    _slider.continuous = NO;
    _slider.target = self;
    _slider.action = @selector(sliderChanged:);
    TXWidth(_slider, kInnerWidth);
    [root addView:_slider inGravity:NSStackViewGravityTop];

    [root addView:TXSmallMultiline(@"本机先响就向右拖（通常 1500–2500 ms），归零为自动。")
      inGravity:NSStackViewGravityTop];

    [root addView:TXSeparator() inGravity:NSStackViewGravityTop];

    NSView *permissionRow = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, kInnerWidth, 20)];
    _permissionLabel = TXLabel(@"系统音频录制：启用时授权一次");
    _permissionLabel.font = [NSFont systemFontOfSize:10];
    _permissionLabel.textColor = NSColor.tertiaryLabelColor;
    _permissionLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _permissionLabel.frame = NSMakeRect(0, 2, 190, 16);
    NSButton *privacyButton = TXSmallButton(@"隐私设置", self, @selector(openPrivacySettings));
    privacyButton.frame = NSMakeRect(194, 0, 90, 20);
    [permissionRow addSubview:_permissionLabel];
    [permissionRow addSubview:privacyButton];
    [permissionRow.widthAnchor constraintEqualToConstant:kInnerWidth].active = YES;
    [permissionRow.heightAnchor constraintEqualToConstant:20].active = YES;
    [root addView:permissionRow inGravity:NSStackViewGravityTop];

    _messageLabel = TXSmallMultiline(@"");
    _messageLabel.textColor = NSColor.systemRedColor;
    [root addView:_messageLabel inGravity:NSStackViewGravityTop];

    _mainButton = [[NSButton alloc] init];
    _mainButton.bezelStyle = NSBezelStyleRounded;
    _mainButton.title = @"启用本机扬声器同步输出";
    _mainButton.target = self;
    _mainButton.action = @selector(toggleEnabled);
    _mainButton.bezelColor = NSColor.controlAccentColor;
    _mainButton.contentTintColor = NSColor.whiteColor;
    TXWidth(_mainButton, kInnerWidth);
    [_mainButton.heightAnchor constraintEqualToConstant:30].active = YES;
    [root addView:_mainButton inGravity:NSStackViewGravityTop];

    NSButton *refresh = [NSButton buttonWithTitle:@"刷新" target:self action:@selector(refreshDevices)];
    NSButton *sound   = [NSButton buttonWithTitle:@"声音设置" target:self action:@selector(openSoundSettings)];
    NSButton *quit    = [NSButton buttonWithTitle:@"退出" target:self action:@selector(quitApp)];
    for (NSButton *b in @[refresh, sound, quit]) {
        b.bezelStyle = NSBezelStyleRounded;
        b.font = [NSFont systemFontOfSize:11];
    }
    NSStackView *bottom = [NSStackView stackViewWithViews:@[refresh, sound, quit]];
    bottom.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    bottom.distribution = NSStackViewDistributionFillEqually;
    bottom.spacing = 8;
    TXWidth(bottom, kInnerWidth);
    [root addView:bottom inGravity:NSStackViewGravityTop];
}

#pragma mark 刷新

- (void)reload {
    TXAudioEngine *engine = [TXAudioEngine sharedEngine];
    BOOL running = engine.isRunning;
    TXChannelMode mode = engine.channelMode;

    _statusLabel.stringValue = running ? @"● 运行中" : @"○ 未启用";
    _statusLabel.textColor = running ? NSColor.systemGreenColor : NSColor.tertiaryLabelColor;
    _statusDetailLabel.stringValue = running ? engine.statusText : @"让 HomePod 与 MacBook 扬声器同时出声";

    _outputValueLabel.stringValue = engine.systemOutputName ?: @"—";
    if (engine.systemOutputIsAirPlay) {
        _outputHintLabel.stringValue = @"已连接隔空播放设备，开启后本机扬声器会同时出声";
        _outputHintLabel.textColor = NSColor.tertiaryLabelColor;
    } else {
        _outputHintLabel.stringValue = @"当前系统输出不是 HomePod：点「声音设置」把输出选为 HomePod";
        _outputHintLabel.textColor = NSColor.systemOrangeColor;
    }

    _mainButton.title = running ? @"停止本机扬声器输出" : @"启用本机扬声器同步输出";
    double ms = _slider.doubleValue;
    double autoMs = (engine.estimatedDelayMs > 0) ? engine.estimatedDelayMs : 2000.0;
    _syncValueLabel.stringValue = (ms < 1)
        ? [NSString stringWithFormat:@"自动 · %.0f ms", autoMs]
        : [NSString stringWithFormat:@"+%.0f ms", ms];

    if (mode == TXChannelModeStereoPair || mode == TXChannelModeSpatial) {
        double pan = engine.currentPan;
        NSString *side = pan < -0.05 ? [NSString stringWithFormat:@"本机偏左 %.0f%%", -pan * 100]
                       : pan >  0.05 ? [NSString stringWithFormat:@"本机偏右 %.0f%%", pan * 100]
                                     : @"双设备居中";
        _spatialLabel.stringValue = [NSString stringWithFormat:@"%@ · 本机增益 %.0f%% · HomePod 音量 %.0f%%%@",
                                     side, engine.macGain * 100, engine.homePodGain * 100,
                                     (mode == TXChannelModeSpatial && engine.systemVolumeControllable)
                                        ? @"（跟随距离）" : @""];
        _spatialLabel.textColor = NSColor.tertiaryLabelColor;
    } else {
        _spatialLabel.stringValue = @"当前模式忽略布局；切到「立体声对」或「空间声像」后生效";
        _spatialLabel.textColor = NSColor.tertiaryLabelColor;
    }

    if (!running) {
        _permissionLabel.stringValue = @"系统音频录制：启用时授权一次";
        _permissionLabel.textColor = NSColor.tertiaryLabelColor;
    } else if (engine.audioCaptureAuthorized) {
        _permissionLabel.stringValue = @"已授权 · 不录音不存盘不联网";
        _permissionLabel.textColor = NSColor.systemGreenColor;
    } else if (engine.ioCallbackCount > 20) {
        _permissionLabel.stringValue = @"未授权 · 本机扬声器静音";
        _permissionLabel.textColor = NSColor.systemRedColor;
    } else {
        _permissionLabel.stringValue = @"系统音频录制：检测中…";
        _permissionLabel.textColor = NSColor.secondaryLabelColor;
    }

    if (_onStateChanged) _onStateChanged();
}

- (void)showMessage:(NSString *)text { _messageLabel.stringValue = text; }
- (void)clearMessage { _messageLabel.stringValue = @""; }

#pragma mark 操作

// 创建旁路时系统可能弹出「系统音频录制」授权框并同步等待；放到后台线程，菜单栏不卡住
- (void)startEngine:(TXAudioEngine *)engine defaults:(NSUserDefaults *)defaults {
    __weak TXPanelViewController *weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        BOOL ok = [engine start:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong TXPanelViewController *strongSelf = weakSelf;
            if (!strongSelf) return;
            if (!ok) [strongSelf showMessage:error.localizedDescription ?: @"启动失败"];
            else [strongSelf clearMessage];
            [defaults setBool:engine.isRunning forKey:@"TXEnabled"];
            [strongSelf reload];
        });
    });
}

- (void)toggleEnabled {
    TXAudioEngine *engine = [TXAudioEngine sharedEngine];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];

    if (engine.isRunning) {
        [self clearMessage];
        [engine stop];
        [defaults setBool:NO forKey:@"TXEnabled"];
        [self reload];
    } else {
        [self showMessage:@"正在启用…（首次可能弹出系统音频录制授权）"];
        [self startEngine:engine defaults:defaults];
    }
}

- (void)modeChanged:(id)sender {
    (void)sender;
    NSInteger index = _modePopup.indexOfSelectedItem;
    [TXAudioEngine sharedEngine].channelMode = (TXChannelMode)index;
    [[NSUserDefaults standardUserDefaults] setInteger:index forKey:@"TXChannelMode"];
    [self reload];
}

- (void)resetLayout {
    _roomView.macX = kDefaultMacX; _roomView.macY = kDefaultMacY;
    _roomView.homePodX = kDefaultHPX; _roomView.homePodY = kDefaultHPY;
    _roomView.needsDisplay = YES;
    [[TXAudioEngine sharedEngine] setMacPositionX:kDefaultMacX y:kDefaultMacY];
    [[TXAudioEngine sharedEngine] setHomePodPositionX:kDefaultHPX y:kDefaultHPY];
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setDouble:kDefaultMacX forKey:@"TXMacX"]; [d setDouble:kDefaultMacY forKey:@"TXMacY"];
    [d setDouble:kDefaultHPX forKey:@"TXHomePodX"]; [d setDouble:kDefaultHPY forKey:@"TXHomePodY"];
    [self reload];
}

- (void)sliderChanged:(id)sender {
    (void)sender;
    double ms = _slider.doubleValue;
    [TXAudioEngine sharedEngine].syncLatencyMs = ms;
    [[NSUserDefaults standardUserDefaults] setDouble:ms forKey:@"TXSyncMs"];
    [self reload];
}

- (void)refreshDevices {
    [self clearMessage];
    [[TXAudioEngine sharedEngine] refresh];
    [self reload];
}

- (void)openSoundSettings {
    NSURL *url = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.Sound-Settings.extension"];
    if (![[NSWorkspace sharedWorkspace] openURL:url]) {
        [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.sound"]];
    }
}

- (void)openPrivacySettings {
    NSArray *candidates = @[
        @"x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture",
        @"x-apple.systempreferences:com.apple.Settings.Privacy",
        @"x-apple.systempreferences:com.apple.preference.security",
    ];
    for (NSString *s in candidates) {
        if ([[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:s]]) return;
    }
}

- (void)quitApp { [NSApp terminate:nil]; }

@end

#pragma mark - AppDelegate

@implementation AppDelegate {
    NSStatusItem *_statusItem;
    NSPopover *_popover;
    TXPanelViewController *_panel;
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    // 上次进程被强制结束时可能留下被改过的 HomePod 音量，先补还原
    [[TXAudioEngine sharedEngine] restoreLeftoverSystemVolume];
    [self setupStatusItem];

    _panel = [TXPanelViewController new];
    __weak AppDelegate *weakSelf = self;
    _panel.onStateChanged = ^{
        [weakSelf updateIcon];
        [weakSelf resizePopover];
    };

    _popover = [[NSPopover alloc] init];
    _popover.contentViewController = _panel;
    _popover.behavior = NSPopoverBehaviorTransient;
    _popover.animates = YES;

    TXAudioEngine *engine = [TXAudioEngine sharedEngine];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    engine.syncLatencyMs = [defaults doubleForKey:@"TXSyncMs"];
    NSInteger mode = [defaults objectForKey:@"TXChannelMode"]
        ? [defaults integerForKey:@"TXChannelMode"] : (NSInteger)kDefaultMode;
    engine.channelMode = (TXChannelMode)fmin(fmax(mode, 0), (double)[TXAudioEngine channelModeNames].count - 1);
    [engine setMacPositionX:TXDefaultDouble(@"TXMacX", kDefaultMacX)
                          y:TXDefaultDouble(@"TXMacY", kDefaultMacY)];
    [engine setHomePodPositionX:TXDefaultDouble(@"TXHomePodX", kDefaultHPX)
                              y:TXDefaultDouble(@"TXHomePodY", kDefaultHPY)];

    __weak TXPanelViewController *weakPanel = _panel;
    engine.onStatusChanged = ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakPanel reload];
            [weakSelf updateIcon];
            [weakSelf resizePopover];
        });
    };
    [engine startMonitoring];
    [_panel reload];
    [self updateIcon];

    // 定时刷新：权限提示、系统输出切换、旁路状态都能及时反映
    [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(NSTimer *timer) {
        (void)timer;
        [weakPanel reload];
    }];

    // 诊断：TX_DUMP_LAYOUT=1 时输出面板实际尺寸后退出，不进入正常交互
    if (getenv("TX_DUMP_LAYOUT")) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakPanel.view layoutSubtreeIfNeeded];
            NSSize s = weakPanel.view.fittingSize;
            NSLog(@"TX_LAYOUT %.0f x %.0f", s.width, s.height);
            [NSApp terminate:nil];
        });
        return;
    }

    // 上次是开启状态则自动恢复
    if ([defaults boolForKey:@"TXEnabled"]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakPanel clearMessage];
            [weakPanel startEngine:engine defaults:defaults];
            [weakSelf updateIcon];
        });
    }
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    (void)notification;
    [[TXAudioEngine sharedEngine] stop];
}

- (void)setupStatusItem {
    _statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    _statusItem.button.target = self;
    _statusItem.button.action = @selector(togglePopover:);
    _statusItem.button.toolTip = @"同响 · 双设备输出";
    _statusItem.button.title = @"同响";
}

- (void)updateIcon {
    BOOL running = [TXAudioEngine sharedEngine].isRunning;
    NSImage *image = [NSImage imageWithSystemSymbolName:running ? @"speaker.wave.2.fill" : @"speaker.wave.2"
                                 accessibilityDescription:@"同响"];
    if (image) {
        [image setTemplate:YES];
        _statusItem.button.image = image;
        _statusItem.button.imagePosition = NSImageOnly;
        _statusItem.button.title = @"";
    } else {
        _statusItem.button.title = @"同响";
    }
    _statusItem.button.contentTintColor = running ? NSColor.controlAccentColor : NSColor.secondaryLabelColor;
}

- (void)resizePopover {
    [_panel.view layoutSubtreeIfNeeded];
    NSSize size = _panel.view.fittingSize;
    CGFloat height = MAX(size.height, 220);
    if (fabs(_popover.contentSize.height - height) > 1 || fabs(_popover.contentSize.width - kPanelWidth) > 1) {
        _popover.contentSize = NSMakeSize(kPanelWidth, height);
    }
}

- (void)togglePopover:(id)sender {
    (void)sender;
    if (_popover.isShown) { [_popover close]; return; }
    [self resizePopover];
    [_popover showRelativeToRect:_statusItem.button.bounds
                          ofView:_statusItem.button
                   preferredEdge:NSRectEdgeMinY];
    [NSApp activateIgnoringOtherApps:YES];
}

@end
