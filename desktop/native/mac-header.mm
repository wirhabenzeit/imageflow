#import <AppKit/AppKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <node_api.h>
#include <cstring>
#include <string>
#include <vector>

// A transparent native drag target lets AppKit receive mouseDown directly,
// before Chromium handles it. Buttons and the document pass through untouched.
@interface ImageFlowToolbarDrag : NSView
@property(nonatomic, copy) NSArray<NSValue *> *regions;
@property(nonatomic, strong) NSValue *frameBeforeFill;
- (void)performTitleBarAction;
@end
@implementation ImageFlowToolbarDrag
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (NSView *)hitTest:(NSPoint)point {
  NSEvent *event = NSApp.currentEvent;
  if ((event.modifierFlags & NSEventModifierFlagControl) || event.type == NSEventTypeRightMouseDown ||
      (self.window.styleMask & NSWindowStyleMaskFullScreen) || !self.regions.count) return nil;
  NSPoint local = [self convertPoint:point fromView:self.superview];
  if (!NSPointInRect(local, self.regions.firstObject.rectValue)) return nil;
  for (NSUInteger index = 1; index < self.regions.count; ++index) {
    if (NSPointInRect(local, self.regions[index].rectValue)) return nil;
  }
  return self;
}
- (void)mouseDown:(NSEvent *)event {
  if (event.clickCount != 2) {
    [self.window performWindowDragWithEvent:event];
    return;
  }
  [self performTitleBarAction];
}
// The user's "Double-click a window's title bar to" setting, for the blank editor toolbar and the title row above it.
- (void)performTitleBarAction {
  NSWindow *window = self.window;
  NSString *action = [NSUserDefaults.standardUserDefaults stringForKey:@"AppleActionOnDoubleClick"];
  if (!action || [action isEqualToString:@"Maximize"] || [action isEqualToString:@"Zoom"]) {
    [window performZoom:nil];
  } else if ([action isEqualToString:@"Minimize"]) {
    [window performMiniaturize:nil];
  } else if ([action isEqualToString:@"Fill"] && (window.styleMask & NSWindowStyleMaskResizable)) {
    NSScreen *screen = window.screen;
    if (!screen) return;
    NSRect visible = screen.visibleFrame;
    if (NSEqualRects(window.frame, visible)) {
      if (self.frameBeforeFill) {
        [window setFrame:[window constrainFrameRect:self.frameBeforeFill.rectValue toScreen:screen] display:YES];
        self.frameBeforeFill = nil;
      }
    } else {
      self.frameBeforeFill = [NSValue valueWithRect:window.frame];
      [window setFrame:visible display:YES];
    }
  }
}
@end

static ImageFlowToolbarDrag *dragView(NSWindow *window) {
  for (NSView *view in window.contentView.subviews) {
    if ([view isKindOfClass:ImageFlowToolbarDrag.class]) return (ImageFlowToolbarDrag *)view;
  }
  return nil;
}

// Whether a double-click at `point` (window coordinates) is on the blank title row above the content: not on a window
// button or the document icon, which keep their own clicks.
static BOOL inBlankTitleRow(NSWindow *window, NSPoint point) {
  if (window.styleMask & NSWindowStyleMaskFullScreen) return NO;
  NSRect content = [window.contentView convertRect:window.contentView.bounds toView:nil];
  if (point.y < NSMaxY(content) || point.y > NSHeight(window.frame) || point.x < 0 || point.x > NSWidth(window.frame)) return NO;
  for (NSNumber *kind in @[@(NSWindowCloseButton), @(NSWindowMiniaturizeButton), @(NSWindowZoomButton), @(NSWindowDocumentIconButton)]) {
    NSButton *button = [window standardWindowButton:(NSWindowButton)kind.integerValue];
    if (button && !button.isHidden && NSPointInRect(point, NSInsetRect([button convertRect:button.bounds toView:nil], -2, -2))) return NO;
  }
  return YES;
}

// AppKit's title row in these windows passes its clicks to Electron's content view, which ignores double-clicks, so
// only the toolbar below it zoomed the window (beta finding F-031). One monitor serves every configured window.
static void watchTitleRow() {
  static id monitor = nil;
  if (monitor) return;
  monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown handler:^NSEvent *(NSEvent *event) {
    NSWindow *window = event.window;
    if (event.clickCount != 2 || (event.modifierFlags & NSEventModifierFlagControl) || !window) return event;
    ImageFlowToolbarDrag *drag = nil;
    for (NSView *view in window.contentView.subviews) if ([view isKindOfClass:ImageFlowToolbarDrag.class]) drag = (ImageFlowToolbarDrag *)view;
    if (!drag || !inBlankTitleRow(window, event.locationInWindow)) return event;
    [drag performTitleBarAction];
    return nil;
  }];
}

// Electron exposes its NSView, but not AppKit's centered document-title layout.
// Keep the real title/proxy button: AppKit continues to own its path menu and dragging.
static NSWindow *windowArgument(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value args[1];
  void *bytes = nullptr;
  size_t length = 0;
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  if (argc < 1 || napi_get_buffer_info(env, args[0], &bytes, &length) != napi_ok || length != sizeof(void *)) {
    napi_throw_type_error(env, nullptr, "Expected Electron's native NSView handle.");
    return nil;
  }
  if (![NSThread isMainThread]) {
    napi_throw_error(env, nullptr, "Configure the document header on the main thread.");
    return nil;
  }
  void *pointer = nullptr;
  std::memcpy(&pointer, bytes, sizeof(pointer));
  NSWindow *window = ((__bridge NSView *)pointer).window;
  if (!window) {
    napi_throw_error(env, nullptr, "The document view has no window.");
    return nil;
  }
  return window;
}

static napi_value configure(napi_env env, napi_callback_info info) {
  NSWindow *window = windowArgument(env, info);
  if (!window) return nullptr;
  // This public AppKit style keeps the document title centered on macOS 27 as well.
  // No native toolbar row is shown: the existing editor controls sit directly below it.
  NSToolbar *toolbar = [[NSToolbar alloc] initWithIdentifier:@"ImageFlowDocumentHeader"];
  window.toolbar = toolbar;
  toolbar.visible = NO;
  window.toolbarStyle = NSWindowToolbarStylePreference;
  window.titleVisibility = NSWindowTitleVisible;
  window.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
  window.titlebarAppearsTransparent = YES;
  // Match --panel-surface in theme.css, including changes to the app's appearance.
  window.backgroundColor = [NSColor colorWithName:@"ImageFlowHeader" dynamicProvider:^NSColor *(NSAppearance *appearance) {
    BOOL dark = [[appearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqualToString:NSAppearanceNameDarkAqua];
    CGFloat channel = (dark ? 37.0 : 245.0) / 255.0;
    return [NSColor colorWithSRGBRed:channel green:channel blue:channel alpha:1.0];
  }];
  if (!dragView(window)) {
    ImageFlowToolbarDrag *drag = [[ImageFlowToolbarDrag alloc] initWithFrame:window.contentView.bounds];
    drag.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    drag.regions = @[];
    [window.contentView addSubview:drag positioned:NSWindowAbove relativeTo:nil];
  }
  watchTitleRow();
  napi_value result;
  napi_get_undefined(env, &result);
  return result;
}

static napi_value setDragRegions(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value args[2];
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  // The first argument is validated using the same native-handle checks.
  NSWindow *window = windowArgument(env, info);
  if (!window) return nullptr;
  bool array = false;
  uint32_t length = 0;
  if (argc != 2 || napi_is_array(env, args[1], &array) != napi_ok || !array ||
      napi_get_array_length(env, args[1], &length) != napi_ok || length > 128) {
    napi_throw_type_error(env, nullptr, "Expected toolbar rectangles.");
    return nullptr;
  }
  NSMutableArray<NSValue *> *regions = [NSMutableArray arrayWithCapacity:length];
  for (uint32_t index = 0; index < length; ++index) {
    napi_value rect;
    napi_get_element(env, args[1], index, &rect);
    double numbers[4];
    const char *keys[] = {"x", "y", "width", "height"};
    for (int key = 0; key < 4; ++key) {
      napi_value value;
      if (napi_get_named_property(env, rect, keys[key], &value) != napi_ok ||
          napi_get_value_double(env, value, &numbers[key]) != napi_ok) {
        napi_throw_type_error(env, nullptr, "Expected numeric toolbar coordinates.");
        return nullptr;
      }
    }
    [regions addObject:[NSValue valueWithRect:NSMakeRect(numbers[0], numbers[1], numbers[2], numbers[3])]];
  }
  ImageFlowToolbarDrag *drag = dragView(window);
  drag.regions = regions;
  napi_value result;
  napi_get_undefined(env, &result);
  return result;
}

static NSString *stringValue(napi_env env, napi_value value) {
  napi_valuetype type;
  size_t length = 0;
  if (napi_typeof(env, value, &type) != napi_ok || type != napi_string ||
      napi_get_value_string_utf8(env, value, nullptr, 0, &length) != napi_ok) return nil;
  std::string text(length, '\0');
  napi_get_value_string_utf8(env, value, text.data(), length + 1, &length);
  return [[NSString alloc] initWithBytes:text.data() length:length encoding:NSUTF8StringEncoding];
}

static napi_value property(napi_env env, napi_value object, const char *key) {
  napi_value value = nullptr;
  napi_get_named_property(env, object, key, &value);
  return value;
}

// One option asked in a save panel: a pop-up button when the description lists `options`, otherwise a checkbox, with
// its note under it in smaller text. `value` is the selected index, or 1 for a checked box.
static NSControl *savePanelControl(napi_env env, napi_value spec, NSView **view) {
  NSString *label = stringValue(env, property(env, spec, "label")) ?: @"";
  NSString *note = stringValue(env, property(env, spec, "note"));
  int32_t value = 0;
  napi_get_value_int32(env, property(env, spec, "value"), &value);
  napi_value options = property(env, spec, "options");
  bool popup = false;
  napi_is_array(env, options, &popup);
  NSControl *control;
  NSView *row;
  if (popup) {
    NSPopUpButton *button = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    uint32_t count = 0;
    napi_get_array_length(env, options, &count);
    for (uint32_t index = 0; index < count; ++index) {
      napi_value item;
      napi_get_element(env, options, index, &item);
      [button addItemWithTitle:stringValue(env, item) ?: @""];
    }
    if (value >= 0 && value < button.numberOfItems) [button selectItemAtIndex:value];
    button.accessibilityLabel = label;
    NSStackView *pair = [NSStackView stackViewWithViews:@[[NSTextField labelWithString:[label stringByAppendingString:@":"]], button]];
    pair.alignment = NSLayoutAttributeFirstBaseline;
    control = button;
    row = pair;
  } else {
    NSButton *button = [NSButton checkboxWithTitle:label target:nil action:nil];
    button.state = value ? NSControlStateValueOn : NSControlStateValueOff;
    control = button;
    row = button;
  }
  NSMutableArray<NSView *> *rows = [NSMutableArray arrayWithObject:row];
  if (note.length) {
    NSTextField *text = [NSTextField wrappingLabelWithString:note];
    text.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    text.textColor = NSColor.secondaryLabelColor;
    text.selectable = NO;
    text.alignment = popup ? NSTextAlignmentCenter : NSTextAlignmentNatural;
    // The panel is as wide as its accessory view; this is about the width it has without one.
    text.preferredMaxLayoutWidth = 330;
    [rows addObject:text];
    control.accessibilityHelp = note;
  }
  NSStackView *stack = [NSStackView stackViewWithViews:rows];
  stack.orientation = NSUserInterfaceLayoutOrientationVertical;
  stack.alignment = popup ? NSLayoutAttributeCenterX : NSLayoutAttributeLeading;
  stack.spacing = 6;
  *view = stack;
  return control;
}

// The options asked in a save panel (F-061), one under the other in the accessory view, each read back by its index,
// and the panel's own note, about all of them, once under the last.
static NSArray<NSControl *> *savePanelControls(napi_env env, napi_value list, NSString *note, NSView **accessory) {
  uint32_t count = 0;
  napi_get_array_length(env, list, &count);
  NSMutableArray<NSControl *> *controls = [NSMutableArray array];
  NSMutableArray<NSView *> *views = [NSMutableArray array];
  bool popups = true;
  for (uint32_t index = 0; index < count; ++index) {
    napi_value spec;
    napi_get_element(env, list, index, &spec);
    NSView *view;
    NSControl *control = savePanelControl(env, spec, &view);
    popups = popups && [control isKindOfClass:NSPopUpButton.class];
    [controls addObject:control];
    [views addObject:view];
  }
  if (note.length) {
    NSTextField *text = [NSTextField wrappingLabelWithString:note];
    text.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    text.textColor = NSColor.secondaryLabelColor;
    text.selectable = NO;
    text.alignment = NSTextAlignmentCenter;
    text.preferredMaxLayoutWidth = 330;
    [views addObject:text];
  }
  NSStackView *stack = [NSStackView stackViewWithViews:views];
  stack.orientation = NSUserInterfaceLayoutOrientationVertical;
  // A lone checkbox keeps to the leading edge; pop-ups, and options together, centre in the panel.
  stack.alignment = popups || count > 1 ? NSLayoutAttributeCenterX : NSLayoutAttributeLeading;
  stack.spacing = 12;
  stack.edgeInsets = NSEdgeInsetsMake(12, 20, 12, 20);
  *accessory = stack;
  return controls;
}

struct SavePanelAnswer {
  napi_deferred deferred;
  bool accepted = false;
  std::string path;
  std::vector<int32_t> values;
};

static void settleSavePanel(napi_env env, napi_value, void *, void *data) {
  SavePanelAnswer *answer = static_cast<SavePanelAnswer *>(data);
  if (env) {
    napi_value result, path, value;
    if (answer->accepted) {
      napi_create_object(env, &result);
      napi_create_string_utf8(env, answer->path.data(), answer->path.size(), &path);
      napi_set_named_property(env, result, "filePath", path);
      napi_value values;
      napi_create_array_with_length(env, answer->values.size(), &values);
      for (size_t index = 0; index < answer->values.size(); ++index) {
        napi_create_int32(env, answer->values[index], &value);
        napi_set_element(env, values, static_cast<uint32_t>(index), value);
      }
      napi_set_named_property(env, result, "values", values);
    } else napi_get_null(env, &result);
    napi_resolve_deferred(env, answer->deferred, result);
  }
  delete answer;
}

// The standard save sheet with options in it, which Electron's save dialog cannot show (#274, F-061). Resolves with the
// chosen path and each control's value, in order, or null when cancelled.
static napi_value savePanel(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value args[2];
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  NSWindow *window = windowArgument(env, info);
  if (!window) return nullptr;
  napi_valuetype type = napi_undefined;
  if (argc != 2 || napi_typeof(env, args[1], &type) != napi_ok || type != napi_object) {
    napi_throw_type_error(env, nullptr, "Expected a description of the save panel.");
    return nullptr;
  }
  napi_value spec = args[1];
  NSString *defaultPath = stringValue(env, property(env, spec, "defaultPath"));
  NSString *extension = stringValue(env, property(env, spec, "extension"));
  NSString *button = stringValue(env, property(env, spec, "buttonLabel"));
  if (!defaultPath.length || !extension.length) {
    napi_throw_type_error(env, nullptr, "A save panel needs a default path and an extension.");
    return nullptr;
  }
  NSSavePanel *panel = [NSSavePanel savePanel];
  if (button.length) panel.prompt = button;
  panel.directoryURL = [NSURL fileURLWithPath:defaultPath.stringByDeletingLastPathComponent isDirectory:YES];
  panel.nameFieldStringValue = defaultPath.lastPathComponent;
  panel.canSelectHiddenExtension = YES;
  // Nothing writes the tags to the file, so do not ask for them.
  panel.showsTagField = NO;
  // Not typeWithFilenameExtension: alone, which only finds flat files and so misses the registered book package.
  NSArray<UTType *> *types = [UTType typesWithTag:extension tagClass:UTTagClassFilenameExtension conformingToType:nil];
  if (!types.count) {
    UTType *unregistered = [UTType typeWithFilenameExtension:extension];
    types = unregistered ? @[unregistered] : @[];
  }
  panel.allowedContentTypes = types;
  napi_value list = property(env, spec, "controls");
  bool listed = false;
  napi_is_array(env, list, &listed);
  if (!listed) {
    napi_throw_type_error(env, nullptr, "A save panel needs a list of controls.");
    return nullptr;
  }
  NSView *accessory;
  NSArray<NSControl *> *controls = savePanelControls(env, list, stringValue(env, property(env, spec, "note")), &accessory);
  panel.accessoryView = accessory;

  napi_value promise, name;
  napi_threadsafe_function settle;
  SavePanelAnswer *answer = new SavePanelAnswer();
  napi_create_string_utf8(env, "ImageFlowSavePanel", NAPI_AUTO_LENGTH, &name);
  if (napi_create_threadsafe_function(env, nullptr, nullptr, name, 0, 1, nullptr, nullptr, nullptr, settleSavePanel, &settle) != napi_ok) {
    delete answer;
    napi_throw_error(env, nullptr, "The save panel could not be shown.");
    return nullptr;
  }
  napi_create_promise(env, &answer->deferred, &promise);
  // AppKit calls back outside any JavaScript scope; the threadsafe function enters one to resolve the promise.
  [panel beginSheetModalForWindow:window completionHandler:^(NSModalResponse response) {
    const char *path = panel.URL.path.UTF8String;
    answer->accepted = response == NSModalResponseOK && path;
    if (answer->accepted) answer->path = path;
    for (NSControl *control in controls) answer->values.push_back([control isKindOfClass:NSPopUpButton.class]
      ? static_cast<int32_t>(static_cast<NSPopUpButton *>(control).indexOfSelectedItem)
      : static_cast<NSButton *>(control).state == NSControlStateValueOn);
    if (napi_call_threadsafe_function(settle, answer, napi_tsfn_nonblocking) != napi_ok) delete answer;
    napi_release_threadsafe_function(settle, napi_tsfn_release);
  }];
  return promise;
}

struct OpenPanelAnswer {
  napi_deferred deferred;
  bool accepted = false;
  std::vector<std::string> paths;
  std::vector<int32_t> values;
};

static void settleOpenPanel(napi_env env, napi_value, void *, void *data) {
  OpenPanelAnswer *answer = static_cast<OpenPanelAnswer *>(data);
  if (env) {
    napi_value result, value;
    if (answer->accepted) {
      napi_create_object(env, &result);
      napi_value paths, values;
      napi_create_array_with_length(env, answer->paths.size(), &paths);
      for (size_t index = 0; index < answer->paths.size(); ++index) {
        napi_create_string_utf8(env, answer->paths[index].data(), answer->paths[index].size(), &value);
        napi_set_element(env, paths, static_cast<uint32_t>(index), value);
      }
      napi_set_named_property(env, result, "filePaths", paths);
      napi_create_array_with_length(env, answer->values.size(), &values);
      for (size_t index = 0; index < answer->values.size(); ++index) {
        napi_create_int32(env, answer->values[index], &value);
        napi_set_element(env, values, static_cast<uint32_t>(index), value);
      }
      napi_set_named_property(env, result, "values", values);
    } else napi_get_null(env, &result);
    napi_resolve_deferred(env, answer->deferred, result);
  }
  delete answer;
}

static bool boolProperty(napi_env env, napi_value object, const char *key) {
  bool flag = false;
  napi_get_value_bool(env, property(env, object, key), &flag);
  return flag;
}

// The standard open sheet with options in it, which Electron's open dialog cannot show: Import… asks there whether to
// copy the files into the book. Resolves with the chosen paths and each control's value, in order, or null when cancelled.
static napi_value openPanel(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value args[2];
  napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
  NSWindow *window = windowArgument(env, info);
  if (!window) return nullptr;
  napi_valuetype type = napi_undefined;
  if (argc != 2 || napi_typeof(env, args[1], &type) != napi_ok || type != napi_object) {
    napi_throw_type_error(env, nullptr, "Expected a description of the open panel.");
    return nullptr;
  }
  napi_value spec = args[1];
  NSOpenPanel *panel = [NSOpenPanel openPanel];
  NSString *title = stringValue(env, property(env, spec, "title"));
  NSString *button = stringValue(env, property(env, spec, "buttonLabel"));
  if (title.length) panel.message = title;
  if (button.length) panel.prompt = button;
  panel.canChooseFiles = boolProperty(env, spec, "files");
  panel.canChooseDirectories = boolProperty(env, spec, "directories");
  panel.allowsMultipleSelection = boolProperty(env, spec, "multiple");
  panel.canCreateDirectories = NO;
  napi_value extensions = property(env, spec, "extensions");
  bool listed = false;
  napi_is_array(env, extensions, &listed);
  if (listed) {
    uint32_t count = 0;
    napi_get_array_length(env, extensions, &count);
    NSMutableArray<UTType *> *types = [NSMutableArray array];
    for (uint32_t index = 0; index < count; ++index) {
      napi_value element;
      napi_get_element(env, extensions, index, &element);
      NSString *extension = stringValue(env, element);
      if (!extension.length) continue;
      NSArray<UTType *> *found = [UTType typesWithTag:extension tagClass:UTTagClassFilenameExtension conformingToType:nil];
      if (found.count) [types addObjectsFromArray:found];
      else if (UTType *unregistered = [UTType typeWithFilenameExtension:extension]) [types addObject:unregistered];
    }
    if (types.count) panel.allowedContentTypes = types;
  }
  napi_value list = property(env, spec, "controls");
  listed = false;
  napi_is_array(env, list, &listed);
  if (!listed) {
    napi_throw_type_error(env, nullptr, "An open panel needs a list of controls.");
    return nullptr;
  }
  NSView *accessory;
  NSArray<NSControl *> *controls = savePanelControls(env, list, stringValue(env, property(env, spec, "note")), &accessory);
  panel.accessoryView = accessory;
  // An open panel hides its accessory view behind Show Options; the option is the point of this panel.
  panel.accessoryViewDisclosed = YES;

  napi_value promise, name;
  napi_threadsafe_function settle;
  OpenPanelAnswer *answer = new OpenPanelAnswer();
  napi_create_string_utf8(env, "ImageFlowOpenPanel", NAPI_AUTO_LENGTH, &name);
  if (napi_create_threadsafe_function(env, nullptr, nullptr, name, 0, 1, nullptr, nullptr, nullptr, settleOpenPanel, &settle) != napi_ok) {
    delete answer;
    napi_throw_error(env, nullptr, "The open panel could not be shown.");
    return nullptr;
  }
  napi_create_promise(env, &answer->deferred, &promise);
  [panel beginSheetModalForWindow:window completionHandler:^(NSModalResponse response) {
    answer->accepted = response == NSModalResponseOK;
    if (answer->accepted) for (NSURL *url in panel.URLs) if (const char *path = url.path.UTF8String) answer->paths.push_back(path);
    for (NSControl *control in controls) answer->values.push_back([control isKindOfClass:NSPopUpButton.class]
      ? static_cast<int32_t>(static_cast<NSPopUpButton *>(control).indexOfSelectedItem)
      : static_cast<NSButton *>(control).state == NSControlStateValueOn);
    if (napi_call_threadsafe_function(settle, answer, napi_tsfn_nonblocking) != napi_ok) delete answer;
    napi_release_threadsafe_function(settle, napi_tsfn_release);
  }];
  return promise;
}

static napi_value initialize(napi_env env, napi_value exports) {
  napi_value function;
  napi_create_function(env, "configure", NAPI_AUTO_LENGTH, configure, nullptr, &function);
  napi_set_named_property(env, exports, "configure", function);
  napi_create_function(env, "setDragRegions", NAPI_AUTO_LENGTH, setDragRegions, nullptr, &function);
  napi_set_named_property(env, exports, "setDragRegions", function);
  napi_create_function(env, "savePanel", NAPI_AUTO_LENGTH, savePanel, nullptr, &function);
  napi_set_named_property(env, exports, "savePanel", function);
  napi_create_function(env, "openPanel", NAPI_AUTO_LENGTH, openPanel, nullptr, &function);
  napi_set_named_property(env, exports, "openPanel", function);
  return exports;
}

NAPI_MODULE(NODE_GYP_MODULE_NAME, initialize)
