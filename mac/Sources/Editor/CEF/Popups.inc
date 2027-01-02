// Included by Bridge.mm right after Surface.inc. Pointer input beyond a plain left button, as it concerns the
// windowless editor: mouse buttons, cursors, native context menus, the popup widget behind <select> dropdowns, and
// the hooks the app and the UI tests use to reach them. Text input and painting of the main view stay in Surface.inc.
#import <objc/runtime.h>

static bool IFTestMode() {
#ifdef IMAGEFLOW_RELEASE
  return false;
#else
  static const bool test = [NSProcessInfo.processInfo.environment[@"IMAGEFLOW_TEST_CONTROL"] isEqual:@"1"];
  return test;
#endif
}

static NSString *IFStringFromUserFree(cef_string_userfree_t string) {
  if (!string) return @"";
  NSString *result = [NSString stringWithCharacters:(const unichar *)string->str length:string->length];
  cef_string_userfree_free(string);
  return result;
}

// Chooses a menu item. A context menu is chosen by command id; -1 cancels it.
@interface IFMenuTarget : NSObject
@property(nonatomic) NSInteger chosen;
@end
@implementation IFMenuTarget
- (instancetype)init {
  if ((self = [super init])) _chosen = -1;
  return self;
}
- (void)pick:(NSMenuItem *)item { _chosen = item.tag; }
@end

// Everything the pointer needs besides the surface's own paint state. It hangs off the surface so that the shared
// class stays untouched.
@interface IFSurfaceInput : NSObject
@property(nonatomic, weak) IFSurface *surface;
@property(nonatomic) BOOL controlClick;
@property(nonatomic) cef_cursor_type_t cursorType;
@property(nonatomic, strong) NSCursor *cursor;
@property(nonatomic) BOOL popupVisible;
@property(nonatomic) BOOL popupPainted;
@property(nonatomic) cef_rect_t popupRect;    // Where it is shown, in the page's layout.
@property(nonatomic) cef_rect_t popupPlace;   // Where the browser has it, in its own view.
@property(nonatomic) NSUInteger popupShows;
@property(nonatomic) NSUInteger popupPaints;
@property(nonatomic) NSSize popupPixels;
@property(nonatomic, strong) CALayer *popupLayer;
@property(nonatomic, strong) id mouseMonitor;
@property(nonatomic, strong) NSMutableArray *observers;
@property(nonatomic) cef_run_context_menu_callback_t *menuCallback;
@property(nonatomic, strong) NSMenu *menu;
@property(nonatomic, strong) IFMenuTarget *menuTarget;
@property(nonatomic) NSPoint menuPoint;
@property(nonatomic, copy) NSArray *menuLog;
@property(nonatomic) NSUInteger menuShows;
- (void)applyCursor;
- (void)setPopupShown:(BOOL)shown;
- (void)paintPopup:(CGImageRef)image;
- (void)resetPopup;
- (void)finishMenu:(NSInteger)command;
@end

static char kIFInputKey;

static IFSurfaceInput *IFInput(NSView *view) {
  IFSurfaceInput *input = objc_getAssociatedObject(view, &kIFInputKey);
  if (!input) {
    input = [[IFSurfaceInput alloc] init];
    input.surface = (IFSurface *)view;
    input.cursorType = CT_POINTER;
    input.cursor = NSCursor.arrowCursor;
    objc_setAssociatedObject(view, &kIFInputKey, input, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  return input;
}

// --- Cursors ----------------------------------------------------------------

static NSCursor *IFHiddenCursor() {
  static NSCursor *cursor;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    cursor = [[NSCursor alloc] initWithImage:[[NSImage alloc] initWithSize:NSMakeSize(1, 1)] hotSpot:NSZeroPoint];
  });
  return cursor;
}

static NSCursor *IFCustomCursor(const cef_cursor_info_t *info) {
  if (!info || !info->buffer || info->size.width < 1 || info->size.height < 1) return nil;
  const size_t width = info->size.width, height = info->size.height;
  const double scale = info->image_scale_factor > 0 ? info->image_scale_factor : 1;
  CFDataRef data = CFDataCreate(nullptr, (const UInt8 *)info->buffer, width * height * 4);
  auto provider = CGDataProviderCreateWithCFData(data);
  auto color = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  auto image = CGImageCreate(width, height, 8, 32, width * 4, color,
                             (uint32_t)kCGBitmapByteOrder32Little | (uint32_t)kCGImageAlphaPremultipliedFirst,
                             provider, nullptr, true, kCGRenderingIntentDefault);
  NSCursor *cursor = nil;
  if (image) {
    NSImage *picture = [[NSImage alloc] initWithCGImage:image size:NSMakeSize(width / scale, height / scale)];
    cursor = [[NSCursor alloc] initWithImage:picture
                                     hotSpot:NSMakePoint(info->hotspot.x / scale, info->hotspot.y / scale)];
    CGImageRelease(image);
  }
  CGColorSpaceRelease(color);
  CGDataProviderRelease(provider);
  CFRelease(data);
  return cursor;
}

static NSCursor *IFFrameCursor(int position) {
  if (@available(macOS 15.0, *)) {
    return [NSCursor frameResizeCursorFromPosition:(NSCursorFrameResizePosition)position
                                      inDirections:NSCursorFrameResizeDirectionsAll];
  }
  return NSCursor.crosshairCursor;
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
static NSCursor *IFColumnCursor() {
  if (@available(macOS 15.0, *)) return NSCursor.columnResizeCursor;
  return NSCursor.resizeLeftRightCursor;
}

static NSCursor *IFRowCursor() {
  if (@available(macOS 15.0, *)) return NSCursor.rowResizeCursor;
  return NSCursor.resizeUpDownCursor;
}
#pragma clang diagnostic pop

static NSCursor *IFCursorFor(cef_cursor_type_t type, const cef_cursor_info_t *info) {
  switch (type) {
    case CT_CROSS: case CT_CELL: return NSCursor.crosshairCursor;
    case CT_HAND: return NSCursor.pointingHandCursor;
    case CT_IBEAM: return NSCursor.IBeamCursor;
    case CT_VERTICALTEXT: return NSCursor.IBeamCursorForVerticalLayout;
    case CT_EASTRESIZE: return IFFrameCursor(1 << 3);
    case CT_WESTRESIZE: return IFFrameCursor(1 << 1);
    case CT_NORTHRESIZE: return IFFrameCursor(1 << 0);
    case CT_SOUTHRESIZE: return IFFrameCursor(1 << 2);
    case CT_NORTHEASTRESIZE: return IFFrameCursor((1 << 0) | (1 << 3));
    case CT_NORTHWESTRESIZE: return IFFrameCursor((1 << 0) | (1 << 1));
    case CT_SOUTHEASTRESIZE: return IFFrameCursor((1 << 2) | (1 << 3));
    case CT_SOUTHWESTRESIZE: return IFFrameCursor((1 << 2) | (1 << 1));
    case CT_NORTHEASTSOUTHWESTRESIZE: return IFFrameCursor((1 << 0) | (1 << 3));
    case CT_NORTHWESTSOUTHEASTRESIZE: return IFFrameCursor((1 << 0) | (1 << 1));
    case CT_EASTWESTRESIZE: case CT_COLUMNRESIZE: return IFColumnCursor();
    case CT_NORTHSOUTHRESIZE: case CT_ROWRESIZE: return IFRowCursor();
    case CT_MOVE: case CT_GRAB: case CT_MIDDLEPANNING: case CT_EASTPANNING: case CT_NORTHPANNING:
    case CT_NORTHEASTPANNING: case CT_NORTHWESTPANNING: case CT_SOUTHPANNING: case CT_SOUTHEASTPANNING:
    case CT_SOUTHWESTPANNING: case CT_WESTPANNING: case CT_MIDDLE_PANNING_VERTICAL:
    case CT_MIDDLE_PANNING_HORIZONTAL:
      return NSCursor.openHandCursor;
    case CT_GRABBING: return NSCursor.closedHandCursor;
    case CT_CONTEXTMENU: return NSCursor.contextualMenuCursor;
    case CT_ALIAS: return NSCursor.dragLinkCursor;
    case CT_COPY: return NSCursor.dragCopyCursor;
    case CT_NODROP: case CT_NOTALLOWED: return NSCursor.operationNotAllowedCursor;
    case CT_ZOOMIN:
      if (@available(macOS 15.0, *)) return NSCursor.zoomInCursor;
      return NSCursor.crosshairCursor;
    case CT_ZOOMOUT:
      if (@available(macOS 15.0, *)) return NSCursor.zoomOutCursor;
      return NSCursor.crosshairCursor;
    case CT_NONE: return IFHiddenCursor();
    case CT_CUSTOM: return IFCustomCursor(info) ?: NSCursor.arrowCursor;
    // AppKit has no public wait, progress or help cursor.
    default: return NSCursor.arrowCursor;
  }
}

static NSString *IFCursorName(cef_cursor_type_t type) {
  static NSArray<NSString *> *names;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    names = @[@"pointer", @"cross", @"hand", @"ibeam", @"wait", @"help", @"east-resize", @"north-resize",
              @"northeast-resize", @"northwest-resize", @"south-resize", @"southeast-resize", @"southwest-resize",
              @"west-resize", @"north-south-resize", @"east-west-resize", @"northeast-southwest-resize",
              @"northwest-southeast-resize", @"column-resize", @"row-resize", @"middle-panning", @"east-panning",
              @"north-panning", @"northeast-panning", @"northwest-panning", @"south-panning",
              @"southeast-panning", @"southwest-panning", @"west-panning", @"move", @"vertical-text", @"cell",
              @"context-menu", @"alias", @"progress", @"no-drop", @"copy", @"none", @"not-allowed", @"zoom-in",
              @"zoom-out", @"grab", @"grabbing", @"middle-panning-vertical", @"middle-panning-horizontal",
              @"custom"];
  });
  return (NSUInteger)type < names.count ? names[type] : @"unknown";
}

// --- Mouse buttons ----------------------------------------------------------

// The CEF button of a pointer event: -1 when the event only moves the pointer, -2 for a button CEF has no use for.
// Control-click is the Mac's right click. `flags` gains the buttons that are held.
int IFSurfaceMouseButton(NSView *view, NSEvent *event, uint32_t *flags) {
  IFSurfaceInput *input = IFInput(view);
  switch (event.type) {
    case NSEventTypeLeftMouseDown:
      input.controlClick = (event.modifierFlags & NSEventModifierFlagControl) != 0;
      *flags |= input.controlClick ? EVENTFLAG_RIGHT_MOUSE_BUTTON : EVENTFLAG_LEFT_MOUSE_BUTTON;
      return input.controlClick ? MBT_RIGHT : MBT_LEFT;
    case NSEventTypeLeftMouseUp: {
      const bool right = input.controlClick;
      input.controlClick = NO;
      return right ? MBT_RIGHT : MBT_LEFT;
    }
    case NSEventTypeLeftMouseDragged:
      *flags |= input.controlClick ? EVENTFLAG_RIGHT_MOUSE_BUTTON : EVENTFLAG_LEFT_MOUSE_BUTTON;
      return -1;
    case NSEventTypeRightMouseDown:
      *flags |= EVENTFLAG_RIGHT_MOUSE_BUTTON;
      return MBT_RIGHT;
    case NSEventTypeRightMouseUp: return MBT_RIGHT;
    case NSEventTypeRightMouseDragged:
      *flags |= EVENTFLAG_RIGHT_MOUSE_BUTTON;
      return -1;
    case NSEventTypeOtherMouseDown:
      if (event.buttonNumber != 2) return -2;
      *flags |= EVENTFLAG_MIDDLE_MOUSE_BUTTON;
      return MBT_MIDDLE;
    case NSEventTypeOtherMouseUp: return event.buttonNumber == 2 ? MBT_MIDDLE : -2;
    case NSEventTypeOtherMouseDragged:
      if (event.buttonNumber != 2) return -2;
      *flags |= EVENTFLAG_MIDDLE_MOUSE_BUTTON;
      return -1;
    default: return -1;
  }
}

@interface IFSurface (IFInput)
@end

@implementation IFSurface (IFInput)
- (void)rightMouseDown:(NSEvent *)event {
  [self.window makeFirstResponder:self];
  [self forwardMouse:event];
}
- (void)rightMouseUp:(NSEvent *)event { [self forwardMouse:event]; }
- (void)rightMouseDragged:(NSEvent *)event { [self forwardMouse:event]; }
- (void)otherMouseDown:(NSEvent *)event { [self forwardMouse:event]; }
- (void)otherMouseUp:(NSEvent *)event { [self forwardMouse:event]; }
- (void)otherMouseDragged:(NSEvent *)event { [self forwardMouse:event]; }
- (NSMenu *)menuForEvent:(NSEvent *)event { return nil; }

// On the canvas a wheel reaches CEF only for the popup widget; the page itself never scrolls there.
- (void)scrollWheel:(NSEvent *)event {
  if (IFSurfaceHandleWheel(self, event)) return;
  if (!self.fillsWindow) return [super scrollWheel:event];
  const double unit = event.hasPreciseScrollingDeltas ? 1 : 40;
  [self sendWheel:NSMakeSize(event.scrollingDeltaX * unit, event.scrollingDeltaY * unit) of:event
        modifiers:event.hasPreciseScrollingDeltas ? EVENTFLAG_PRECISION_SCROLLING_DELTA : 0];
}
- (void)magnifyWithEvent:(NSEvent *)event {
  if (!self.fillsWindow) return [super magnifyWithEvent:event];
  if (event.phase & NSEventPhaseBegan) self.pinched = 0;
  // Pages take a hundredth of the wheel for the logarithm of the scale. A wheel turns by whole steps.
  const double wanted = self.pinched + 100 * log(std::max(0.05, 1 + event.magnification)), step = round(wanted);
  self.pinched = wanted - step;
  if (step) [self sendWheel:NSMakeSize(0, step) of:event modifiers:EVENTFLAG_CONTROL_DOWN | EVENTFLAG_PRECISION_SCROLLING_DELTA];
}
- (void)sendWheel:(NSSize)by of:(NSEvent *)event modifiers:(uint32_t)modifiers {
  const NSPoint at = [self convertPoint:event.locationInWindow fromView:nil];
  const uint32_t flags = IFModifiers(event) | modifiers;
  IFWithHost(self, ^(cef_browser_host_t *host) {
    cef_mouse_event_t mouse = IFMouseAt(self, at.x, at.y, flags);
    host->send_mouse_wheel_event(host, &mouse, (int)lround(by.width), (int)lround(by.height));
  });
}

- (void)resetCursorRects {
  [super resetCursorRects];
  [self addCursorRect:self.visibleRect cursor:IFInput(self).cursor];
}
@end

// --- Popup widget and context menu state -------------------------------------

@implementation IFSurfaceInput
- (void)dealloc {
  [self resetPopup];
  if (_menuCallback) [self finishMenu:-1];
}

// The cursor must follow Chromium without waiting for the next mouse move.
- (void)applyCursor {
  IFSurface *surface = _surface;
  NSWindow *window = surface.window;
  if (!window || !NSApp.active) return;
  [window invalidateCursorRectsForView:surface];
  NSView *content = window.contentView;
  NSPoint point = [content.superview convertPoint:window.mouseLocationOutsideOfEventStream fromView:nil];
  if ([content hitTest:point] == surface) [_cursor set];
}

- (void)layoutPopup {
  IFSurface *surface = _surface;
  CALayer *host = surface.layer;
  if (!_popupLayer || !host) return;
  const cef_rect_t rect = _popupRect;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _popupLayer.geometryFlipped = host.isGeometryFlipped;
  _popupLayer.frame = IFLayerRect(surface, NSMakeRect(rect.x, rect.y, rect.width, rect.height));
  _popupLayer.hidden = !(_popupVisible && _popupPainted);
  [CATransaction commit];
}

- (void)setPopupRect:(cef_rect_t)rect {
  _popupRect = rect;
  [self layoutPopup];
}

- (void)setPopupShown:(BOOL)shown {
  IFSurface *surface = _surface;
  if (shown == _popupVisible) return;
  _popupVisible = shown;
  if (!shown) {
    [self resetPopup];
    return;
  }
  _popupShows++;
  _popupPainted = NO;
  if (!_popupLayer) {
    _popupLayer = [CALayer layer];
    _popupLayer.actions = @{@"contents": NSNull.null, @"bounds": NSNull.null, @"position": NSNull.null,
                            @"hidden": NSNull.null, @"opacity": NSNull.null};
    _popupLayer.zPosition = 1;
    _popupLayer.hidden = YES;
    [surface.layer addSublayer:_popupLayer];
  }
  [self layoutPopup];
  [self watchForDismissal];
}

// A click elsewhere in the app, losing key status and deactivation all close the dropdown like a native one.
- (void)watchForDismissal {
  IFSurface *surface = _surface;
  if (_mouseMonitor || !surface.window) return;
  __weak IFSurface *weak = surface;
  _mouseMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:
      NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown
      handler:^NSEvent *(NSEvent *event) {
    IFSurface *view = weak;
    if (!view || !IFInput(view).popupVisible) return event;
    BOOL inside = NO;
    if (event.window == view.window) {
      NSView *content = view.window.contentView;
      inside = [content hitTest:[content.superview convertPoint:event.locationInWindow fromView:nil]] == view;
    }
    if (!inside) IFDismissPopup(view);
    return event;
  }];
  _observers = [NSMutableArray array];
  auto center = NSNotificationCenter.defaultCenter;
  void (^dismiss)(NSNotification *) = ^(NSNotification *) { IFDismissPopup(weak); };
  [_observers addObject:[center addObserverForName:NSWindowDidResignKeyNotification object:surface.window
                                             queue:nil usingBlock:dismiss]];
  [_observers addObject:[center addObserverForName:NSApplicationDidResignActiveNotification object:nil
                                             queue:nil usingBlock:dismiss]];
}

- (void)paintPopup:(CGImageRef)image {
  if (!_popupVisible) return;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _popupLayer.contents = (__bridge id)image;
  _popupPainted = YES;
  _popupPixels = NSMakeSize(CGImageGetWidth(image), CGImageGetHeight(image));
  _popupPaints++;
  [self layoutPopup];
  [CATransaction commit];
}

- (void)resetPopup {
  _popupVisible = NO;
  _popupPainted = NO;
  if (_popupLayer) {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _popupLayer.hidden = YES;
    _popupLayer.contents = nil;
    [CATransaction commit];
  }
  if (_mouseMonitor) [NSEvent removeMonitor:_mouseMonitor];
  _mouseMonitor = nil;
  for (id observer in _observers) [NSNotificationCenter.defaultCenter removeObserver:observer];
  _observers = nil;
}

- (void)finishMenu:(NSInteger)command {
  cef_run_context_menu_callback_t *callback = _menuCallback;
  _menuCallback = nullptr;
  _menu = nil;
  _menuTarget = nil;
  if (!callback) return;
  if (!gCEFShutDown) {
    if (command >= 0 && !gCEFStopping) callback->cont(callback, (int)command, EVENTFLAG_NONE);
    else callback->cancel(callback);
    callback->base.release(&callback->base);
  }
}

- (void)presentMenu {
  IFSurface *surface = _surface;
  if (!_menuCallback || !_menu) return;
  if (!surface.window || !surface.acceptsPaint || gCEFStopping) {
    [self finishMenu:-1];
    return;
  }
  _menuShows++;
  // UI tests cannot click through a modal menu; they pick an item with IFSurfaceChooseMenuItem instead.
  if (IFTestMode()) return;
  NSMenu *menu = _menu;
  IFMenuTarget *target = _menuTarget;
  [menu popUpMenuPositioningItem:nil atLocation:_menuPoint inView:surface];
  if (_menu == menu) [self finishMenu:target.chosen];
}
@end

static bool IFMouseInPopup(NSView *view, double x, double y, cef_mouse_event_t *mouse) {
  IFSurfaceInput *input = objc_getAssociatedObject(view, &kIFInputKey);
  const cef_rect_t shown = input.popupRect, place = input.popupPlace;
  if (!input.popupVisible || !NSPointInRect(NSMakePoint(x, y), NSMakeRect(shown.x, shown.y, shown.width, shown.height))) return false;
  mouse->x = place.x + (int)((x - shown.x) * place.width / shown.width);
  mouse->y = place.y + (int)((y - shown.y) * place.height / shown.height);
  return true;
}

void IFResetSurfaceInput(NSView *view) {
  IFSurfaceInput *input = objc_getAssociatedObject(view, &kIFInputKey);
  [input resetPopup];
  [input.menu cancelTracking];
  if (input.menuCallback) [input finishMenu:-1];
  input.controlClick = NO;
  input.cursorType = CT_POINTER;
  input.cursor = NSCursor.arrowCursor;
  [input applyCursor];
}

// Closes the dropdown without moving the page focus: Blink cancels its popup when the page blurs.
void IFDismissPopup(NSView *view) {
  IFSurfaceInput *input = objc_getAssociatedObject(view, &kIFInputKey);
  if (!input.popupVisible) return;
  const bool focused = view.window.firstResponder == view;
  IFWithHost(view, ^(cef_browser_host_t *host) {
    host->set_focus(host, 0);
    if (focused) host->set_focus(host, 1);
  });
}

bool IFSurfaceWheelAt(NSView *view, NSPoint point, double dx, double dy, bool precise, uint32_t modifiers) {
  IFSurfaceInput *input = objc_getAssociatedObject(view, &kIFInputKey);
  if (!input.popupVisible) return false;
  const cef_rect_t rect = input.popupRect;
  if (!NSPointInRect(point, NSMakeRect(rect.x, rect.y, rect.width, rect.height))) {
    // Scrolling or zooming the canvas moves the page away from its dropdown.
    IFDismissPopup(view);
    return false;
  }
  // Deltas are device points; the page measures in layout pixels.
  const double scale = std::max(0.01, [view convertSize:NSMakeSize(1, 0) toView:nil].width);
  const double unit = (precise ? 1. : 40.) / scale;
  IFWithHost(view, ^(cef_browser_host_t *host) {
    cef_mouse_event_t mouse = IFMouseAt(view, point.x, point.y, modifiers);
    host->send_mouse_wheel_event(host, &mouse, (int)lround(dx * unit), (int)lround(dy * unit));
  });
  return true;
}

bool IFSurfaceHandleWheel(NSView *view, NSEvent *event) {
  return IFSurfaceWheelAt(view, [view convertPoint:event.locationInWindow fromView:nil], event.scrollingDeltaX,
                          event.scrollingDeltaY, event.hasPreciseScrollingDeltas, IFModifiers(event));
}

void IFSurfaceFinishComposing(NSView *view) { [(IFSurface *)view finishComposing]; }

// --- Test hooks -------------------------------------------------------------

NSString *IFSurfaceDebugState(NSView *view) {
  if (![view isKindOfClass:IFSurface.class]) return nil;
  IFSurface *surface = (IFSurface *)view;
  IFSurfaceInput *input = IFInput(view);
  const cef_rect_t rect = input.popupRect;
  CALayer *host = view.layer;
  NSDictionary *state = @{
    @"cursor": IFCursorName(input.cursorType),
    @"cursorApplied": @(NSCursor.currentCursor == input.cursor),
    @"popup": @{
      @"visible": @(input.popupVisible), @"painted": @(input.popupPainted),
      @"rect": @[@(rect.x), @(rect.y), @(rect.width), @(rect.height)],
      @"pixels": @[@(input.popupPixels.width), @(input.popupPixels.height)],
      @"shows": @(input.popupShows), @"paints": @(input.popupPaints),
      @"layerHidden": @(input.popupLayer.hidden), @"layerHasContents": @(input.popupLayer.contents != nil),
    },
    @"menu": @{@"open": @(input.menuCallback != nullptr), @"shows": @(input.menuShows),
               @"items": input.menuLog ?: @[]},
    @"paint": @{
      @"steady": @(surface.paint == IFPaint::steady && !surface.settling), @"presented": @(surface.presented), @"refused": @(surface.refused),
      @"density": @(surface.shown.density()), @"needed": @(surface.needed), @"colors": surface.watchedColors ?: @[],
      @"part": NSStringFromRect(surface.shown.rect()), @"width": @(surface.shown.width * 2), @"height": @(surface.shown.height * 2),
      @"covers": @(NSContainsRect(NSInsetRect(surface.shown.rect(), -0.6, -0.6),
                                  NSIntersectionRect(view.visibleRect, (NSRect){NSZeroPoint, surface.layoutSize}))),
    },
    @"layer": @{@"flipped": @(host.isGeometryFlipped),
                @"bounds": @[@(host.bounds.size.width), @(host.bounds.size.height)]},
  };
  NSData *json = [NSJSONSerialization dataWithJSONObject:state options:0 error:nil];
  return json ? [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] : nil;
}

void IFSurfaceWatch(NSView *view, double x, double y) {
  IFSurface *surface = (IFSurface *)view;
  surface.watched = NSMakePoint(x, y);
  surface.watchedColors = [NSMutableArray array];
}

static NSMenuItem *IFFindItem(NSMenu *menu, NSInteger command) {
  for (NSMenuItem *item in menu.itemArray) {
    if (item.isSeparatorItem) continue;
    if (item.submenu) {
      if (auto *found = IFFindItem(item.submenu, command)) return found;
    } else if (item.tag == command) {
      return item;
    }
  }
  return nil;
}

bool IFSurfaceChooseMenuItem(NSView *view, int command) {
  IFSurfaceInput *input = objc_getAssociatedObject(view, &kIFInputKey);
  if (!input.menuCallback) return false;
  if (command >= 0) {
    NSMenuItem *item = IFFindItem(input.menu, command);
    if (!item || !item.enabled) return false;
  }
  [input finishMenu:command];
  return true;
}

// --- CEF handlers -------------------------------------------------------------

namespace {
template <typename T>
struct IFSurfaceHandler {
  T api{};
  std::atomic<int> refs{1};
  __weak IFSurface *surface;
};

template <typename T>
IFSurfaceHandler<T> *IFHandlerOf(void *self) { return reinterpret_cast<IFSurfaceHandler<T> *>(self); }

template <typename T>
T *IFMakeSurfaceHandler(IFSurface *surface) {
  auto *handler = new IFSurfaceHandler<T>;
  handler->surface = surface;
  auto &base = handler->api.base;
  base.size = sizeof(T);
  base.add_ref = [](cef_base_ref_counted_t *self) { ++IFHandlerOf<T>(self)->refs; };
  base.release = [](cef_base_ref_counted_t *self) -> int {
    auto *handler = IFHandlerOf<T>(self);
    if (--handler->refs) return 0;
    delete handler;
    return 1;
  };
  base.has_one_ref = [](cef_base_ref_counted_t *self) -> int { return IFHandlerOf<T>(self)->refs == 1; };
  base.has_at_least_one_ref = [](cef_base_ref_counted_t *self) -> int { return IFHandlerOf<T>(self)->refs > 0; };
  return &handler->api;
}

template <typename T>
void IFRelease(T *object) {
  if (object) object->base.release(&object->base);
}

// "Cu&t" marks the key of a menu on Windows; "&&" is a real one.
NSString *IFMenuTitle(NSString *label) {
  NSMutableArray *parts = [NSMutableArray array];
  for (NSString *part in [label componentsSeparatedByString:@"&&"]) [parts addObject:[part stringByReplacingOccurrencesOfString:@"&" withString:@""]];
  return [parts componentsJoinedByString:@"&"];
}

NSMenu *IFBuildMenu(cef_menu_model_t *model, IFMenuTarget *target, NSMutableArray *log, int depth) {
  NSMenu *menu = [[NSMenu alloc] init];
  menu.autoenablesItems = NO;
  const size_t count = model->get_count(model);
  for (size_t i = 0; i < count; i++) {
    if (!model->is_visible_at(model, i)) continue;
    const cef_menu_item_type_t type = model->get_type_at(model, i);
    if (type == MENUITEMTYPE_NONE) continue;
    if (type == MENUITEMTYPE_SEPARATOR) {
      if (menu.numberOfItems && !menu.itemArray.lastObject.isSeparatorItem)
        [menu addItem:NSMenuItem.separatorItem];
      continue;
    }
    NSString *title = IFMenuTitle(IFStringFromUserFree(model->get_label_at(model, i)));
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:@selector(pick:) keyEquivalent:@""];
    item.target = target;
    item.tag = model->get_command_id_at(model, i);
    item.enabled = model->is_enabled_at(model, i) != 0;
    if (type == MENUITEMTYPE_CHECK || type == MENUITEMTYPE_RADIO)
      item.state = model->is_checked_at(model, i) ? NSControlStateValueOn : NSControlStateValueOff;
    [log addObject:@{@"id": @(item.tag), @"title": title, @"enabled": @(item.enabled),
                     @"checked": @(item.state == NSControlStateValueOn), @"depth": @(depth),
                     @"submenu": @(type == MENUITEMTYPE_SUBMENU)}];
    if (type == MENUITEMTYPE_SUBMENU) {
      cef_menu_model_t *sub = model->get_sub_menu_at(model, i);
      if (!sub) continue;
      NSMenu *submenu = IFBuildMenu(sub, target, log, depth + 1);
      IFRelease(sub);
      if (!submenu.numberOfItems) continue;
      submenu.title = title;
      item.submenu = submenu;
      item.action = nil;
    }
    [menu addItem:item];
  }
  while (menu.numberOfItems && menu.itemArray.lastObject.isSeparatorItem)
    [menu removeItemAtIndex:menu.numberOfItems - 1];
  return menu;
}

template <typename T>
IFSurface *IFSurfaceOf(T *handler) { return IFHandlerOf<T>(handler)->surface; }

cef_display_handler_t *IFMakeDisplayHandler(IFSurface *surface) {
  auto *display = IFMakeSurfaceHandler<cef_display_handler_t>(surface);
  display->on_cursor_change = [](cef_display_handler_t *self, cef_browser_t *browser, cef_cursor_handle_t,
                                 cef_cursor_type_t type, const cef_cursor_info_t *info) -> int {
    if (IFSurface *view = IFSurfaceOf(self)) {
      IFSurfaceInput *input = IFInput(view);
      input.cursorType = type;
      input.cursor = IFCursorFor(type, info);
      [input applyCursor];
    }
    browser->base.release(&browser->base);
    return 1;
  };
  return display;
}

cef_context_menu_handler_t *IFMakeContextMenuHandler(IFSurface *surface) {
  auto *menu = IFMakeSurfaceHandler<cef_context_menu_handler_t>(surface);
  // The page offers navigation and source commands that mean nothing inside the editor.
  menu->on_before_context_menu = [](cef_context_menu_handler_t *, cef_browser_t *browser, cef_frame_t *frame,
                                    cef_context_menu_params_t *params, cef_menu_model_t *model) {
    for (int command : {MENU_ID_BACK, MENU_ID_FORWARD, MENU_ID_RELOAD, MENU_ID_RELOAD_NOCACHE, MENU_ID_STOPLOAD,
                        MENU_ID_FIND, MENU_ID_PRINT, MENU_ID_VIEW_SOURCE})
      model->remove(model, command);
    IFRelease(model);
    IFRelease(params);
    IFRelease(frame);
    IFRelease(browser);
  };
  menu->run_context_menu = [](cef_context_menu_handler_t *self, cef_browser_t *browser, cef_frame_t *frame,
                              cef_context_menu_params_t *params, cef_menu_model_t *model,
                              cef_run_context_menu_callback_t *callback) -> int {
    IFSurface *view = IFSurfaceOf(self);
    IFSurfaceInput *input = view ? IFInput(view) : nil;
    IFMenuTarget *target = [[IFMenuTarget alloc] init];
    NSMutableArray *log = [NSMutableArray array];
    NSMenu *built = input ? IFBuildMenu(model, target, log, 0) : nil;
    NSPoint point = NSMakePoint(params->get_xcoord(params), params->get_ycoord(params));
    if (view) point = IFLayoutRect(view, (NSRect){point, NSZeroSize}).origin;
    IFRelease(model);
    IFRelease(params);
    IFRelease(frame);
    IFRelease(browser);
    if (!input || !view.acceptsPaint || !built.numberOfItems || input.menuCallback) {
      callback->cancel(callback);
      IFRelease(callback);
      return 1;
    }
    // The callback keeps its reference until the user chooses, and the menu itself opens after this returns.
    input.menuCallback = callback;
    input.menu = built;
    input.menuTarget = target;
    input.menuPoint = point;
    input.menuLog = log;
    dispatch_async(dispatch_get_main_queue(), ^{ [input presentMenu]; });
    return 1;
  };
  return menu;
}

// Command keys the page left alone are the main menu's. CEF would hand them to the main menu itself, but only to
// the key window's first responder and with Shift shortcuts matched loosely (Shift-Command-Z ran Undo). This handler
// claims them instead (returning 1 stops CEF's own pass, which also ran Paste twice) and sends the matching item's
// action straight to the surface, or lets the main menu take keys the surface has no action for.
cef_keyboard_handler_t *IFMakeKeyboardHandler(IFSurface *surface) {
  auto *keyboard = IFMakeSurfaceHandler<cef_keyboard_handler_t>(surface);
  keyboard->on_key_event = [](cef_keyboard_handler_t *self, cef_browser_t *browser, const cef_key_event_t *event,
                              cef_event_handle_t os_event) -> int {
    const bool command = event->type == KEYEVENT_RAWKEYDOWN && (event->modifiers & EVENTFLAG_COMMAND_DOWN) &&
                         os_event;
    NSEvent *native = command ? (__bridge NSEvent *)os_event : nil;
    IFRelease(browser);
    // ⌘ pressed by itself arrives as a change of modifiers, which no menu item answers.
    if (!native || native.type != NSEventTypeKeyDown) return 0;
    __weak IFSurface *weak = IFSurfaceOf(self);
    dispatch_async(dispatch_get_main_queue(), ^{
      IFSurface *view = weak;
      if (!view || view.window.firstResponder != view) return;
      // Straight to this surface: the window may not be key (a driven or backgrounded app), and then the menu's
      // own dispatch would find no first responder.
      NSMenuItem *item = IFMenuItemForKey(NSApp.mainMenu, native, NO);
      if (item && [view respondsToSelector:item.action]) [NSApp sendAction:item.action to:view from:item];
      else if (item && !NSApp.keyWindow && [view.window respondsToSelector:item.action]) [NSApp sendAction:item.action to:view.window from:item];
      else [NSApp.mainMenu performKeyEquivalent:native];
    });
    return 1;
  };
  return keyboard;
}

void IFShowPopupImage(IFSurface *view, CGImageRef image) {
  [IFInput(view) paintPopup:image];
}

void IFInstallPopupSupport(cef_render_handler_t *render) {
  render->on_popup_show = [](cef_render_handler_t *self, cef_browser_t *browser, int show) {
    IFSurface *view = ((IFRender *)self)->surface;
    [IFInput(view) setPopupShown:show && view.acceptsPaint];
    browser->base.release(&browser->base);
  };
  render->on_popup_size = [](cef_render_handler_t *self, cef_browser_t *browser, const cef_rect_t *rect) {
    IFSurface *view = ((IFRender *)self)->surface;
    // Chromium makes a dropdown larger with the pinch zoom, and not with the emulation scale. Shown above its control, it
    // keeps its lower edge there.
    NSRect place = IFLayoutRect(view, NSMakeRect(rect->x, rect->y, rect->width, rect->height));
    const double larger = view.raster.scale;
    if (NSMaxY(place) <= NSMinY(view.caret) + 1) place.origin.y -= place.size.height * (larger - 1);
    IFInput(view).popupPlace = *rect;
    [IFInput(view) setPopupRect:{(int)lround(place.origin.x), (int)lround(place.origin.y),
                                 (int)lround(place.size.width * larger), (int)lround(place.size.height * larger)}];
    browser->base.release(&browser->base);
  };
}
}  // namespace
