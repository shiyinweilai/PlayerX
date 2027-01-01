/**
 * MacAppearance.mm — macOS 外观定制（Objective-C++）
 *
 * 把 NSApp.appearance 强制设为 Dark Aqua：
 *   - 系统标题栏（含红绿灯区域）渲染为深色，与应用 #101012 深色主题协调
 *   - 原生 NSMenu（macOS 菜单栏）、NSOpenPanel 等原生对话框同步变深
 *   - 不受系统"浅色模式"影响，应用观感始终一致
 *
 * 必须在 QGuiApplication 创建之后、任何窗口创建之前调用。
 */
#import <AppKit/AppKit.h>
#include <QSettings>
#include <QString>
#include <QQuickWindow>

void applyMacDarkAppearance() {
    if (@available(macOS 10.14, *)) {
        NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    }
}

// ─── 标题栏「返回」「导出」按钮（原生 AppKit，只在图片剪辑界面显示）──────────
// 登录入口已移到主界面左侧导航栏底部（LeftNavBar.qml），这里不再提供个人中心按钮。
// 标题栏只放「导出」一个按钮（titlebar accessory，layoutAttribute = Right）。
// 「返回主界面」的入口在剪辑页左侧栏最上面的主页图标（ImageEditorLibrary.qml），
// 标题栏不再放返回按钮，避免同一功能出现两个入口。
// 点击回调到 QML：导出 = 剪辑页的「导出」入口。
static void* g_tbCtx = nullptr;
static void (*g_tbExportFn)(void*) = nullptr;
static void (*g_tbPanelFn)(void*) = nullptr;
static void (*g_tbImmersiveFn)(void*) = nullptr;
static void (*g_tbLibraryFn)(void*) = nullptr;
static void (*g_tbFullscreenFn)(void*) = nullptr;
static void (*g_tbMediaBackFn)(void*) = nullptr;
// 导出按钮是否显示（图片剪辑 / 播放对比 / YUV 分析界面显示）
static BOOL g_editorShown = NO;
// 标题栏图标按钮模式：
//   0 = 剪辑：右侧栏折叠 + 沉浸/全屏 + 导出
//   1 = 播放对比：仅导出
//   3 = 媒体分析：返回主界面 + 全屏 + 左侧栏 + 右侧栏 + 导出
static int g_iconMode = 0;
// 导出是否可用（时间线上有片段）；不可用时按钮变淡且不响应点击
static BOOL g_exportEnabled = YES;
static const CGFloat kTbBtnH = 22.0;
// 「导出」是主操作：白底黑字的小胶囊
static const CGFloat kTbExportW = 46.0;
// 图标按钮与「导出」之间、图标按钮相互之间的间距
static const CGFloat kTbIconGap = 4.0;
// 按钮组最左侧的留白
static const CGFloat kTbBtnGap = 4.0;
// 按钮组最右侧的留白（避开窗口右上角圆角，避免导出按钮贴边显得不协调）
static const CGFloat kTbRightGap = 10.0;

// 标题栏小按钮基类：继承 NSControl，同时【吞掉 mouseUp】。
// macOS 的标题栏双击 zoom 是在 mouseUp 阶段检测 clickCount==2 触发的；
// 只要把 mouseUp 重写为空、不向上冒泡，NSWindow 就收不到双击事件，不会 zoom。
// mouseDown 不判断 clickCount：双击当两次单击处理（快速两次 onClick=两次 toggle）。
@interface PXTitleBarButton : NSControl
@property (nonatomic, copy) void (^onClick)(void);
@end
@implementation PXTitleBarButton
- (void)mouseDown:(NSEvent*)e {
    if (self.onClick) self.onClick();
}
- (void)mouseUp:(NSEvent*)e {
    // 关键：吞掉 mouseUp，阻止事件冒泡到 NSWindow 触发双击 zoom。
    // （不要调用 [super mouseUp:]，否则会沿 responder 链传到 NSWindow。）
}
- (BOOL)acceptsFirstMouse:(NSEvent*)e { return YES; }
- (void)resetCursorRects {
    [self addCursorRect:self.bounds cursor:[NSCursor pointingHandCursor]];
}
@end

// ── 两个图标按钮的状态 ──
// panelCollapsed：剪辑页右侧属性面板是否被收起（收起时图标切换为「展开面板」）
// immersive：剪辑页是否处于沉浸模式（沉浸时图标为「恢复面板」，否则为「放大预览区」）
static BOOL g_panelCollapsed = NO;
static BOOL g_immersive = NO;
static BOOL g_libraryCollapsed = NO;
static PXTitleBarButton* g_panelBtn = nil;
static PXTitleBarButton* g_immersiveBtn = nil;
static PXTitleBarButton* g_libraryBtn = nil;
static PXTitleBarButton* g_mediaBackBtn = nil;

@class PXExportBtnView;
static PXExportBtnView* g_exportBtn = nil;
static NSView* g_exportContainer = nil;
static NSTitlebarAccessoryViewController* g_exportAcc = nil;

// 「返回主界面」图标按钮：房子（媒体分析右上角），绘制尺寸严格 16×16
// 注意：AppKit 的 NSView 坐标系原点在左下，y 向上；屋顶要在上方，
// 因此屋顶 y 值应大于屋身底部 y 值（与 QML Canvas 的 y 向下写法相反）。
@interface PXMediaBackBtnView : PXTitleBarButton @end
@implementation PXMediaBackBtnView
- (void)drawRect:(NSRect)dirtyRect {
    NSColor* fg = [NSColor labelColor];
    NSRect b = self.bounds;
    CGFloat iconS = 16.0;
    CGFloat x0 = (b.size.width - iconS) / 2.0;
    CGFloat y0 = (b.size.height - iconS) / 2.0;
    [fg setStroke];
    NSBezierPath* p = [NSBezierPath bezierPath];
    // 屋顶：左(1.2, 8.8) → 顶(8, 15.2) → 右(14.8, 8.8)
    [p moveToPoint:NSMakePoint(x0 + 1.2, y0 + 8.8)];
    [p lineToPoint:NSMakePoint(x0 + 8.0, y0 + 15.2)];
    [p lineToPoint:NSMakePoint(x0 + 14.8, y0 + 8.8)];
    // 屋身：上边在 y=9.4，底部在 y=1.2（AppKit y 向上）
    [p moveToPoint:NSMakePoint(x0 + 3.0, y0 + 9.4)];
    [p lineToPoint:NSMakePoint(x0 + 3.0, y0 + 1.2)];
    [p lineToPoint:NSMakePoint(x0 + 13.0, y0 + 1.2)];
    [p lineToPoint:NSMakePoint(x0 + 13.0, y0 + 9.4)];
    p.lineWidth = 1.4;
    [p stroke];
}
@end

// 「展开/收起面板」图标按钮：圆角方框 + 靠右竖线 + 右侧栏展开时右半填充
// 图标尺寸 16×16；右侧填充只在保存/恢复图形状态期间裁剪，
// 不裁掉外框描边（否则按钮会视觉缩小一圈）
@interface PXPanelBtnView : PXTitleBarButton @end
@implementation PXPanelBtnView
- (void)drawRect:(NSRect)dirtyRect {
    NSColor* fg = [NSColor labelColor];
    NSRect b = self.bounds;
    CGFloat iconS = 16.0;
    CGFloat x0 = (b.size.width - iconS) / 2.0;
    CGFloat y0 = (b.size.height - iconS) / 2.0;
    NSRect frame = NSMakeRect(x0, y0, iconS, iconS);
    NSBezierPath* box = [NSBezierPath bezierPathWithRoundedRect:frame xRadius:2.5 yRadius:2.5];
    CGFloat divX = frame.origin.x + 12.0;   // 竖线靠右，约 75% 处

    // 右侧栏打开时：右侧区域（竖线右边）白色填充，随圆角裁切。
    // 必须包在 saveGraphicsState / restoreGraphicsState 里，否则 addClip
    // 会一直作用到后面的 box/div 描边，把外框裁掉一圈导致按钮看起来变小。
    if (!g_panelCollapsed) {
        NSGraphicsContext* ctx = [NSGraphicsContext currentContext];
        [ctx saveGraphicsState];
        [box addClip];
        NSRect right = NSMakeRect(divX, frame.origin.y,
                                  NSMaxX(frame) - divX, frame.size.height);
        [fg setFill];
        [NSBezierPath fillRect:right];
        [ctx restoreGraphicsState];
    }

    [fg setStroke];
    box.lineWidth = 1.4;
    [box stroke];
    // 竖线靠右（左宽右窄，右侧栏视觉）
    NSBezierPath* div = [NSBezierPath bezierPath];
    [div moveToPoint:NSMakePoint(divX, frame.origin.y + 1.2)];
    [div lineToPoint:NSMakePoint(divX, NSMaxY(frame) - 1.2)];
    div.lineWidth = 1.4;
    [div stroke];
}
@end

// 「展开/收起左侧栏」图标按钮：方框 + 靠左竖线 + 左侧栏展开时左侧填充（与右侧栏按钮镜像）
@interface PXLibraryBtnView : PXTitleBarButton @end
@implementation PXLibraryBtnView
- (void)drawRect:(NSRect)dirtyRect {
    NSColor* fg = [NSColor labelColor];
    NSRect b = self.bounds;
    CGFloat iconS = 16.0;
    CGFloat x0 = (b.size.width - iconS) / 2.0;
    CGFloat y0 = (b.size.height - iconS) / 2.0;
    NSRect frame = NSMakeRect(x0, y0, iconS, iconS);
    NSBezierPath* box = [NSBezierPath bezierPathWithRoundedRect:frame xRadius:2.5 yRadius:2.5];
    CGFloat divX = frame.origin.x + 4.0;   // 竖线靠左，约 25% 处

    if (!g_libraryCollapsed) {
        NSGraphicsContext* ctx = [NSGraphicsContext currentContext];
        [ctx saveGraphicsState];
        [box addClip];
        NSRect left = NSMakeRect(frame.origin.x, frame.origin.y,
                                 divX - frame.origin.x, frame.size.height);
        [fg setFill];
        [NSBezierPath fillRect:left];
        [ctx restoreGraphicsState];
    }

    [fg setStroke];
    box.lineWidth = 1.4;
    [box stroke];
    NSBezierPath* div = [NSBezierPath bezierPath];
    [div moveToPoint:NSMakePoint(divX, frame.origin.y + 1.2)];
    [div lineToPoint:NSMakePoint(divX, NSMaxY(frame) - 1.2)];
    div.lineWidth = 1.4;
    [div stroke];
}
@end

// 「放大预览区 / 恢复面板」图标按钮：四角括号样式（expand / collapse）
// 与左侧方框+竖线图标同跨度 14pt（4..18）、同线宽 1.4pt
@interface PXImmersiveBtnView : PXTitleBarButton @end
@implementation PXImmersiveBtnView
- (void)drawRect:(NSRect)dirtyRect {
    NSColor* fg = [NSColor labelColor];
    NSRect b = self.bounds;
    CGFloat x0 = (b.size.width - 22.0) / 2.0 + 4.0;
    CGFloat x1 = x0 + 14.0;
    CGFloat y0 = (b.size.height - 22.0) / 2.0 + 4.0;
    CGFloat y1 = y0 + 14.0;
    CGFloat L = 5.0;
    [fg setStroke];
    NSBezierPath* p = [NSBezierPath bezierPath];
    if (!g_immersive) {
        // expand：四角朝外
        [p moveToPoint:NSMakePoint(x0, y0 + L)]; [p lineToPoint:NSMakePoint(x0, y0)]; [p lineToPoint:NSMakePoint(x0 + L, y0)];
        [p moveToPoint:NSMakePoint(x1 - L, y0)]; [p lineToPoint:NSMakePoint(x1, y0)]; [p lineToPoint:NSMakePoint(x1, y0 + L)];
        [p moveToPoint:NSMakePoint(x1, y1 - L)]; [p lineToPoint:NSMakePoint(x1, y1)]; [p lineToPoint:NSMakePoint(x1 - L, y1)];
        [p moveToPoint:NSMakePoint(x0 + L, y1)]; [p lineToPoint:NSMakePoint(x0, y1)]; [p lineToPoint:NSMakePoint(x0, y1 - L)];
    } else {
        // collapse：四角朝内（内收方框）
        [p moveToPoint:NSMakePoint(x0 + L, y0 + L)]; [p lineToPoint:NSMakePoint(x0, y0 + L)]; [p lineToPoint:NSMakePoint(x0, y0)]; [p lineToPoint:NSMakePoint(x0 + L, y0)];
        [p moveToPoint:NSMakePoint(x1 - L, y0)]; [p lineToPoint:NSMakePoint(x1, y0)]; [p lineToPoint:NSMakePoint(x1, y0 + L)];
        [p moveToPoint:NSMakePoint(x1, y1 - L)]; [p lineToPoint:NSMakePoint(x1, y1)]; [p lineToPoint:NSMakePoint(x1 - L, y1)];
        [p moveToPoint:NSMakePoint(x0 + L, y1)]; [p lineToPoint:NSMakePoint(x0, y1)]; [p lineToPoint:NSMakePoint(x0, y1 - L)];
    }
    p.lineWidth = 1.4;
    [p stroke];
}
@end

// 导出：白色圆角胶囊 + 深色「导出」文字
@interface PXExportBtnView : PXTitleBarButton @end
@implementation PXExportBtnView
- (void)drawRect:(NSRect)dirtyRect {
    BOOL on = g_exportEnabled;
    NSRect r = self.bounds;
    NSBezierPath* box = [NSBezierPath bezierPathWithRoundedRect:r xRadius:4.0 yRadius:4.0];
    // 可用：白底；不可用：浅灰底
    [(on ? [NSColor whiteColor] : [NSColor colorWithWhite:1.0 alpha:0.28]) setFill];
    [box fill];

    NSString* text = @"导出";
    NSFont* font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    NSDictionary* attrs = @{ NSFontAttributeName: font,
                             NSForegroundColorAttributeName: [NSColor blackColor] };
    NSAttributedString* s = [[NSAttributedString alloc] initWithString:text attributes:attrs];
    NSSize sz = [s size];
    // 垂直居中，并向下微调 0.5 让中文在胶囊里视觉居中
    NSRect dr = NSMakeRect((r.size.width - sz.width) / 2.0,
                           (r.size.height - sz.height) / 2.0 - 0.5,
                           sz.width, sz.height);
    [s drawInRect:dr];
}
- (void)mouseDown:(NSEvent*)e {
    if (!g_exportEnabled) return;   // 时间线为空时导出不可用
    [super mouseDown:e];
}
@end

void installTitleBarEditorButtons(QQuickWindow* win, void* ctx,
                                  void(*exportFn)(void*), void(*panelFn)(void*), void(*immersiveFn)(void*),
                                  void(*libraryFn)(void*), void(*fullscreenFn)(void*),
                                  void(*mediaBackFn)(void*)) {
    g_tbCtx = ctx;
    g_tbExportFn = exportFn;
    g_tbPanelFn = panelFn;
    g_tbImmersiveFn = immersiveFn;
    g_tbLibraryFn = libraryFn;
    g_tbFullscreenFn = fullscreenFn;
    g_tbMediaBackFn = mediaBackFn;
    if (!win) return;
    NSView* view = reinterpret_cast<NSView*>(win->winId());
    NSWindow* nswin = [view window];
    if (!nswin) return;

    CGFloat iconW = 26.0;
    // 从左到右：返回主界面、全屏、左侧栏开关、右侧栏开关、导出（导出在最右侧）
    CGFloat x = kTbBtnGap;
    g_mediaBackBtn = [[PXMediaBackBtnView alloc] initWithFrame:NSMakeRect(x, 3, iconW, kTbBtnH)];
    g_mediaBackBtn.onClick = ^{ if (g_tbMediaBackFn) g_tbMediaBackFn(g_tbCtx); };
    x += iconW + kTbIconGap;
    g_immersiveBtn = [[PXImmersiveBtnView alloc] initWithFrame:NSMakeRect(x, 3, iconW, kTbBtnH)];
    g_immersiveBtn.onClick = ^{ if (g_tbFullscreenFn) g_tbFullscreenFn(g_tbCtx); };
    x += iconW + kTbIconGap;
    g_libraryBtn = [[PXLibraryBtnView alloc] initWithFrame:NSMakeRect(x, 3, iconW, kTbBtnH)];
    g_libraryBtn.onClick = ^{ if (g_tbLibraryFn) g_tbLibraryFn(g_tbCtx); };
    x += iconW + kTbIconGap;
    g_panelBtn = [[PXPanelBtnView alloc] initWithFrame:NSMakeRect(x, 3, iconW, kTbBtnH)];
    g_panelBtn.onClick = ^{ if (g_tbPanelFn) g_tbPanelFn(g_tbCtx); };
    x += iconW + kTbIconGap;
    g_exportBtn = [[PXExportBtnView alloc] initWithFrame:NSMakeRect(x, 3, kTbExportW, kTbBtnH)];
    g_exportBtn.onClick = ^{ if (g_tbExportFn) g_tbExportFn(g_tbCtx); };
    // x 已包含左侧 kTbBtnGap，右侧只再补 kTbRightGap，避免重复计算
    CGFloat totalW = x + kTbExportW + kTbRightGap;
    g_exportContainer = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, totalW, 28)];
    [g_exportContainer addSubview:g_exportBtn];
    [g_exportContainer addSubview:g_panelBtn];
    [g_exportContainer addSubview:g_libraryBtn];
    [g_exportContainer addSubview:g_immersiveBtn];
    [g_exportContainer addSubview:g_mediaBackBtn];
    g_exportAcc = [[NSTitlebarAccessoryViewController alloc] init];
    g_exportAcc.layoutAttribute = NSLayoutAttributeRight;
    g_exportAcc.view = g_exportContainer;
    [nswin addTitlebarAccessoryViewController:g_exportAcc];

    // 默认隐藏；QML 进入剪辑界面时再显示
    g_exportContainer.hidden = YES;
}

// ─── 剪辑按钮状态同步 ───────────────────────────────────────────────────
// shown：是否在剪辑界面；exportEnabled：时间线上是否有片段；
// panelCollapsed：右侧属性面板是否收起；immersive：是否沉浸模式
void updateTitleBarEditorButtons(bool shown, bool exportEnabled,
                                 bool panelCollapsed, bool immersive, int iconMode,
                                 bool libraryCollapsed, bool mediaBackShown) {
    BOOL sh = shown ? YES : NO;
    BOOL en = exportEnabled ? YES : NO;
    BOOL pc = panelCollapsed ? YES : NO;
    BOOL im = immersive ? YES : NO;
    BOOL lc = libraryCollapsed ? YES : NO;
    BOOL mb = mediaBackShown ? YES : NO;
    int mode = iconMode;
    if (sh == g_editorShown && en == g_exportEnabled
            && pc == g_panelCollapsed && im == g_immersive
            && mode == g_iconMode && lc == g_libraryCollapsed
            && mb == (g_mediaBackBtn && !g_mediaBackBtn.hidden)) return;
    g_editorShown = sh;
    g_exportEnabled = en;
    g_panelCollapsed = pc;
    g_immersive = im;
    g_iconMode = mode;
    g_libraryCollapsed = lc;
    g_exportContainer.hidden = !sh;
    // mode 0=剪辑（右侧栏+沉浸）、1=播放对比（仅导出）、3=媒体分析（返回+全屏+左右侧栏+导出）
    const BOOL isMedia = (mode == 3);
    const BOOL showPanel = (mode == 0 || isMedia) ? YES : NO;
    const BOOL showImmersive = (mode == 0 || isMedia) ? YES : NO;
    const BOOL showLibrary = isMedia ? YES : NO;
    const BOOL showBack = (isMedia && mb) ? YES : NO;
    g_panelBtn.hidden = !showPanel;
    g_immersiveBtn.hidden = !showImmersive;
    g_libraryBtn.hidden = !showLibrary;
    g_mediaBackBtn.hidden = !showBack;
    [g_exportBtn setNeedsDisplay:YES];
    [g_panelBtn setNeedsDisplay:YES];
    [g_immersiveBtn setNeedsDisplay:YES];
    [g_libraryBtn setNeedsDisplay:YES];
    [g_mediaBackBtn setNeedsDisplay:YES];
}

// ─── 标题栏「公告文字」（原生 AppKit，嵌进系统标题栏，不占内容区）──────────
// 用 NSTitlebarAccessoryViewController + layoutAttribute=Left 把一段可横向
// 滚动的黄色文字放进系统标题栏（红绿灯右侧、窗口标题位置），完全不占用
// 内容区空间。
//
// 滚动策略：文字宽度 ≤ 可用宽度 → 居中静止；超出 → 左右往复（pingpong）
// 滚动，两端各停顿 1.2s 让用户看清首尾，速度约 30ms/px。
// 用 NSTimer 驱动（20fps 重绘），轻量、不阻塞主线程。
// 公告文字垂直微调：正值 = 下移，负值 = 上移（单位 pt）。
// 实测按红绿灯 centerY 对齐后文字仍偏上，用这个常量补偿；要再调改这一个数即可。
#define NOTICE_DY 5.0

// 公告文字字体：统一抽出来，保证「测宽」与「绘制」两处用同一字号，
// 否则会出现宽度算错、滚动判定失真。13px semibold 比原来的 11px 更醒目。
static NSFont* PXNoticeFont(void) {
    return [NSFont systemFontOfSize:13.0 weight:NSFontWeightSemibold];
}

@interface PXNoticeTextView : NSView
@property (nonatomic, copy) NSString* noticeText;
@property (nonatomic, strong) NSTimer* timer;
@property (nonatomic, assign) CGFloat offset;      // 当前横向偏移（≤0）
@property (nonatomic, assign) CGFloat dir;         // 1 = 右移（露出尾部），-1 = 回退
@property (nonatomic, assign) CGFloat pauseLeft;   // 剩余停顿（秒）
@property (nonatomic, assign) CGFloat textW;       // 文字自然宽度
@property (nonatomic, assign) CGFloat boxW;        // 可用宽度
@property (nonatomic, assign) CGFloat phase;       // 呼吸相位（0→2π 循环）
@end

@implementation PXNoticeTextView

- (instancetype)initWithFrame:(NSRect)f text:(NSString*)t {
    if ((self = [super initWithFrame:f])) {
        _noticeText = [t copy];
        _offset = 0;
        _phase = 0;
        _dir = 1;
        _pauseLeft = 1.2;
        [self recomputeMetrics];
        // 20fps 驱动滚动（标题栏条很窄，60fps 没必要，省 CPU）。
        // 用 target-action 形式（MRC 下不能用 __weak block），
        // timer 持有 self 并在 dealloc 中 invalidate，不会泄漏。
        _timer = [NSTimer scheduledTimerWithTimeInterval:1.0/20.0
                                                  target:self
                                                selector:@selector(tick)
                                                userInfo:nil
                                                 repeats:YES];
    }
    return self;
}

- (void)dealloc {
    [_timer invalidate];
}

// 重新计算文字宽度 / 可用宽度；放不下才标记为需要滚动。
- (void)recomputeMetrics {
    NSFont* font = PXNoticeFont();
    NSDictionary* attrs = @{ NSFontAttributeName: font };
    _textW = [_noticeText sizeWithAttributes:attrs].width;
    _boxW = self.bounds.size.width;
    if (_textW <= _boxW) {
        _offset = (_boxW - _textW) / 2.0;   // 居中静止
    }
}

- (void)setFrameSize:(NSSize)s {
    [super setFrameSize:s];
    [self recomputeMetrics];
}

- (BOOL)needsScroll { return _textW > _boxW; }

// 呼吸效果：2.6 秒一个循环（0.38Hz）。比常见 1s 更慢，
// 靠余光可见的持续明暗变化吸引注意，又不会快到令人烦躁。
- (CGFloat)breathSeconds { return 2.6; }

- (void)tick {
    // 【呼吸一律推进】无论是否需要滚动都累加相位并请求重绘，
    // 否则文字放得下（不滚动）时 tick 直接 return，呼吸就完全不动了。
    _phase += (1.0/20.0) / [self breathSeconds] * 2.0 * M_PI;
    if (_phase > 2.0 * M_PI) _phase -= 2.0 * M_PI;
    [self setNeedsDisplay:YES];

    if (![self needsScroll]) return;
    if (_pauseLeft > 0) {
        _pauseLeft -= 1.0/20.0;
        if (_pauseLeft <= 0) _pauseLeft = 0;
        return;
    }
    CGFloat maxOff = _boxW - _textW;        // 负值：能露到尾部的最左偏移
    CGFloat speed = 30.0;                   // px/s（约 30ms/px）
    CGFloat step = speed / 20.0;
    _offset += (_dir > 0 ? -step : step);   // dir>0：向左推进（露出尾部）
    if (_offset <= maxOff) {                // 到达尾部 → 停顿后回退
        _offset = maxOff;
        _dir = -1;
        _pauseLeft = 1.2;
    } else if (_offset >= 0) {              // 回到开头 → 停顿后再推进
        _offset = 0;
        _dir = 1;
        _pauseLeft = 1.2;
    }
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect {
    NSFont* font = PXNoticeFont();

    // ─── 呼吸配色：亮黄 ⇄ 琥珀橙，靠余光可感知的明暗脉动吸引注意 ───
    // 只做亮度/饱和度的小幅变化，不做色相跳变、不做渐变扫光：
    // 简约、不刺眼，也不影响深色/浅色两种标题栏下的可读性。
    // 相位 sin 映射 0→1：0 = 暗（琥珀橙），1 = 亮（亮黄）。
    CGFloat k = (sin(_phase) + 1.0) * 0.5;      // 0…1
    CGFloat r = 0.72 + 0.28 * k;                // 0.72 → 1.00
    CGFloat g = 0.45 + 0.385 * k;               // 0.45 → 0.835
    CGFloat b = 0.10 + 0.19 * k;                // 0.10 → 0.29
    NSColor* fg = [NSColor colorWithSRGBRed:r green:g blue:b alpha:1.0];

    NSMutableDictionary* attrs = [NSMutableDictionary dictionaryWithDictionary:@{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: fg
    }];
    // 极轻投影：暗相位时文字不至于糊进深色标题栏，仅作可读性保底。
    static NSShadow* sh = nil;
    if (!sh) {
        sh = [[NSShadow alloc] init];
        sh.shadowColor = [NSColor colorWithWhite:0.0 alpha:0.35];
        sh.shadowOffset = NSMakeSize(0, -0.5);
        sh.shadowBlurRadius = 1.0;
    }
    attrs[NSShadowAttributeName] = sh;

    // 垂直精确居中：用字体度量（ascender 向上为正、descender 向下为负）
    // 算出真实墨迹高度，再按容器高（28，即标准标题栏高）居中，
    // 避免原来用固定 12 估算导致的偏上。
    CGFloat textH = font.ascender - font.descender;
    CGFloat y = (self.bounds.size.height - textH) / 2.0 - font.descender;
    [_noticeText drawAtPoint:NSMakePoint(_offset, y) withAttributes:attrs];
}
@end

// 当前安装的标题栏公告视图（全局仅一个主窗口），供显隐控制使用。
static PXNoticeTextView* g_noticeView = nil;

void installTitleBarNotice(QQuickWindow* win, const char* text) {
    if (!win || !text || !*text) return;
    NSView* view = reinterpret_cast<NSView*>(win->winId());
    NSWindow* nswin = [view window];
    if (!nswin) return;

    NSString* t = [NSString stringWithUTF8String:text];

    // 不用 NSTitlebarAccessoryViewController 的 Left/Right —— 那两种
    // layoutAttribute 会顶替/压缩系统标题「PlayerX」的位置。
    // 改为：把一段透明 overlay 直接叠在标题栏视图（NSThemeFrame）上，
    //   高 28（标准标题栏高）、贴顶、水平居中、宽度 = 标题栏宽 × 0.5。
    // 系统标题原样保留在左（红绿灯右侧），公告在中间，两者不重叠；
    // overlay 背景透明、只画中间这一条文字，不遮挡任何原生控件。
    NSView* themeFrame = nswin.contentView.superview;   // NSThemeFrame
    if (!themeFrame) return;

    PXNoticeTextView* notice = [[PXNoticeTextView alloc] initWithFrame:NSMakeRect(0, 0, 400, 28)
                                                                 text:t];
    notice.translatesAutoresizingMaskIntoConstraints = NO;
    [themeFrame addSubview:notice];

    // 垂直定位不用「高 28 + 贴顶」—— NSThemeFrame 顶部还包含窗口边框/圆角区，
    // 那样算出的几何中心比标题栏视觉中心偏上（这就是之前没居中的原因）。
    // 改为：以红绿灯（关闭按钮）的垂直中心为基准，它就是标题栏的视觉中心线。
    NSMutableArray* cons = [NSMutableArray array];
    [cons addObject:[notice.centerXAnchor constraintEqualToAnchor:themeFrame.centerXAnchor]];
    // 宽度取标题栏 60%：给文字足够空间，又不会延伸到左侧标题区。
    [cons addObject:[notice.widthAnchor constraintEqualToAnchor:themeFrame.widthAnchor multiplier:0.6]];
    // 高度略大于字号（13px 字 + 上下余量），文字在容器内再精确居中。
    [cons addObject:[notice.heightAnchor constraintEqualToConstant:20.0]];

    NSButton* closeBtn = [nswin standardWindowButton:NSWindowCloseButton];
    if (closeBtn) {
        // NOTICE_DY：整体垂直微调（正值 = 下移，负值 = 上移）。
        // 红绿灯是系统按钮、走 autoresizing mask，约束到它的 centerY 未必
        // 完全生效，实测文字仍偏上，故用这个常量做人工补偿，按需再调。
        [cons addObject:[notice.centerYAnchor constraintEqualToAnchor:closeBtn.centerYAnchor
                                                            constant:NOTICE_DY]];
    } else {
        // 兜底：拿不到红绿灯时贴顶 + 偏移
        [cons addObject:[notice.topAnchor constraintEqualToAnchor:themeFrame.topAnchor
                                                        constant:4.0 + NOTICE_DY]];
    }
    [NSLayoutConstraint activateConstraints:cons];

    g_noticeView = notice;   // 供 setTitleBarNoticeVisible() 控制显隐
}

// 显示/隐藏标题栏公告（由 NoticeBarBridge 从 QML 按当前 tab 调用）。
void setTitleBarNoticeVisible(bool visible) {
    if (!g_noticeView) return;
    [g_noticeView setHidden:(visible ? NO : YES)];
}

// ─── 菜单栏"点击守卫"（含登录菜单展开拦截）─────────────────────────────
// 两条需求合一：
//  1) 禁止悬停滑入切换：点开一个下拉后，鼠标未点击直接滑到相邻菜单，
//     macOS 默认会跟踪切换展开 —— 拦截掉，必须显式点击才展开。
//  2) 「登录 / 评分人名字」点击直接弹信息面板，永不出现下拉。
//
// 判定原理（跟踪会话状态机，不依赖鼠标事件）：
//   实测菜单栏点击不经过本地/全局事件监听器（WindowServer 直发），
//   唯一可靠 hook 点是 NSMenuDelegate 的 menuWillOpen:（渲染前）。
//   点击 vs 悬停滑入的区分：二者都会先 didClose 旧菜单再 willOpen 新菜单
//   （所以"某菜单是否打开着"区分不了），但悬停滑入发生在【同一次连续的
//   菜单栏跟踪会话】内，而每次显式点击都会先结束旧会话、再开启新会话。
//   主菜单栏（NSApp.mainMenu）的 NSMenuDidBegin/EndTrackingNotification
//   正好标记会话边界（同步派发，保证时序）：
//   · Begin/End → 复位"本会话已有菜单展开"标记；
//   · willOpen 时标记为真 → 同会话内的再次展开 = 悬停滑入 → 取消；
//   · 标记为假 → 新会话首次展开 = 显式点击 → 放行（登录菜单：取消+弹面板）。
//   兜底：若系统版本不发主菜单栏跟踪通知（g_seenTrackingNotif 恒假），
//   守卫退化为不拦截任何展开，保证点击功能不受新问题影响。
//
// 注意：守卫包装 Qt 原有的 NSMenuDelegate（QCocoaNSMenuDelegate），
// menuWillOpen/menuDidClose 之外的调用（menuNeedsUpdate: 等动态项同步）
// 全部转发，不影响菜单内容刷新。
// Qt 重同步/重建菜单会重置 delegate，故用 1s 定时器 + 激活通知自愈重挂。
// 子菜单（如 设置 ▸ 布局）不挂守卫，照常悬停展开。
// 已知边角：键盘菜单导航的左右方向键切换在同一会话内，会被拦一次。

static void (*g_loginMenuFn)(void*) = nullptr;
static void *g_loginMenuCtx = nullptr;
static NSTimeInterval g_lastLoginFire = 0;   // 上次信息面板触发时刻（去重用）
static BOOL g_trackingMenuOpened = NO;       // 本次跟踪会话内是否已展开过菜单
static BOOL g_seenTrackingNotif = NO;        // 是否收到过主菜单栏跟踪通知（兜底用）

// 触发登录信息面板（0.5s 内去重）
static void px_fireLoginDialog() {
    NSTimeInterval now = [NSProcessInfo processInfo].systemUptime;
    if (now - g_lastLoginFire < 0.5) return;
    g_lastLoginFire = now;
    if (g_loginMenuFn) g_loginMenuFn(g_loginMenuCtx);
}

// 判定某一级菜单是否为登录菜单：标题 =「登录」或当前评分人名（QSettings）。
// 【不要用位置/索引兜底】——菜单布局会变（旧布局是 Apple/文件/设置/帮助/登录，
// 现布局是 Apple/文件/播放对比/YUV分析/通用/帮助/登录），用 index 兜底会把
// 「通用」误判成登录菜单，导致点击"通用"弹出个人信息面板。
static BOOL px_isLoginMenu(NSMenu *menu, NSInteger index) {
    (void)index;   // 保留参数仅为兼容调用点，刻意不使用
    NSString *t = menu.title ?: @"";
    if ([t isEqualToString:@"登录"]) return YES;
    QSettings s(QStringLiteral("PlayerX"), QStringLiteral("PlayerX"));
    NSString *rater = s.value(QStringLiteral("rating/user")).toString().toNSString();
    if (rater.length > 0 && [t isEqualToString:rater]) return YES;
    return NO;
}

@interface PXTopMenuGuard : NSObject <NSMenuDelegate>
@property(nonatomic, assign) BOOL isLogin;
@property(nonatomic, assign) id<NSMenuDelegate> orig;   // Qt 原 delegate（可 nil）
@end

@implementation PXTopMenuGuard
- (void)menuWillOpen:(NSMenu *)menu {
    // 同会话内的再次展开 = 悬停滑入（未收到主菜单栏跟踪通知时该判定停用，
    // 守卫退化为全放行，确保点击功能不受影响）
    const BOOL hoverSwitch = g_seenTrackingNotif && g_trackingMenuOpened;
    if (self.isLogin) {
        // 登录：任何情况都不展开下拉；仅"新会话首次展开（点击）"才弹面板
        [menu cancelTrackingWithoutAnimation];
        if (!hoverSwitch) px_fireLoginDialog();
        return;
    }
    if (hoverSwitch) {
        [menu cancelTrackingWithoutAnimation];
        return;
    }
    g_trackingMenuOpened = YES;
    if ([self.orig respondsToSelector:@selector(menuWillOpen:)])
        [self.orig menuWillOpen:menu];
}
- (void)menuDidClose:(NSMenu *)menu {
    // 注意：此处【不】复位 g_trackingMenuOpened —— 悬停滑入与点击切换
    // 都会先 didClose 旧菜单，复位由主菜单栏 End/Begin 跟踪通知负责。
    if ([self.orig respondsToSelector:@selector(menuDidClose:)])
        [self.orig menuDidClose:menu];
}
// 其余 NSMenuDelegate 方法（menuNeedsUpdate: / willHighlightItem: 等）
// 全部转发给 Qt 原 delegate，保证菜单项动态状态正常同步
- (id)forwardingTargetForSelector:(SEL)sel { return self.orig; }
- (BOOL)respondsToSelector:(SEL)sel {
    return [super respondsToSelector:sel] || [self.orig respondsToSelector:sel];
}
@end

// 给全部一级菜单挂/补挂守卫（Apple 菜单除外；QtWindowMenu 跳过）。
// Qt 重建菜单后 delegate 丢失，本函数幂等，可反复调用。
static void px_installGuards() {
    NSMenu *mainMenu = [NSApp mainMenu];
    if (!mainMenu) return;
    NSArray<NSMenuItem*> *items = mainMenu.itemArray;
    for (NSUInteger i = 0; i < items.count; ++i) {
        NSMenu *sub = items[i].submenu;
        if (!sub) continue;
        if ([sub.title isEqualToString:@"QtWindowMenu"]) continue;
        if ([sub.delegate isKindOfClass:[PXTopMenuGuard class]]) continue;   // 已挂
        PXTopMenuGuard *gd = [PXTopMenuGuard new];
        gd.isLogin = px_isLoginMenu(sub, (NSInteger)i);
        gd.orig = sub.delegate;   // 保留 Qt 原 delegate 以便转发
        sub.delegate = gd;
    }
}

// ctx/fn：回调上下文与函数（main.cpp 注入，内部 invokeMethod 到 QML 根对象）
void installLoginMenuSuppressor(void* ctx, void(*fn)(void*)) {
    g_loginMenuCtx = ctx;
    g_loginMenuFn = fn;
    dispatch_async(dispatch_get_main_queue(), ^{
        px_installGuards();
        // 自愈重挂：应用激活时 + 1s 周期（Qt 重同步/重建菜单后 1s 内恢复）
        [[NSNotificationCenter defaultCenter]
            addObserverForName:NSApplicationDidBecomeActiveNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *note) { px_installGuards(); }];
        [NSTimer scheduledTimerWithTimeInterval:1.0
                                       repeats:YES
                                         block:^(NSTimer *t) { px_installGuards(); }];

        // 主菜单栏跟踪会话边界：Begin/End 都复位"本会话已有菜单展开"标记。
        // queue:nil = 同步派发，保证通知与 willOpen/didClose 的相对时序不变。
        [[NSNotificationCenter defaultCenter]
            addObserverForName:NSMenuDidBeginTrackingNotification
                        object:nil
                         queue:nil
                    usingBlock:^(NSNotification *note) {
            if (note.object == [NSApp mainMenu]) {
                g_seenTrackingNotif = YES;
                g_trackingMenuOpened = NO;
            }
        }];
        [[NSNotificationCenter defaultCenter]
            addObserverForName:NSMenuDidEndTrackingNotification
                        object:nil
                         queue:nil
                    usingBlock:^(NSNotification *note) {
            if (note.object == [NSApp mainMenu]) {
                g_seenTrackingNotif = YES;
                g_trackingMenuOpened = NO;
            }
        }];
    });
}

// ─── 标题栏空白点击监听（仅用于通知 QML，不改变任何原生行为）──────────
//
// 背景：macOS 的标题栏是系统原生区域（红绿灯 + 标题 + 公告文字所在的
// NSThemeFrame），完全在 Qt 的 contentItem 之外。QML 里的任何 MouseArea /
// TapHandler 都收不到那里的点击，所以「点击非通道窗口区域取消通道选中」
// 在标题栏上无法通过 QML 落地。
//
// 做法：装一个 NSEvent 本地监听器（addLocalMonitorForEventsMatchingMask），
// 只在「本窗口 + 是 key window + 落点在标题栏」时向 QML 发一次通知。
// 关键点是最后 return e —— 事件原样交还给系统，绝不吞掉，因此：
//   · 标题栏拖动窗口、双击 zoom、红绿灯、个人中心/右侧栏原生按钮全部照旧；
//   · 只有额外副作用是「顺便清掉通道选中着色」。
static void* g_titleBarClickCtx = nullptr;
static id g_titleBarClickMonitor = nil;

void installTitleBarBlankClickMonitor(QQuickWindow* win, void* ctx) {
    if (!win || !ctx) return;
    g_titleBarClickCtx = ctx;

    NSView* view = reinterpret_cast<NSView*>(win->winId());
    NSWindow* nswin = [view window];
    if (!nswin) return;

    if (g_titleBarClickMonitor) {          // 幂等：重复安装先卸旧的
        [NSEvent removeMonitor:g_titleBarClickMonitor];
        g_titleBarClickMonitor = nil;
    }

    g_titleBarClickMonitor =
        [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown
                                              handler:^NSEvent*(NSEvent* e) {
        @try {
            if (!g_titleBarClickCtx || e.window != nswin || !nswin.isKeyWindow)
                return e;

            // 标题栏区域 = contentLayoutRect（该矩形已排除标题栏）之上的部分
            NSPoint p = e.locationInWindow;
            NSRect contentRect = nswin.contentLayoutRect;
            if (p.y < NSMaxY(contentRect)) return e;    // 内容区，交给 Qt 自己处理

            // 落在原生控件（红绿灯 / 个人中心 / 右侧栏按钮，均继承 NSControl）
            // 上时不处理，避免与它们的既有语义叠加
            NSView* themeFrame = nswin.contentView.superview;
            if (themeFrame) {
                NSView* hit = [themeFrame hitTest:[themeFrame convertPoint:p fromView:nil]];
                if (hit && [hit isKindOfClass:[NSControl class]]) return e;
            }

            QMetaObject::invokeMethod(static_cast<QObject*>(g_titleBarClickCtx),
                                      "_onTitleBarBlankClick", Qt::QueuedConnection);
        } @catch (NSException* ex) {
            // 静默：绝不能因为一次异常影响系统事件分发
        }
        return e;   // 不吞事件：拖拽 / 双击 / 系统按钮全部保持原生行为
    }];
}
