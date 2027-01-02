// Included by Bridge.mm so the surface shares its browser registry and CEF lifetime.
#import <Metal/Metal.h>

@class IFTextInput;

// What Chromium paints of the page. The page is always laid out 1200 px wide at a device scale of 2, whatever the zoom: a
// device scale that changed would reach a sheet's frame, which has a process of its own, apart from its new size, and the
// sheet would be painted once laid out for the wrong width. Instead the picture is scaled: `scale` is DevTools' emulation
// scale (the texture shows the whole page smaller or larger), and `page` the pinch zoom, which shows a part of the page in
// the same texture. Neither is seen by the layout, and Chromium takes both into account for the pointer and in what it reports.
struct IFRaster {
  int width = 1200, height = 600;  // The browser's view. The texture has twice as many pixels each way.
  double scale = 1, page = 1;
  NSPoint origin = NSZeroPoint;    // Of the part that is painted, in the page's layout.
  double needed = 0;               // Screen pixels per layout pixel it was chosen for.
  double magnified() const { return scale * page; }
  double density() const { return 2 * magnified(); }  // Texture pixels per layout pixel.
  bool whole() const { return page == 1; }
  NSRect rect() const { return NSMakeRect(origin.x, origin.y, width / magnified(), height / magnified()); }
};
// After a change the page marks two corners of what it should paint. A frame with both marks in place shows the new part at
// the new scale; the first one after it without them is the next to be presented.
enum class IFPaint { marked, clearing, steady };

@interface IFSurface : NSView  // NSTextInputClient in SurfaceText.inc
@property(nonatomic, strong) IFTextInput *text;  // Text input state, see SurfaceText.inc.
@property(nonatomic) NSRect caret;                // Last known caret, the fallback anchor for input methods.
@property(nonatomic) BOOL acceptsPaint;
@property(nonatomic) IFRaster raster;             // What the page was last asked to paint.
@property(nonatomic) IFRaster shown;              // What the layers show.
@property(nonatomic) IFPaint paint;
@property(nonatomic) BOOL awaitsSheet;            // The page marks only once the sheet's frame, which has a process of its own, is drawn.
@property(nonatomic) NSUInteger generation;       // Counts the changes of `raster`; the marks have its color.
@property(nonatomic) BOOL loaded;                 // The browser has a document to ask.
@property(nonatomic) double needed;               // Screen pixels per layout pixel at the current zoom.
@property(nonatomic) BOOL settling;               // Zooming: the raster follows when it pauses.
@property(nonatomic) CFTimeInterval zoomedAt;
@property(nonatomic) NSUInteger wholeHolds;       // The whole sheet is to be painted, for a picture of it.
@property(nonatomic, strong) NSMutableArray<void (^)(void)> *whenWhole;
@property(nonatomic, strong) CALayer *part;       // Shows a part of the sheet, over the last picture of all of it.
@property(nonatomic) NSUInteger presented, refused;
@property(nonatomic) NSPoint watched;             // For checks: what is presented at a point of the layout.
@property(nonatomic, strong) NSMutableArray<NSString *> *watchedColors;
@property(nonatomic, strong) id<MTLCommandQueue> queue;
@property(nonatomic, strong) NSMutableArray<IOSurface *> *buffers;
@property(nonatomic) NSSize lastRaster;
@property(nonatomic) NSSize layoutSize;
@property(nonatomic) BOOL fillsWindow;            // See IFSurfaceFillsWindow.
@property(nonatomic) double pinched;              // What of a pinch is too little for a whole step of a wheel.
@property(nonatomic, strong) NSTrackingArea *tracking;
@end

static void IFWithHost(NSView *view, void (^action)(cef_browser_host_t *)) {
  auto *browser = IFBoxForView(view).browser;
  if (!browser || gCEFStopping) return;
  auto *host = browser->get_host(browser);
  if (!host) return;
  IFPumpExpectWork();
  action(host);
  host->base.release(&host->base);
}

// The frame of a rectangle of the layout in the surface's own layer.
static CGRect IFLayerRect(IFSurface *surface, NSRect rect) {
  CALayer *host = surface.layer;
  const NSSize layout = surface.layoutSize;
  const CGSize bounds = host.bounds.size.width >= 1 && host.bounds.size.height >= 1
      ? host.bounds.size : CGSizeMake(layout.width, layout.height);
  const double kx = bounds.width / std::max(layout.width, 1.), ky = bounds.height / std::max(layout.height, 1.);
  return CGRectMake(rect.origin.x * kx, host.isGeometryFlipped ? rect.origin.y * ky : bounds.height - NSMaxY(rect) * ky,
                    rect.size.width * kx, rect.size.height * ky);
}

static void IFMarkPaint(IFSurface *surface);

static void IFPlacePart(IFSurface *surface) {
  if (!surface.part.contents) return;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  surface.part.geometryFlipped = surface.layer.isGeometryFlipped;
  surface.part.frame = IFLayerRect(surface, surface.shown.rect());
  [CATransaction commit];
}

// A sheet switch reuses the same browser, often at exactly the same raster
// size. Never move a populated layer to the new sheet or publish transition
// paints there. The canvas preview remains underneath until the next paint.
void IFSetSurfaceActive(NSView *view, bool active) {
  IFSurface *surface = (IFSurface *)view;
  const bool begins = active && !surface.acceptsPaint;
  surface.acceptsPaint = active;
  if (begins || !active) surface.awaitsSheet = active;
  if (!active) {
    IFResetSurfaceInput(view);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [surface.layer removeAllAnimations];
    surface.layer.contents = nil;
    surface.part.contents = nil;
    [CATransaction commit];
    return;
  }
  // The page may already have finished painting while presentation was gated. But its last frame may be from before it showed
  // the sheet, and white: one with new marks is from after that. They wait for the sheet's own frame, which draws a heavy sheet, such as
  // a map, some tenths of a second after the page around it.
  if (begins) IFMarkPaint(surface);
  IFWithHost(view, ^(cef_browser_host_t *host) { host->invalidate(host, PET_VIEW); });
}

// The page's side of a change. The pinch zoom has no other owner, so a scroll of it (the caret typed out of view, an arrow
// key) is taken back before it is painted. The marks are popovers, which lie above everything else.
// A sheet's frame has a process of its own and is drawn sharp at the new scale only after the page, a heavy sheet long after.
// Chromium may fail to hand over the picture with that last change, and invalidate() only sends the previous one again: the sheet
// would stay stretched from the old scale. So the page goes on changing for a while, by one pixel that nobody can see.
static NSString *const kIFPaintScript = @R"JS((want => {
  const view = window.__imageflowPaint ||= (() => {
    const box = (x, y, width, height, color) => {
      const element = document.createElement('div');
      element.setAttribute('aria-hidden', 'true');
      element.style.cssText = `position:fixed;inset:auto;left:${x}px;top:${y}px;width:${width}px;height:${height}px;` +
        `margin:0;padding:0;border:0;overflow:hidden;pointer-events:none;background:${color}`;
      document.documentElement.append(element);
      return element;
    };
    const view = { marks: [], want: undefined };
    view.keep = () => {
      const { x, y, page } = view.want, now = visualViewport;
      if (page === 1 || Math.abs(now.scale - page) > 0.01 || Math.abs(now.offsetLeft - x) < 0.3 && Math.abs(now.offsetTop - y) < 0.3) return;
      const part = box(x, y, now.width, now.height, 'none');
      part.scrollIntoView({ block: 'start', inline: 'start', behavior: 'instant' });
      part.remove();
    };
    view.clear = () => { for (const mark of view.marks.splice(0)) mark.remove(); };
    view.follow = want => {
      const pixel = box(want.marks[0][0], want.marks[0][1], 1, 1, 'none');
      pixel.style.zIndex = 2147483647;
      const times = [50, 100, 200, 350, 550, 800, 1200, 2000, 3000];
      const next = turn => {
        if (view.want !== want || turn === times.length) return pixel.remove();
        pixel.style.background = turn & 1 ? 'rgb(0 0 0 / 0.004)' : 'rgb(255 255 255 / 0.004)';
        setTimeout(next, times[turn] - (times[turn - 1] ?? 0), turn + 1);
      };
      next(0);
    };
    view.show = want => {
      view.want = want;
      if (!document.documentElement) return requestAnimationFrame(() => { if (view.want === want) view.show(want); });
      view.clear();
      view.keep();
      const drawn = want.sheet && window.__imageflowSheetDrawn?.();
      if (!drawn) return view.mark(want);
      const mark = () => { if (view.want === want) view.mark(want); };
      drawn.then(mark, mark);
    };
    view.mark = want => {
      for (const [x, y] of want.marks) {
        const mark = box(x, y, 3, 3, want.color);
        mark.popover = 'manual';
        mark.showPopover();
        view.marks.push(mark);
      }
    };
    visualViewport.addEventListener('scroll', view.keep);
    visualViewport.addEventListener('resize', view.keep);
    return view;
  })();
  view.show(want);
})(%@))JS";

static bool IFMouseInPopup(NSView *view, double x, double y, cef_mouse_event_t *mouse);
static void IFDevTools(NSView *view, NSString *method, NSDictionary *params);
static void IFSettleSurface(IFSurface *surface);

// Where the marks are in the layout, 3 px each way, on whole device pixels of it.
static void IFMarks(const IFRaster &raster, NSPoint marks[2]) {
  const NSRect rect = raster.rect();
  marks[0] = NSMakePoint(ceil(rect.origin.x), ceil(rect.origin.y));
  marks[1] = NSMakePoint(floor(NSMaxX(rect)) - 3, floor(NSMaxY(rect)) - 3);
}

static void IFMarkColor(NSUInteger generation, int rgb[3]) {
  const int step = generation % 8;
  rgb[0] = 40 + 24 * step, rgb[1] = 230 - 24 * step, rgb[2] = 50 + 48 * (step % 4);
}

static void IFApplyRaster(IFSurface *surface, IFRaster raster) {
  // A dropdown was rendered for the old resolution and place.
  IFDismissPopup(surface);
  const IFRaster old = surface.raster;
  surface.raster = raster;
  surface.paint = IFPaint::marked;
  if (!surface.loaded) return;
  if (old.width != raster.width || old.height != raster.height)
    IFWithHost(surface, ^(cef_browser_host_t *host) { host->was_resized(host); });
  const NSSize layout = surface.layoutSize;
  IFDevTools(surface, @"Emulation.setDeviceMetricsOverride", @{
    @"width": @((int)layout.width), @"height": @((int)layout.height), @"deviceScaleFactor": @0, @"mobile": @NO, @"scale": @(raster.scale)});
  IFDevTools(surface, @"Emulation.setPageScaleFactor", @{@"pageScaleFactor": @(raster.page)});
  IFMarkPaint(surface);
}

// Has the page mark what it paints from now on: until a frame had these marks, none is presented.
static void IFMarkPaint(IFSurface *surface) {
  const IFRaster raster = surface.raster;
  surface.paint = IFPaint::marked;
  const NSUInteger generation = ++surface.generation;
  if (!surface.loaded) return;
  NSPoint marks[2];
  int rgb[3];
  IFMarks(raster, marks);
  IFMarkColor(generation, rgb);
  NSString *want = [NSString stringWithFormat:@"{x:%.4f,y:%.4f,page:%.8f,sheet:%s,color:'rgb(%d,%d,%d)',marks:[[%.1f,%.1f],[%.1f,%.1f]]}",
      raster.origin.x, raster.origin.y, raster.page, surface.awaitsSheet ? "true" : "false", rgb[0], rgb[1], rgb[2], marks[0].x, marks[0].y, marks[1].x, marks[1].y];
  IFDevTools(surface, @"Runtime.evaluate", @{@"expression": [NSString stringWithFormat:kIFPaintScript, want]});
  // The page may be gone or replaced in between: then nobody marks anything.
  __weak IFSurface *weak = surface;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    if (weak && weak.generation == generation && weak.paint != IFPaint::steady) IFApplyRaster(weak, weak.raster);
  });
}

// The whole sheet up to 3600 px wide (at 2.3:1, 22 MB a buffer). Above that the part in view, at the screen's own resolution, so
// that the texture grows with the window and not with the zoom.
static IFRaster IFChooseRaster(IFSurface *surface) {
  const NSSize layout = surface.layoutSize;
  const double needed = surface.needed;
  IFRaster whole;
  whole.needed = needed;
  whole.scale = std::clamp(ceil(needed * 2) / 2, 2., 3.) / 2;
  whole.width = lround(layout.width * whole.scale);
  whole.height = lround(layout.height * whole.scale);
  if (needed <= 3 || surface.wholeHolds) return whole;
  const NSRect visible = NSIntersectionRect(surface.visibleRect, (NSRect){NSZeroPoint, layout});
  const IFRaster now = surface.raster;
  const bool sameZoom = fabs(now.needed - needed) < needed * 1e-3 && !now.whole();
  if (NSIsEmptyRect(visible)) return sameZoom ? now : whole;
  if (sameZoom && NSContainsRect(NSInsetRect(now.rect(), -0.6, -0.6), visible)) return now;
  // The part has the sheet's proportions. Some room around what is in view, for scrolling; Chromium zooms in at most 3 times: asked for more it stays there, and the marks are never seen.
  const double aspect = layout.width / layout.height;
  double width = ceil(std::max(visible.size.width, visible.size.height * aspect) * 1.15) + 2;
  width = std::max(width, ceil(layout.width / 3));
  if (width >= layout.width) width = layout.width;
  // Chromium puts the part on half pixels of the layout: take a width with which it can reach the sheet's lower edge.
  double best = 1;
  for (double candidate = width; candidate <= std::min(width + 40, layout.width); ++candidate) {
    const double gap = fmod(2 * (layout.height - candidate / aspect) + 1e-6, 1);
    if (gap < best - 1e-3) best = gap, width = candidate;
  }
  IFRaster part;
  part.needed = needed;
  // At most 8192 px wide: enough for a window that fills a 6K display.
  part.width = std::min(4096., ceil(width * needed / 2));
  part.scale = part.width / layout.width;
  part.height = lround(layout.height * part.scale);
  part.page = layout.width / width;
  if (part.page == 1) return part;
  const auto place = [](double middle, double length, double limit) {
    return floor(2 * std::clamp(middle - length / 2, 0., limit - length) + 1e-6) / 2;
  };
  part.origin = NSMakePoint(place(NSMidX(visible), width, layout.width), place(NSMidY(visible), width / aspect, layout.height));
  return part;
}

static bool IFSameRaster(const IFRaster &a, const IFRaster &b) {
  return a.width == b.width && a.height == b.height && a.page == b.page && NSEqualPoints(a.origin, b.origin);
}

// One change at a time: the next one begins when a frame has shown the last.
static void IFSettleSurface(IFSurface *surface) {
  if (surface.settling || (surface.loaded && surface.paint != IFPaint::steady)) return;
  IFRaster next = IFChooseRaster(surface);
  if (!IFSameRaster(next, surface.raster)) return IFApplyRaster(surface, next);
  surface.raster = next;
  if (!surface.raster.whole() || !surface.whenWhole.count) return;
  NSArray<void (^)(void)> *waiting = surface.whenWhole;
  surface.whenWhole = nil;
  for (void (^action)(void) in waiting) action();
}

static void IFAwaitPause(IFSurface *surface) {
  surface.settling = YES;
  const double pause = 0.025;
  const double left = surface.zoomedAt + pause - CACurrentMediaTime();
  __weak IFSurface *weak = surface;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, std::max(0., left) * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    IFSurface *surface = weak;
    if (!surface) return;
    if (surface.zoomedAt + pause - CACurrentMediaTime() > 1e-3) return IFAwaitPause(surface);
    surface.settling = NO;
    IFSettleSurface(surface);
  });
}

void IFUpdateSurface(NSView *view, double scale) {
  IFSurface *surface = (IFSurface *)view;
  NSSize size = view.frame.size;
  if (size.width < 1 || size.height < 1) return;
  // The canvas preserves the sheet aspect ratio even across fit-to-window changes.
  NSSize layout = NSMakeSize(1200, floor(1200 * size.height / size.width + 1e-6));
  if (surface.fillsWindow) layout = NSMakeSize(floor(size.width + 1e-6), floor(size.height + 1e-6));
  // A new frame size scales bounds that were set before.
  if (!NSEqualSizes(view.bounds.size, layout)) view.bounds = (NSRect){NSZeroPoint, layout};
  const double needed = scale * size.width / layout.width, before = surface.needed;
  surface.needed = needed;
  IFPlacePart(surface);
  if (!NSEqualSizes(surface.layoutSize, layout)) {
    surface.layoutSize = layout;
    return IFApplyRaster(surface, IFChooseRaster(surface));
  }
  // The last picture is stretched while the zoom moves, and painted anew once it pauses.
  if (fabs(needed - before) > before * 1e-4) {
    surface.zoomedAt = CACurrentMediaTime();
    if (surface.loaded && !surface.settling) IFAwaitPause(surface);
  }
  IFSettleSurface(surface);
}

void IFSurfaceFillsWindow(NSView *view) { ((IFSurface *)view).fillsWindow = YES; }

// A document begins, which knows of nothing the last one was asked for.
static void IFSurfaceLoaded(NSView *view) {
  IFSurface *surface = (IFSurface *)view;
  surface.loaded = YES;
  IFWithHost(surface, ^(cef_browser_host_t *host) { host->was_resized(host); });
  IFApplyRaster(surface, IFChooseRaster(surface));
}

void IFSurfaceHoldWhole(NSView *view, void (^ready)(void)) {
  IFSurface *surface = (IFSurface *)view;
  surface.wholeHolds++;
  __block bool done = false;
  void (^once)(void) = ^{
    if (!done) ready();
    done = true;
  };
  if (!surface.whenWhole) surface.whenWhole = [NSMutableArray array];
  [surface.whenWhole addObject:once];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), once);
  surface.settling = NO;
  IFSettleSurface(surface);
}

void IFSurfaceReleaseWhole(NSView *view) {
  IFSurface *surface = (IFSurface *)view;
  surface.wholeHolds--;
  IFSettleSurface(surface);
  // What was painted meanwhile may not have been presented.
  IFWithHost(surface, ^(cef_browser_host_t *host) { host->invalidate(host, PET_VIEW); });
}

// Between the page's layout, which the view's coordinates are, and the browser's view, which shows `raster` of it.
static cef_mouse_event_t IFMouseAt(NSView *view, double x, double y, uint32_t modifiers) {
  const IFRaster raster = ((IFSurface *)view).raster;
  cef_mouse_event_t mouse{};
  mouse.modifiers = modifiers;
  if (IFMouseInPopup(view, x, y, &mouse)) return mouse;
  // The browser takes whole pixels of its view: the middle one of those that show the layout pixel the pointer is in.
  const auto place = [&](double at, double origin) {
    const double first = ceil((floor(at) - origin) * raster.magnified() - 1e-6);
    const double last = ceil((floor(at) + 1 - origin) * raster.magnified() - 1e-6) - 1;
    return (int)floor((first + last) / 2);
  };
  mouse.x = place(x, raster.origin.x);
  mouse.y = place(y, raster.origin.y);
  return mouse;
}

static NSRect IFLayoutRect(NSView *view, NSRect rect) {
  const IFRaster raster = ((IFSurface *)view).raster;
  const double scale = raster.magnified();
  return NSMakeRect(raster.origin.x + rect.origin.x / scale, raster.origin.y + rect.origin.y / scale, rect.size.width / scale, rect.size.height / scale);
}

static uint32_t IFModifiers(NSEvent *event) {
  auto flags = event.modifierFlags;
  return ((flags & NSEventModifierFlagShift) ? EVENTFLAG_SHIFT_DOWN : 0) |
         ((flags & NSEventModifierFlagControl) ? EVENTFLAG_CONTROL_DOWN : 0) |
         ((flags & NSEventModifierFlagOption) ? EVENTFLAG_ALT_DOWN : 0) |
         ((flags & NSEventModifierFlagCommand) ? EVENTFLAG_COMMAND_DOWN : 0);
}

#include "SurfaceText.inc"

@implementation IFSurface
- (instancetype)initWithFrame:(NSRect)rect {
  if ((self = [super initWithFrame:rect])) {
    _queue = [MTLCreateSystemDefaultDevice() newCommandQueue];
    _buffers = [NSMutableArray array];
    self.layer = [CALayer layer];
    // This layer is hosted, so AppKit does not suppress implicit animations.
    self.layer.actions = @{@"opacity": NSNull.null, @"position": NSNull.null,
                           @"bounds": NSNull.null, @"contents": NSNull.null};
    self.wantsLayer = YES;
    _part = [CALayer layer];
    _part.actions = self.layer.actions;
    [self.layer addSublayer:_part];
    IFUpdateSurface(self, 1);
  }
  return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  if (_tracking) [self removeTrackingArea:_tracking];
  _tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect
      options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited |
              NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil];
  [self addTrackingArea:_tracking];
}
- (void)forwardMouse:(NSEvent *)event {
  NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
  if (event.type == NSEventTypeLeftMouseDown) _caret = NSMakeRect(p.x, p.y, 1, 16);
  uint32_t flags = IFModifiers(event);
  const int button = IFSurfaceMouseButton(self, event, &flags);
  if (button == -2) return;
  const bool up = event.type == NSEventTypeLeftMouseUp || event.type == NSEventTypeRightMouseUp ||
                  event.type == NSEventTypeOtherMouseUp;
  IFWithHost(self, ^(cef_browser_host_t *host) {
    cef_mouse_event_t mouse = IFMouseAt(self, p.x, p.y, flags);
    if (button >= 0)
      host->send_mouse_click_event(host, &mouse, (cef_mouse_button_type_t)button, up, (int)event.clickCount);
    else
      host->send_mouse_move_event(host, &mouse, event.type == NSEventTypeMouseExited);
  });
}
- (void)mouseDown:(NSEvent *)event {
  [self.window makeFirstResponder:self];
  [self forwardMouse:event];
}
- (void)mouseUp:(NSEvent *)event { [self forwardMouse:event]; }
- (void)mouseDragged:(NSEvent *)event { [self forwardMouse:event]; }
- (void)mouseMoved:(NSEvent *)event { [self forwardMouse:event]; }
- (void)mouseExited:(NSEvent *)event { [self forwardMouse:event]; }

// Keyboard, text input, editing commands and focus: SurfaceText.inc.
@end

namespace {
struct IFRender {
  cef_render_handler_t api{};
  std::atomic<int> refs{1};
  __strong IFSurface *surface;
};

// Whether a frame may be presented: only one that has the size, the part and the scale the page was last asked for.
bool IFTakes(IFSurface *view, const uint8_t *pixels, size_t width, size_t height, size_t stride, bool rgba) {
  const IFRaster raster = view.raster;
  bool good = width == 2 * (size_t)raster.width && height == 2 * (size_t)raster.height;
  if (good && view.paint != IFPaint::steady) {
    NSPoint marks[2];
    int rgb[3], seen = 0;
    IFMarks(raster, marks);
    IFMarkColor(view.generation, rgb);
    for (NSPoint mark : marks) {
      const size_t x = (mark.x + 1.5 - raster.origin.x) * raster.density(), y = (mark.y + 1.5 - raster.origin.y) * raster.density();
      if (x >= width || y >= height) continue;
      const uint8_t *pixel = pixels + y * stride + x * 4;
      if (abs(pixel[rgba ? 0 : 2] - rgb[0]) < 8 && abs(pixel[1] - rgb[1]) < 8 && abs(pixel[rgba ? 2 : 0] - rgb[2]) < 8) seen++;
    }
    if (view.paint == IFPaint::marked && seen == 2) {
      view.paint = IFPaint::clearing;
      IFDevTools(view, @"Runtime.evaluate", @{@"expression": @"{ const view = window.__imageflowPaint; if (view) { view.clear(); view.follow(view.want); } }"});
    } else if (view.paint == IFPaint::clearing && !seen) {
      view.paint = IFPaint::steady;
      view.awaitsSheet = NO;
      dispatch_async(dispatch_get_main_queue(), ^{ IFSettleSurface(view); });
    }
    good = view.paint == IFPaint::steady;
  }
  if (!good) view.refused++;
  return good && view.acceptsPaint && (!view.wholeHolds || view.shown.whole());
}

void IFSwap(IFSurface *view, id contents, size_t width, size_t height, const char *source, double start) {
  const IFRaster raster = view.raster;
  view.shown = raster;
  view.presented++;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  if (raster.whole()) {
    view.layer.contents = contents;
    view.part.contents = nil;
  } else {
    view.part.contents = contents;
    IFPlacePart(view);
  }
  [CATransaction commit];
  NSSize size = NSMakeSize(width, height);
  if (!NSEqualSizes(view.lastRaster, size)) {
    const double now = CACurrentMediaTime();
    fprintf(stderr, "OSR %s %zux%zu @%.2f, first frame copy %.2f ms, %.0f ms after the zoom\n",
            source, width, height, raster.density(), 1000 * (now - start), 1000 * (now - view.zoomedAt));
    view.lastRaster = size;
  }
}

void IFWatch(IFSurface *view, IOSurfaceRef shown) {
  const IFRaster raster = view.raster;
  const size_t x = (view.watched.x - raster.origin.x) * raster.density(), y = (view.watched.y - raster.origin.y) * raster.density();
  if (x >= IOSurfaceGetWidth(shown) || y >= IOSurfaceGetHeight(shown) || IOSurfaceLock(shown, kIOSurfaceLockReadOnly, nullptr)) return;
  const uint8_t *row = (const uint8_t *)IOSurfaceGetBaseAddress(shown) + y * IOSurfaceGetBytesPerRow(shown);
  NSMutableArray<NSString *> *colors = [NSMutableArray array];
  for (size_t at = x < 8 ? 0 : x - 8; at < std::min(x + 9, IOSurfaceGetWidth(shown)); ++at)
    [colors addObject:[NSString stringWithFormat:@"%02x%02x%02x", row[at * 4 + 2], row[at * 4 + 1], row[at * 4]]];
  [view.watchedColors addObject:[colors componentsJoinedByString:@" "]];
  IOSurfaceUnlock(shown, kIOSurfaceLockReadOnly, nullptr);
}

// Chromium recycles the source as soon as the callback returns. Complete the
// blit here. Only app-owned surfaces may outlive the callback in Core Animation.
bool IFBlit(IFSurface *view, IOSurfaceRef source) {
  if (!view.queue || IOSurfaceGetPixelFormat(source) != 'BGRA') return false;
  const double start = CACurrentMediaTime();
  size_t w = IOSurfaceGetWidth(source), h = IOSurfaceGetHeight(source);
  // A steady surface needs no look at the pixels.
  const bool look = view.paint != IFPaint::steady;
  if (look && IOSurfaceLock(source, kIOSurfaceLockReadOnly, nullptr)) return false;
  const bool takes = IFTakes(view, (const uint8_t *)IOSurfaceGetBaseAddress(source), w, h, IOSurfaceGetBytesPerRow(source), false);
  if (look) IOSurfaceUnlock(source, kIOSurfaceLockReadOnly, nullptr);
  if (!takes) return true;
  IOSurface *target = nil;
  if (view.buffers.firstObject.width != w || view.buffers.firstObject.height != h)
    [view.buffers removeAllObjects];
  for (IOSurface *candidate in view.buffers) {
    if (candidate != view.layer.contents && candidate != view.part.contents && !IOSurfaceIsInUse((__bridge IOSurfaceRef)candidate)) {
      target = candidate;
      break;
    }
  }
  if (!target) {
    NSDictionary *properties = @{(id)kIOSurfaceWidth: @(w), (id)kIOSurfaceHeight: @(h),
                                 (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA')};
    target = (__bridge_transfer IOSurface *)IOSurfaceCreate((__bridge CFDictionaryRef)properties);
    if (!target) return false;
    if (view.buffers.count < 3) [view.buffers addObject:target];
  }
  auto desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                               width:w height:h mipmapped:NO];
  desc.storageMode = MTLStorageModeShared;
  id<MTLDevice> device = view.queue.device;
  id<MTLTexture> src = [device newTextureWithDescriptor:desc iosurface:source plane:0];
  id<MTLTexture> dst = [device newTextureWithDescriptor:desc iosurface:(__bridge IOSurfaceRef)target plane:0];
  if (!src || !dst) return false;
  id<MTLCommandBuffer> command = [view.queue commandBuffer];
  id<MTLBlitCommandEncoder> encoder = [command blitCommandEncoder];
  if (!encoder) return false;
  [encoder copyFromTexture:src toTexture:dst];
  [encoder endEncoding];
  [command commit];
  [command waitUntilCompleted];
  if (command.status != MTLCommandBufferStatusCompleted) return false;
  if (view.watchedColors) IFWatch(view, (__bridge IOSurfaceRef)target);
  IFSwap(view, target, w, h, "IOSurface/Metal", start);
  return true;
}

void IFShowPopupImage(IFSurface *view, CGImageRef image);

// Software frames, small popup widgets and fallback for unsupported textures
// share an immutable copy. A popup has its own dimensions and layer.

void IFPresent(IFSurface *view, cef_paint_element_type_t type, const void *pixels, size_t width, size_t height,
               size_t stride, bool rgba, const char *source) {
  if (!pixels || !width || !height || stride < width * 4) return;
  if (!view.acceptsPaint && type == PET_POPUP) return;
  if (type == PET_VIEW && !IFTakes(view, (const uint8_t *)pixels, width, height, stride, rgba)) return;
  const double start = CACurrentMediaTime();
  CFDataRef data = CFDataCreate(nullptr, (const UInt8 *)pixels, height * stride);
  auto provider = CGDataProviderCreateWithCFData(data);
  auto color = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGBitmapInfo format = rgba ? (uint32_t)kCGImageAlphaPremultipliedLast :
      (uint32_t)kCGBitmapByteOrder32Little | (uint32_t)kCGImageAlphaPremultipliedFirst;
  auto image = CGImageCreate(width, height, 8, 32, stride, color, format,
                             provider, nullptr, true, kCGRenderingIntentDefault);
  if (image) {
    if (type == PET_POPUP) IFShowPopupImage(view, image);
    else IFSwap(view, (__bridge id)image, width, height, source, start);
    CGImageRelease(image);
  }
  CGColorSpaceRelease(color);
  CGDataProviderRelease(provider);
  CFRelease(data);
}

cef_render_handler_t *IFMakeRenderHandler(IFSurface *surface) {
  auto *render = new IFRender;
  render->surface = surface;
  auto &api = render->api;
  api.base.size = sizeof(api);
  api.base.add_ref = [](cef_base_ref_counted_t *base) { ++((IFRender *)base)->refs; };
  api.base.release = [](cef_base_ref_counted_t *base) {
    auto *handler = (IFRender *)base;
    if (--handler->refs) return 0;
    delete handler;
    return 1;
  };
  api.base.has_one_ref = [](cef_base_ref_counted_t *base) -> int { return ((IFRender *)base)->refs == 1; };
  api.base.has_at_least_one_ref = [](cef_base_ref_counted_t *base) -> int { return ((IFRender *)base)->refs > 0; };
  api.get_view_rect = [](cef_render_handler_t *self, cef_browser_t *browser, cef_rect_t *rect) {
    const IFRaster raster = ((IFRender *)self)->surface.raster;
    *rect = {0, 0, raster.width, raster.height};
    browser->base.release(&browser->base);
  };
  api.get_screen_point = [](cef_render_handler_t *self, cef_browser_t *browser,
                            int x, int y, int *sx, int *sy) {
    IFSurface *view = ((IFRender *)self)->surface;
    NSPoint point = IFLayoutRect(view, NSMakeRect(x, y, 0, 0)).origin;
    point = [view.window convertPointToScreen:[view convertPoint:point toView:nil]];
    *sx = lround(point.x);
    *sy = lround(point.y);
    browser->base.release(&browser->base);
    return view.window ? 1 : 0;
  };
  api.get_screen_info = [](cef_render_handler_t *self, cef_browser_t *browser, cef_screen_info_t *info) {
    IFSurface *view = ((IFRender *)self)->surface;
    info->device_scale_factor = 2;
    info->rect = info->available_rect = {0, 0, view.raster.width, view.raster.height};
    browser->base.release(&browser->base);
    return 1;
  };
  api.on_text_selection_changed = [](cef_render_handler_t *self, cef_browser_t *browser,
                                   const cef_string_t *text, const cef_range_t *range) {
    IFSurfaceSelectionChanged(((IFRender *)self)->surface, text, range);
    browser->base.release(&browser->base);
  };
  api.on_ime_composition_range_changed = [](cef_render_handler_t *self, cef_browser_t *browser,
                                          const cef_range_t *range, size_t count, const cef_rect_t *bounds) {
    IFSurfaceCompositionChanged(((IFRender *)self)->surface, range, count, bounds);
    browser->base.release(&browser->base);
  };
  api.on_paint = [](cef_render_handler_t *self, cef_browser_t *browser, cef_paint_element_type_t type,
                    size_t, const cef_rect_t *, const void *pixels, int w, int h) {
    IFPresent(((IFRender *)self)->surface, type, pixels, w, h, w * 4, false, "CPU");
    browser->base.release(&browser->base);
  };
  api.on_accelerated_paint = [](cef_render_handler_t *self, cef_browser_t *browser,
                              cef_paint_element_type_t type, size_t, const cef_rect_t *,
                              const cef_accelerated_paint_info_t *info) {
    auto io = (IOSurfaceRef)info->shared_texture_io_surface;
    if (io && (type == PET_POPUP || !IFBlit(((IFRender *)self)->surface, io)) &&
        IOSurfaceLock(io, kIOSurfaceLockReadOnly, nullptr) == 0) {
      IFPresent(((IFRender *)self)->surface, type, IOSurfaceGetBaseAddress(io), IOSurfaceGetWidth(io),
                IOSurfaceGetHeight(io), IOSurfaceGetBytesPerRow(io),
                info->format == CEF_COLOR_TYPE_RGBA_8888, "IOSurface");
      IOSurfaceUnlock(io, kIOSurfaceLockReadOnly, nullptr);
    }
    browser->base.release(&browser->base);
  };
  return &api;
}
}  // namespace
