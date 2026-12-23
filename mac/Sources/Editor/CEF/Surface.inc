// Included by Bridge.mm so the surface shares its browser registry and CEF lifetime.
#import <Metal/Metal.h>

@class IFTextInput;

@interface IFSurface : NSView  // NSTextInputClient in SurfaceText.inc
@property(nonatomic, strong) IFTextInput *text;  // Text input state, see SurfaceText.inc.
@property(nonatomic) NSRect caret;                // Last known caret, the fallback anchor for input methods.
@property(nonatomic) BOOL acceptsPaint;
@property(nonatomic) float rasterScale;
@property(nonatomic, strong) id<MTLCommandQueue> queue;
@property(nonatomic, strong) NSMutableArray<IOSurface *> *buffers;
@property(nonatomic) NSSize lastRaster;
@property(nonatomic) NSSize layoutSize;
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

// A sheet switch reuses the same browser, often at exactly the same raster
// size. Never move a populated layer to the new sheet or publish transition
// paints there. The canvas preview remains underneath until the next paint.
void IFSetSurfaceActive(NSView *view, bool active) {
  IFSurface *surface = (IFSurface *)view;
  surface.acceptsPaint = active;
  if (!active) {
    IFResetSurfaceInput(view);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [surface.layer removeAllAnimations];
    surface.layer.contents = nil;
    [CATransaction commit];
    return;
  }
  // The page may already have finished painting while presentation was gated.
  IFWithHost(view, ^(cef_browser_host_t *host) { host->invalidate(host, PET_VIEW); });
}

void IFUpdateSurface(NSView *view, double scale) {
  IFSurface *surface = (IFSurface *)view;
  NSSize size = view.frame.size;
  if (size.width < 1 || size.height < 1) return;
  // The canvas preserves the sheet aspect ratio even across fit-to-window changes.
  NSSize layout = NSMakeSize(1200, floor(1200 * size.height / size.width + 1e-6));

  double requested = scale * size.width / layout.width;
  float raster = std::clamp(ceil(requested * 2) / 2, 1., 3.);
  // A new frame size scales bounds that were set before.
  if (!NSEqualSizes(view.bounds.size, layout)) view.bounds = (NSRect){NSZeroPoint, layout};
  if (surface.rasterScale == raster && NSEqualSizes(surface.layoutSize, layout)) return;
  // A dropdown was rendered for the old resolution and layout.
  IFDismissPopup(view);
  surface.layoutSize = layout;
  surface.rasterScale = raster;
  IFWithHost(view, ^(cef_browser_host_t *host) {
    host->notify_screen_info_changed(host);
    host->was_resized(host);
  });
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
    cef_mouse_event_t mouse{};
    mouse.x = floor(p.x);
    mouse.y = floor(p.y);
    mouse.modifiers = flags;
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

bool IFMatches(IFSurface *view, size_t width, size_t height) {
  NSSize layout = view.layoutSize;
  return view.acceptsPaint && width && height && fabs(width - layout.width * view.rasterScale) <= 1 &&
         fabs(height - layout.height * view.rasterScale) <= 1;
}

void IFSwap(IFSurface *view, id contents, size_t width, size_t height, const char *source, double start) {
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  view.layer.contents = contents;
  [CATransaction commit];
  NSSize size = NSMakeSize(width, height);
  if (!NSEqualSizes(view.lastRaster, size)) {
    fprintf(stderr, "OSR %s %zux%zu @%.1f, first frame copy %.2f ms\n",
            source, width, height, view.rasterScale, 1000 * (CACurrentMediaTime() - start));
    view.lastRaster = size;
  }
}

// Chromium recycles the source as soon as the callback returns. Complete the
// blit here. Only app-owned surfaces may outlive the callback in Core Animation.
bool IFBlit(IFSurface *view, IOSurfaceRef source) {
  if (!view.queue || IOSurfaceGetPixelFormat(source) != 'BGRA') return false;
  const double start = CACurrentMediaTime();
  size_t w = IOSurfaceGetWidth(source), h = IOSurfaceGetHeight(source);
  if (!IFMatches(view, w, h)) return true;
  IOSurface *target = nil;
  if (view.buffers.firstObject.width != w || view.buffers.firstObject.height != h)
    [view.buffers removeAllObjects];
  for (IOSurface *candidate in view.buffers) {
    if (candidate != view.layer.contents && !IOSurfaceIsInUse((__bridge IOSurfaceRef)candidate)) {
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
  IFSwap(view, target, w, h, "IOSurface/Metal", start);
  return true;
}

void IFShowPopupImage(IFSurface *view, CGImageRef image);

// Software frames, small popup widgets and fallback for unsupported textures
// share an immutable copy. A popup has its own dimensions and layer.

void IFPresent(IFSurface *view, cef_paint_element_type_t type, const void *pixels, size_t width, size_t height,
               size_t stride, bool rgba, const char *source) {
  if (!pixels || !width || !height || stride < width * 4) return;
  if (!view.acceptsPaint || (type == PET_VIEW && !IFMatches(view, width, height))) return;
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
    NSSize size = ((IFRender *)self)->surface.layoutSize;
    *rect = {0, 0, (int)size.width, (int)size.height};
    browser->base.release(&browser->base);
  };
  api.get_screen_point = [](cef_render_handler_t *self, cef_browser_t *browser,
                            int x, int y, int *sx, int *sy) {
    IFSurface *view = ((IFRender *)self)->surface;
    NSPoint point = [view.window convertPointToScreen:[view convertPoint:NSMakePoint(x, y) toView:nil]];
    *sx = lround(point.x);
    *sy = lround(point.y);
    browser->base.release(&browser->base);
    return view.window ? 1 : 0;
  };
  api.get_screen_info = [](cef_render_handler_t *self, cef_browser_t *browser, cef_screen_info_t *info) {
    IFSurface *view = ((IFRender *)self)->surface;
    info->device_scale_factor = view.rasterScale;
    info->rect = info->available_rect = {0, 0, (int)view.layoutSize.width, (int)view.layoutSize.height};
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
