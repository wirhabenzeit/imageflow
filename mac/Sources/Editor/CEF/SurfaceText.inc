// Included by Surface.inc: keyboard, text input (NSTextInputClient), IME composition, editing commands and
// focus for the off-screen editor. Follows Chromium's RenderWidgetHostViewCocoa: a key goes through the input
// method first, and only then is it sent as a raw key down (plus a char), as composition updates, or as text.
#include <vector>

// Text state that Chromium reports back to the surface, plus the input method's work during one keyDown.
@interface IFTextInput : NSObject
@property(nonatomic) NSRange selection;          // Chromium's selection in root-editable offsets.
@property(nonatomic, copy) NSString *selectedText;
@property(nonatomic, copy) NSString *markedText;  // nil when nothing is marked.
@property(nonatomic, strong) id markedValue;        // As the input method gave it, with clause underlines.
@property(nonatomic) CFTimeInterval markedSent;     // When the composition was last sent to Chromium.
@property(nonatomic) NSRange markedSelection;     // Selection inside the marked text.
@property(nonatomic) NSUInteger markedStart;      // Where composition began, until Chromium reports its range.
@property(nonatomic) NSRange composition;         // Chromium's composition range, NSNotFound until reported.
@property(nonatomic) std::vector<NSRect> characterBounds;
@property(nonatomic) NSUInteger boundsReport;     // Counts Chromium's reports of the composition's bounds.
// The focused field's text near the selection and the caret rect, read from the page (see -probeText).
@property(nonatomic, copy) NSString *context;
@property(nonatomic) NSUInteger contextStart;
@property(nonatomic) NSRect caretRect;            // In view coordinates; NSZeroRect when unknown.
@property(nonatomic) NSUInteger generation;
@property(nonatomic) BOOL probing;
@property(nonatomic) BOOL probeAgain;
// One keyDown at a time: what -interpretKeyEvents: asked for.
@property(nonatomic) BOOL handlingKeyDown;
@property(nonatomic, strong) NSMutableString *inserted;
@property(nonatomic) NSRange insertReplacement;
@property(nonatomic) NSRange markReplacement;
@property(nonatomic) BOOL markChanged;
@property(nonatomic) BOOL unmarkCalled;
@property(nonatomic) BOOL hasEditCommands;
@property(nonatomic) BOOL hasNonInsertCommands;
@property(nonatomic, strong) NSMutableArray<NSString *> *commands;  // Selectors of the key, in order.
@end

@implementation IFTextInput
- (instancetype)init {
  if ((self = [super init])) {
    _selection = NSMakeRange(0, 0);
    _selectedText = @"";
    _composition = NSMakeRange(NSNotFound, 0);
    _insertReplacement = _markReplacement = NSMakeRange(NSNotFound, 0);
    _inserted = [NSMutableString string];
    _commands = [NSMutableArray array];
  }
  return self;
}
@end

static cef_range_t IFCefRange(NSRange range) {
  if (range.location == NSNotFound) return {UINT32_MAX, UINT32_MAX};
  return {(uint32_t)range.location, (uint32_t)NSMaxRange(range)};
}

static NSString *IFPlainString(id value) {
  if ([value isKindOfClass:NSAttributedString.class]) return [value string];
  return [value isKindOfClass:NSString.class] ? value : @"";
}

static void IFWithCefString(NSString *string, void (^action)(const cef_string_t *)) {
  cef_string_t text{};
  NSUInteger length = string.length;
  std::vector<unichar> buffer(length + 1);
  [string getCharacters:buffer.data() range:NSMakeRange(0, length)];
  cef_string_utf16_set((const char16_t *)buffer.data(), length, &text, 1);
  action(&text);
  cef_string_clear(&text);
}

// Composition clauses as the input method underlines them; a thick underline marks the converted clause.
static std::vector<cef_composition_underline_t> IFUnderlines(id value) {
  __block std::vector<cef_composition_underline_t> result;
  if (![value isKindOfClass:NSAttributedString.class]) return result;
  NSAttributedString *string = value;
  [string enumerateAttribute:NSUnderlineStyleAttributeName inRange:NSMakeRange(0, string.length) options:0
                  usingBlock:^(id style, NSRange range, BOOL *) {
    if (!style) return;
    cef_composition_underline_t underline{};
    underline.size = sizeof(underline);
    underline.range = {(uint32_t)range.location, (uint32_t)NSMaxRange(range)};
    underline.color = 0xFF000000;
    NSColor *color = [[string attribute:NSUnderlineColorAttributeName atIndex:range.location effectiveRange:nullptr]
        colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    if (color)
      underline.color = (cef_color_t)lround(color.alphaComponent * 255) << 24 |
                        (cef_color_t)lround(color.redComponent * 255) << 16 |
                        (cef_color_t)lround(color.greenComponent * 255) << 8 | (cef_color_t)lround(color.blueComponent * 255);
    underline.thick = [style integerValue] > 1;
    underline.style = CEF_CUS_SOLID;
    result.push_back(underline);
  }];
  return result;
}

static uint32_t IFKeyModifiers(NSEvent *event) {
  uint32_t modifiers = IFModifiers(event);
  auto flags = event.modifierFlags;
  if (flags & NSEventModifierFlagCapsLock) modifiers |= EVENTFLAG_CAPS_LOCK_ON;
  if (flags & NSEventModifierFlagNumericPad) modifiers |= EVENTFLAG_IS_KEY_PAD;
  if (event.type == NSEventTypeKeyDown && event.isARepeat) modifiers |= EVENTFLAG_IS_REPEAT;
  return modifiers;
}

// AppKit spells a few keys differently from what Blink's key press tables expect.
static char16_t IFKeyCharacter(unichar c) {
  if (c == 0x19) return '\t';  // NSBackTabCharacter (Shift-Tab)
  if (c == 0x03) return '\r';  // NSEnterCharacter (keypad Enter)
  return c;
}

static cef_key_event_t IFKeyEvent(NSEvent *event, cef_key_event_type_t type) {
  cef_key_event_t key{};
  key.size = sizeof(key);
  key.type = type;
  key.native_key_code = event.keyCode;
  key.modifiers = IFKeyModifiers(event);
  // CEF rebuilds an NSEvent from these; no characters at all marks a modifier (flags changed) event.
  if (event.type == NSEventTypeKeyDown || event.type == NSEventTypeKeyUp) {
    if (event.characters.length) key.character = IFKeyCharacter([event.characters characterAtIndex:0]);
    if (event.charactersIgnoringModifiers.length)
      key.unmodified_character = IFKeyCharacter([event.charactersIgnoringModifiers characterAtIndex:0]);
  }
  return key;
}

// Editing items of the main menu go to the page first (it may handle the shortcut itself, like the rich text
// editor's undo); CEF hands keys the page leaves alone back to the main menu. Other menu items keep their key.
// Items of an auto-enabling menu are only validated when it is about to show, so a stale `enabled` can be NO.
static NSMenuItem *IFMenuItemForKey(NSMenu *menu, NSEvent *event, BOOL requireEnabled) {
  const NSEventModifierFlags mask = NSEventModifierFlagCommand | NSEventModifierFlagShift |
                                    NSEventModifierFlagOption | NSEventModifierFlagControl;
  // Only a key has characters: asking an event of a modifier alone (⌘ pressed by itself) for them raises an exception.
  if (event.type != NSEventTypeKeyDown && event.type != NSEventTypeKeyUp) return nil;
  NSString *key = event.charactersIgnoringModifiers.lowercaseString;
  for (NSMenuItem *item in menu.itemArray) {
    if (item.submenu) {
      if (NSMenuItem *found = IFMenuItemForKey(item.submenu, event, requireEnabled)) return found;
      continue;
    }
    NSString *equivalent = item.keyEquivalent;
    if (!equivalent.length || (requireEnabled && !item.enabled) || !item.action) continue;
    NSEventModifierFlags flags = item.keyEquivalentModifierMask & mask;
    if (![equivalent isEqualToString:equivalent.lowercaseString]) flags |= NSEventModifierFlagShift;
    if (![equivalent.lowercaseString isEqualToString:key] || flags != (event.modifierFlags & mask)) continue;
    return item;
  }
  return nil;
}

static BOOL IFMenuOwnsKey(NSMenu *menu, NSEvent *event) {
  static NSSet<NSString *> *editing = [NSSet setWithArray:@[
    @"undo:", @"redo:", @"cut:", @"copy:", @"paste:", @"pasteAsPlainText:", @"pasteAsRichText:", @"selectAll:",
    @"delete:"]];
  NSMenuItem *item = IFMenuItemForKey(menu, event, YES);
  return item && ![editing containsObject:NSStringFromSelector(item.action)];
}

// Blink's key tables bind the Option and plain arrow keys, but a Command key only means something to it through the
// editing commands AppKit derived from the key (CEF's windowed view passes these along; off-screen it cannot).
// Line and document movement, and deletion to a line edge, run as selection changes in the focused frame.
static NSString *IFCommandScript(NSString *name) {
  static NSDictionary<NSString *, NSArray<NSString *> *> *table = @{
    @"moveToBeginningOfLine:": @[@"move", @"backward", @"lineboundary"],
    @"moveToLeftEndOfLine:": @[@"move", @"backward", @"lineboundary"],
    @"moveToEndOfLine:": @[@"move", @"forward", @"lineboundary"],
    @"moveToRightEndOfLine:": @[@"move", @"forward", @"lineboundary"],
    @"moveToBeginningOfParagraph:": @[@"move", @"backward", @"paragraphboundary"],
    @"moveToEndOfParagraph:": @[@"move", @"forward", @"paragraphboundary"],
    @"moveToBeginningOfDocument:": @[@"move", @"backward", @"documentboundary"],
    @"moveToEndOfDocument:": @[@"move", @"forward", @"documentboundary"],
    @"moveToBeginningOfLineAndModifySelection:": @[@"extend", @"backward", @"lineboundary"],
    @"moveToLeftEndOfLineAndModifySelection:": @[@"extend", @"backward", @"lineboundary"],
    @"moveToEndOfLineAndModifySelection:": @[@"extend", @"forward", @"lineboundary"],
    @"moveToRightEndOfLineAndModifySelection:": @[@"extend", @"forward", @"lineboundary"],
    @"moveToBeginningOfParagraphAndModifySelection:": @[@"extend", @"backward", @"paragraphboundary"],
    @"moveToEndOfParagraphAndModifySelection:": @[@"extend", @"forward", @"paragraphboundary"],
    @"moveToBeginningOfDocumentAndModifySelection:": @[@"extend", @"backward", @"documentboundary"],
    @"moveToEndOfDocumentAndModifySelection:": @[@"extend", @"forward", @"documentboundary"],
    @"deleteToBeginningOfLine:": @[@"extend", @"backward", @"lineboundary", @"delete"],
    @"deleteToEndOfLine:": @[@"extend", @"forward", @"lineboundary", @"delete"],
    @"deleteToBeginningOfParagraph:": @[@"extend", @"backward", @"paragraphboundary", @"delete"],
    @"deleteToEndOfParagraph:": @[@"extend", @"forward", @"paragraphboundary", @"delete"],
  };
  NSArray<NSString *> *step = table[name];
  if (!step) return nil;
  // A collapsed caret is extended to the boundary first; an existing selection deletes as it is.
  NSString *body = step.count > 3
    ? [NSString stringWithFormat:@"if (s.isCollapsed) s.modify('extend','%@','%@'); document.execCommand('delete');",
                                 step[1], step[2]]
    : [NSString stringWithFormat:@"s.modify('%@','%@','%@');", step[0], step[1], step[2]];
  return [NSString stringWithFormat:@"(() => { const e = document.activeElement, s = getSelection();"
    "if (!s || !e || !(e.isContentEditable || /^(INPUT|TEXTAREA)$/.test(e.tagName))) return; %@ })();", body];
}

// The focused editable's text around the selection and its caret rect, from the focused (possibly cross-origin)
// frame. The frame posts to the main frame, which maps the rect through the iframe and hands it to DevTools.
static NSString *const kIFProbeListener = @R"JS((() => {
  if (window.__imageflowTextProbe) return true;
  const probe = window.__imageflowTextProbe = { results: new Map(), waiters: new Map() };
  addEventListener('message', event => {
    const data = event.data && event.data.__imageflowTextProbe;
    if (!data || typeof data.token !== 'number') return;
    event.stopImmediatePropagation();
    let x = 0, y = 0, sx = 1, sy = 1;
    if (event.source !== window) {
      const frame = [...document.querySelectorAll('iframe')].find(f => f.contentWindow === event.source);
      if (!frame) data.rect = null;
      else {
        const box = frame.getBoundingClientRect(), style = getComputedStyle(frame), px = v => parseFloat(v) || 0;
        sx = frame.offsetWidth ? box.width / frame.offsetWidth : 1;
        sy = frame.offsetHeight ? box.height / frame.offsetHeight : 1;
        x = box.left + (frame.clientLeft + px(style.paddingLeft)) * sx;
        y = box.top + (frame.clientTop + px(style.paddingTop)) * sy;
      }
    }
    if (data.rect) data.rect = [x + data.rect[0] * sx, y + data.rect[1] * sy, data.rect[2] * sx, data.rect[3] * sy];
    const waiter = probe.waiters.get(data.token);
    if (waiter) waiter(data);
    else {
      probe.results.set(data.token, data);
      if (probe.results.size > 8) probe.results.delete(probe.results.keys().next().value);
    }
  }, true);
  return true;
})())JS";

static NSString *const kIFProbeFrame = @R"JS(((token) => {
  const out = { token, before: '', selected: '', after: '', rect: null };
  try {
    const limit = 512, px = v => parseFloat(v) || 0;
    let element = document.activeElement;
    while (element && element.shadowRoot && element.shadowRoot.activeElement) element = element.shadowRoot.activeElement;
    const field = element && (element.tagName === 'TEXTAREA' ||
      (element.tagName === 'INPUT' && typeof element.selectionStart === 'number')) ? element : null;
    if (field) {
      const value = field.value, start = field.selectionStart, end = field.selectionEnd;
      out.before = value.slice(Math.max(0, start - limit), start);
      out.selected = value.slice(start, end);
      out.after = value.slice(end, end + limit);
      // Fields have no caret geometry API; anchor at the text's leading edge.
      const box = field.getBoundingClientRect(), style = getComputedStyle(field);
      const line = Math.min(box.height, px(style.lineHeight) || px(style.fontSize) * 1.25 || box.height);
      const top = field.tagName === 'INPUT' ? box.top + (box.height - line) / 2
        : box.top + px(style.borderTopWidth) + px(style.paddingTop);
      out.rect = [box.left + px(style.borderLeftWidth) + px(style.paddingLeft), top, 0, line];
    } else {
      const selection = getSelection();
      if (selection && selection.rangeCount) {
        const range = selection.getRangeAt(0);
        const node = range.startContainer;
        let root = node.nodeType === 1 ? node : node.parentElement;
        if (root && root.isContentEditable) {
          while (root.parentElement && root.parentElement.isContentEditable) root = root.parentElement;
          const head = document.createRange(), tail = document.createRange();
          head.selectNodeContents(root);
          head.setEnd(range.startContainer, range.startOffset);
          tail.selectNodeContents(root);
          tail.setStart(range.endContainer, range.endOffset);
          out.before = head.toString().slice(-limit);
          out.selected = range.toString();
          out.after = tail.toString().slice(0, limit);
        }
        const rects = [...range.getClientRects()].filter(r => r.height > 0);
        let rect = rects[0];
        if (!rect) {
          // A collapsed caret between blocks or in an empty line has no client rect.
          const host = node.nodeType === 1 ? (node.childNodes[range.startOffset] || node) : node.parentElement;
          const box = host && host.nodeType === 1 ? host.getBoundingClientRect() : null;
          const style = box && getComputedStyle(host);
          if (box) rect = { left: box.left + px(style.paddingLeft), top: box.top + px(style.paddingTop), width: 0,
            height: Math.min(box.height || Infinity, px(style.lineHeight) || px(style.fontSize) * 1.25) };
        }
        if (rect) out.rect = [rect.left, rect.top, range.collapsed ? 0 : rect.width, rect.height];
      }
    }
  } catch (error) {}
  (window.top || window).postMessage({ __imageflowTextProbe: out }, '*');
})(%lu))JS";

static NSString *const kIFProbeWait = @R"JS(new Promise(resolve => {
  const probe = window.__imageflowTextProbe, token = %lu;
  if (!probe) return resolve('null');
  let timer;
  const done = data => { clearTimeout(timer); probe.waiters.delete(token); resolve(JSON.stringify(data)); };
  const ready = probe.results.get(token);
  if (ready) { probe.results.delete(token); return done(ready); }
  timer = setTimeout(() => done(null), 400);
  probe.waiters.set(token, done);
}))JS";

// How much smaller than its own CSS pixels the page shows the frame that has the focus.
static NSString *const kIFFocusedFrameScale = @R"JS((() => {
  const frame = document.activeElement;
  if (!frame || frame.tagName !== 'IFRAME' || !frame.offsetWidth || !frame.offsetHeight) return '[1,1]';
  const box = frame.getBoundingClientRect();
  return JSON.stringify([box.width / frame.offsetWidth, box.height / frame.offsetHeight]);
})())JS";

// The renderer process a frame lives in: CEF's frame identifiers are "<process>-<frame token>".
static NSString *IFFrameProcess(cef_frame_t *frame) {
  cef_string_userfree_t identifier = frame->get_identifier(frame);
  if (!identifier) return nil;
  NSString *text = [NSString stringWithCharacters:(const unichar *)identifier->str length:identifier->length];
  cef_string_userfree_free(identifier);
  const NSRange dash = [text rangeOfString:@"-"];
  return dash.location == NSNotFound ? nil : [text substringToIndex:dash.location];
}

@interface IFSurface (TextInput) <NSTextInputClient>
- (void)textSelectionChanged:(NSString *)text range:(NSRange)range;
- (void)compositionChanged:(NSRange)range bounds:(std::vector<NSRect>)bounds;
@end

@implementation IFSurface (TextInput)

- (IFTextInput *)input {
  if (!self.text) self.text = [IFTextInput new];
  return self.text;
}

- (void)withFocusedFrame:(void (^)(cef_frame_t *))action {
  auto *browser = IFBoxForView(self).browser;
  if (!browser || gCEFStopping) return;
  auto *frame = browser->get_focused_frame(browser);
  if (!frame) frame = browser->get_main_frame(browser);
  if (!frame) return;
  action(frame);
  frame->base.release(&frame->base);
}

// Whether the frame with the focus runs in another process than the page around it, as a frame of another site
// does, or one whose server sends Origin-Agent-Cluster.
- (BOOL)focusedFrameHasOwnProcess {
  auto *browser = IFBoxForView(self).browser;
  if (!browser || gCEFStopping) return NO;
  auto *main = browser->get_main_frame(browser);
  if (!main) return NO;
  NSString *page = IFFrameProcess(main);
  main->base.release(&main->base);
  __block NSString *focused = nil;
  [self withFocusedFrame:^(cef_frame_t *frame) { focused = IFFrameProcess(frame); }];
  return page && focused && ![page isEqualToString:focused];
}

#pragma mark Focus

- (BOOL)becomeFirstResponder {
  IFWithHost(self, ^(cef_browser_host_t *host) { host->set_focus(host, 1); });
  __weak IFSurface *weak = self;
  dispatch_async(dispatch_get_main_queue(), ^{ [weak probeText]; });
  return YES;
}
/// The page has what was composed as text, and the input method begins anew with the next key.
- (void)finishComposing {
  if (!self.input.markedText) return;
  IFWithHost(self, ^(cef_browser_host_t *host) { host->ime_finish_composing_text(host, 0); });
  [self clearMarkedText];
  [self.inputContext discardMarkedText];
}

- (BOOL)resignFirstResponder {
  // Keep what the user composed rather than dropping it with the focus.
  [self finishComposing];
  IFWithHost(self, ^(cef_browser_host_t *host) { host->set_focus(host, 0); });
  return YES;
}

#pragma mark Editing commands (Edit menu)

- (void)willInput {
  void (^input)(void) = IFBoxForView(self).notices.input;
  if (input) input();
}

- (void)cut:(id)sender { [self willInput]; [self withFocusedFrame:^(cef_frame_t *frame) { frame->cut(frame); }]; }
- (void)copy:(id)sender { [self withFocusedFrame:^(cef_frame_t *frame) { frame->copy(frame); }]; }
- (void)paste:(id)sender { [self willInput]; [self withFocusedFrame:^(cef_frame_t *frame) { frame->paste(frame); }]; }
- (void)pasteAsPlainText:(id)sender {
  [self willInput];
  [self withFocusedFrame:^(cef_frame_t *frame) { frame->paste_and_match_style(frame); }];
}
- (void)delete:(id)sender { [self willInput]; [self withFocusedFrame:^(cef_frame_t *frame) { frame->del(frame); }]; }
- (void)selectAll:(id)sender { [self withFocusedFrame:^(cef_frame_t *frame) { frame->select_all(frame); }]; }
- (void)undo:(id)sender { [self willInput]; [self withFocusedFrame:^(cef_frame_t *frame) { frame->undo(frame); }]; }
- (void)redo:(id)sender { [self willInput]; [self withFocusedFrame:^(cef_frame_t *frame) { frame->redo(frame); }]; }

#pragma mark Keys

- (void)sendKey:(cef_key_event_t)key {
  IFWithHost(self, ^(cef_browser_host_t *host) { host->send_key_event(host, &key); });
}

// Command shortcuts reach the page as keys before any menu sees them (as in Chrome). The page may handle
// them; otherwise CEF passes the unhandled key down to the main menu, whose items act on this first responder.
// CEF's own copy of a key belongs to no window; should it come back here, it must not go round to the page again.
- (BOOL)performKeyEquivalent:(NSEvent *)event {
  if (event.type != NSEventTypeKeyDown || self.window.firstResponder != self ||
      event.windowNumber != self.window.windowNumber ||
      !(event.modifierFlags & NSEventModifierFlagCommand) || IFMenuOwnsKey(NSApp.mainMenu, event))
    return [super performKeyEquivalent:event];
  [self keyDown:event];
  return YES;
}

- (void)keyDown:(NSEvent *)event {
  IFTextInput *state = self.input;
  if (state.handlingKeyDown) return;  // An input method re-sending the event to us.
  [self willInput];
  const BOOL command = (event.modifierFlags & NSEventModifierFlagCommand) != 0;
  const BOOL wasMarked = state.markedText != nil;
  state.handlingKeyDown = YES;
  [state.inserted setString:@""];
  state.insertReplacement = state.markReplacement = NSMakeRange(NSNotFound, 0);
  state.markChanged = state.unmarkCalled = state.hasEditCommands = state.hasNonInsertCommands = NO;
  [state.commands removeAllObjects];
  // Command keys are shortcuts, not text, but AppKit still binds some to editing commands (Command-Left).
  [self interpretKeyEvents:@[event]];
  state.handlingKeyDown = NO;
  const BOOL marked = state.markedText != nil;
  NSString *inserted = [state.inserted copy];

  // A key an input method consumed (composing, or committing several characters) is not a key for the page:
  // Backspace or Return inside a composition must not also edit the document.
  const BOOL composing = marked || wasMarked || inserted.length > 1 || state.insertReplacement.location != NSNotFound;
  if (!composing) {
    [self sendKey:IFKeyEvent(event, KEYEVENT_RAWKEYDOWN)];
    if (command) {
      for (NSString *name in state.commands) {
        NSString *script = IFCommandScript(name);
        if (!script) continue;
        [self withFocusedFrame:^(cef_frame_t *frame) {
          IFWithCefString(script, ^(const cef_string_t *code) {
            cef_string_t url{};
            frame->execute_java_script(frame, code, &url, 0);
          });
        }];
      }
    }
    if (inserted.length == 1) {
      cef_key_event_t key = IFKeyEvent(event, KEYEVENT_CHAR);
      key.character = [inserted characterAtIndex:0];
      [self sendKey:key];
    } else if (!command && !inserted.length && event.characters.length) {
      // No insertText: for Control keys or for keys bound to an insert command (Return, Tab). Blink's key press
      // tables expect a char for those, unless the key was bound to some other editing command.
      unichar c = [event.characters characterAtIndex:0];
      BOOL control = (event.modifierFlags & NSEventModifierFlagControl) != 0;
      BOOL function = c >= 0xF700 && c <= 0xF8FF;
      if (!function && ((control && !state.hasNonInsertCommands) ||
                        (state.hasEditCommands && !state.hasNonInsertCommands)))
        [self sendKey:IFKeyEvent(event, KEYEVENT_CHAR)];
    }
    return;
  }
  BOOL committed = NO;
  if (inserted.length) {
    [self commitText:inserted replacement:state.insertReplacement];
    committed = YES;
  }
  if (marked && state.markChanged) {
    [self sendComposition:state.markedText underlines:IFUnderlines(state.markedValue)
              replacement:state.markReplacement];
  } else if (wasMarked && !marked && !committed) {
    IFWithHost(self, ^(cef_browser_host_t *host) {
      if (state.unmarkCalled) host->ime_finish_composing_text(host, 0);
      else host->ime_cancel_composition(host);
    });
    [self probeTextAfterComposition];
  }
}

- (void)keyUp:(NSEvent *)event { [self sendKey:IFKeyEvent(event, KEYEVENT_KEYUP)]; }

- (void)flagsChanged:(NSEvent *)event {
  NSEventModifierFlags flag = 0;
  switch (event.keyCode) {
    case 54: case 55: flag = NSEventModifierFlagCommand; break;
    case 56: case 60: flag = NSEventModifierFlagShift; break;
    case 58: case 61: flag = NSEventModifierFlagOption; break;
    case 59: case 62: flag = NSEventModifierFlagControl; break;
    case 57: flag = NSEventModifierFlagCapsLock; break;
    case 63: flag = NSEventModifierFlagFunction; break;
    default: return;
  }
  [self sendKey:IFKeyEvent(event, (event.modifierFlags & flag) ? KEYEVENT_RAWKEYDOWN : KEYEVENT_KEYUP)];
}

- (void)doCommandBySelector:(SEL)selector {
  // Blink runs its own editing commands from the raw key; only record what the key was bound to.
  IFTextInput *state = self.input;
  if (!state.handlingKeyDown || selector == @selector(noop:)) return;
  state.hasEditCommands = YES;
  [state.commands addObject:NSStringFromSelector(selector)];
  if (![NSStringFromSelector(selector) hasPrefix:@"insert"]) state.hasNonInsertCommands = YES;
}

#pragma mark Composition

- (void)commitText:(NSString *)text replacement:(NSRange)replacement {
  IFWithHost(self, ^(cef_browser_host_t *host) {
    cef_range_t range = IFCefRange(replacement);
    IFWithCefString(text, ^(const cef_string_t *string) { host->ime_commit_text(host, string, &range, 0); });
  });
  [self probeTextAfterComposition];
}

- (void)sendComposition:(NSString *)text underlines:(std::vector<cef_composition_underline_t>)underlines
            replacement:(NSRange)replacement {
  NSRange selected = self.input.markedSelection;
  self.input.markedSent = CACurrentMediaTime();
  IFWithHost(self, ^(cef_browser_host_t *host) {
    cef_range_t replace = IFCefRange(replacement);
    cef_range_t selection = IFCefRange(selected);
    IFWithCefString(text, ^(const cef_string_t *string) {
      host->ime_set_composition(host, string, underlines.size(), underlines.data(), &replace, &selection);
    });
  });
}

- (void)clearMarkedText {
  IFTextInput *state = self.input;
  state.markedText = nil;
  state.markedValue = nil;
  state.composition = NSMakeRange(NSNotFound, 0);
  state.characterBounds = {};
}

- (BOOL)hasMarkedText { return self.input.markedText != nil; }

- (NSRange)markedRange {
  IFTextInput *state = self.input;
  if (!state.markedText) return NSMakeRange(NSNotFound, 0);
  if (state.composition.location != NSNotFound) return state.composition;
  return NSMakeRange(state.markedStart, state.markedText.length);
}

- (NSRange)selectedRange {
  IFTextInput *state = self.input;
  if (state.markedText) {
    NSRange marked = [self markedRange];
    return NSMakeRange(marked.location + std::min(state.markedSelection.location, marked.length),
                       state.markedSelection.length);
  }
  return state.selection;
}

- (NSArray<NSAttributedStringKey> *)validAttributesForMarkedText {
  return @[NSUnderlineStyleAttributeName, NSUnderlineColorAttributeName, NSMarkedClauseSegmentAttributeName];
}

- (void)setMarkedText:(id)value selectedRange:(NSRange)selected replacementRange:(NSRange)replacement {
  [self willInput];
  IFTextInput *state = self.input;
  NSString *string = IFPlainString(value);
  const BOOL begins = !state.markedText;
  if (!string.length) {
    // An emptied composition (Escape, or deleting its last character) cancels it.
    const BOOL had = state.markedText != nil;
    [self clearMarkedText];
    if (state.handlingKeyDown) return;
    if (had) {
      IFWithHost(self, ^(cef_browser_host_t *host) { host->ime_cancel_composition(host); });
      [self probeTextAfterComposition];
    }
    return;
  }
  if (begins) {
    state.markedStart = replacement.location != NSNotFound ? replacement.location : state.selection.location;
    state.composition = NSMakeRange(NSNotFound, 0);
  }
  state.markedText = string;
  state.markedValue = [value copy];
  state.markedSelection = selected.location == NSNotFound ? NSMakeRange(string.length, 0) : selected;
  if (state.handlingKeyDown) {
    state.markChanged = YES;
    state.markReplacement = replacement;
    return;
  }
  [self sendComposition:string underlines:IFUnderlines(value) replacement:replacement];
}

- (void)unmarkText {
  IFTextInput *state = self.input;
  if (!state.markedText) return;
  [self clearMarkedText];
  if (state.handlingKeyDown) {
    state.unmarkCalled = YES;
    return;
  }
  IFWithHost(self, ^(cef_browser_host_t *host) { host->ime_finish_composing_text(host, 0); });
  [self probeTextAfterComposition];
}

- (void)insertText:(id)value {
  [self insertText:value replacementRange:NSMakeRange(NSNotFound, 0)];
}

- (void)insertText:(id)value replacementRange:(NSRange)replacement {
  [self willInput];
  IFTextInput *state = self.input;
  NSString *string = IFPlainString(value);
  [self clearMarkedText];
  if (state.handlingKeyDown) {
    [state.inserted appendString:string];
    if (replacement.location != NSNotFound) state.insertReplacement = replacement;
    return;
  }
  // The Emoji & Symbols palette, dictation, accent menus and services insert outside a key.
  [self commitText:string replacement:replacement];
}

#pragma mark Queries

- (NSAttributedString *)attributedSubstringForProposedRange:(NSRange)range actualRange:(NSRangePointer)actual {
  IFTextInput *state = self.input;
  NSString *source = nil;
  NSUInteger start = 0;
  if (state.markedText) {
    source = IFPlainString(state.markedText);
    start = [self markedRange].location;
  } else if (state.context) {
    source = state.context;
    start = state.contextStart;
  } else if (state.selectedText.length) {
    source = state.selectedText;
    start = state.selection.location;
  }
  if (!source || range.location == NSNotFound) return nil;
  NSRange available = NSIntersectionRange(range, NSMakeRange(start, source.length));
  if (!available.length) {
    // An empty intersection comes back as {0, 0}, not at the requested location; an empty request inside the
    // known text is still answered (with an empty string at that spot), anything else is outside it.
    if (!(range.length == 0 && range.location >= start && range.location <= start + source.length)) return nil;
    available = NSMakeRange(range.location, 0);
  }
  if (actual) *actual = available;
  NSString *text = [source substringWithRange:NSMakeRange(available.location - start, available.length)];
  return [[NSAttributedString alloc] initWithString:text];
}

// Rects in view coordinates for the composition's characters, Chromium's own layout of them.
- (BOOL)compositionRect:(NSRange)range rect:(NSRect *)rect actual:(NSRange *)actual {
  IFTextInput *state = self.input;
  const auto &bounds = state.characterBounds;
  NSRange composition = state.composition;
  if (composition.location == NSNotFound || bounds.empty() || range.location < composition.location ||
      range.location > composition.location + bounds.size())
    return NO;
  NSUInteger index = range.location - composition.location;
  if (index == bounds.size() || !range.length) {
    NSRect at = index < bounds.size() ? bounds[index] : bounds.back();
    *rect = NSMakeRect(index < bounds.size() ? NSMinX(at) : NSMaxX(at), NSMinY(at), 0, NSHeight(at));
    *actual = NSMakeRange(range.location, 0);
    return YES;
  }
  // Only the first line: input methods ask again for the rest.
  NSUInteger end = std::min<NSUInteger>(index + range.length, bounds.size());
  NSRect result = bounds[index];
  NSUInteger i = index + 1;
  for (; i < end && fabs(NSMinY(bounds[i]) - NSMinY(result)) < 1; ++i) result = NSUnionRect(result, bounds[i]);
  *rect = result;
  *actual = NSMakeRange(range.location, i - index);
  return YES;
}

- (NSRect)firstRectForCharacterRange:(NSRange)range actualRange:(NSRangePointer)actual {
  IFTextInput *state = self.input;
  NSRect rect = NSZeroRect;
  NSRange covered = range;
  if (![self compositionRect:range rect:&rect actual:&covered]) {
    if (NSHeight(state.caretRect) > 0) rect = state.caretRect;
    else if (!state.characterBounds.empty()) rect = state.characterBounds.back();
    else rect = self.caret;
    NSRange selection = state.selection;
    if (range.location != selection.location || range.length != selection.length) rect.size.width = 0;
  }
  if (actual) *actual = covered;
  if (!self.window) return NSZeroRect;
  return [self.window convertRectToScreen:[self convertRect:rect toView:nil]];
}

- (NSUInteger)characterIndexForPoint:(NSPoint)point {
  IFTextInput *state = self.input;
  if (!self.window || state.composition.location == NSNotFound) return NSNotFound;
  NSPoint local = [self convertPoint:[self.window convertPointFromScreen:point] fromView:nil];
  const auto &bounds = state.characterBounds;
  for (size_t i = 0; i < bounds.size(); ++i)
    if (NSPointInRect(local, bounds[i])) return state.composition.location + i;
  return NSNotFound;
}

- (NSInteger)windowLevel { return self.window ? self.window.level : NSNormalWindowLevel; }

#pragma mark Chromium callbacks

- (void)textSelectionChanged:(NSString *)text range:(NSRange)range {
  IFTextInput *state = self.input;
  state.selection = range;
  state.selectedText = text ?: @"";
  // Clicking elsewhere ends a composition in Blink without telling the input method. Selections that arrive
  // while a composition update is in flight may still describe the previous composition, so give it time.
  NSRange composition = state.composition;
  NSUInteger end = composition.location + std::max(composition.length, state.markedText.length);
  if (state.markedText && !state.handlingKeyDown && composition.location != NSNotFound &&
      CACurrentMediaTime() - state.markedSent > 0.5 && (range.location < composition.location || NSMaxRange(range) > end)) {
    [self clearMarkedText];
    [self.inputContext discardMarkedText];
  }
  state.generation += 1;
  [self probeText];
}

- (void)compositionChanged:(NSRange)range bounds:(std::vector<NSRect>)bounds {
  IFTextInput *state = self.input;
  if (!state.markedText) return;
  state.composition = range;
  const NSUInteger report = state.boundsReport += 1;
  if (![self focusedFrameHasOwnProcess]) return [self setCompositionBounds:std::move(bounds)];
  // Chromium maps only the origins of the characters into the page when their frame is in another process. Their
  // sizes are still in the frame's own CSS pixels, and the page shows its frames scaled down. Until the page has
  // said by how much, the bounds from before stand.
  __weak IFSurface *weak = self;
  IFCEFEvaluateJavaScript(self, kIFFocusedFrameScale.UTF8String, ^(NSString *result, NSString *) {
    IFSurface *surface = weak;
    if (!surface || !surface.input.markedText || surface.input.boundsReport != report || !result) return;
    NSArray *scale = [NSJSONSerialization JSONObjectWithData:[result dataUsingEncoding:NSUTF8StringEncoding]
                                                     options:0 error:nil];
    if (![scale isKindOfClass:NSArray.class] || scale.count != 2) return;
    std::vector<NSRect> scaled = bounds;
    for (NSRect &rect : scaled) {
      rect.size.width *= [scale[0] doubleValue];
      rect.size.height *= [scale[1] doubleValue];
    }
    [surface setCompositionBounds:std::move(scaled)];
  });
}

- (void)setCompositionBounds:(std::vector<NSRect>)bounds {
  IFTextInput *state = self.input;
  state.characterBounds = std::move(bounds);
  if (!state.characterBounds.empty()) self.caret = state.characterBounds.back();
  [self.inputContext invalidateCharacterCoordinates];
}

#pragma mark Page probe

// Reads text near the selection and the caret rect out of the page whenever the selection changes, so the
// synchronous NSTextInputClient queries (accent menu, emoji palette, dictation, lookups) can be answered.
// Chromium only reports the selected text, and character rects only while composing.
- (void)probeText {
  IFTextInput *state = self.input;
  if (self.window.firstResponder != self || state.markedText || !IFBoxForView(self).browser || gCEFStopping) return;
  if (state.probing) {
    state.probeAgain = YES;
    return;
  }
  state.probing = YES;
  state.probeAgain = NO;
  static NSUInteger tokens = 0;
  const NSUInteger token = ++tokens, generation = state.generation;
  __weak IFSurface *weak = self;
  auto finish = ^{
    IFSurface *surface = weak;
    if (!surface) return;
    surface.input.probing = NO;
    if (surface.input.probeAgain) [surface probeText];
  };
  IFCEFEvaluateJavaScript(self, kIFProbeListener.UTF8String, ^(NSString *, NSString *error) {
    IFSurface *surface = weak;
    if (!surface || error) return finish();
    NSString *script = [NSString stringWithFormat:kIFProbeFrame, (unsigned long)token];
    [surface withFocusedFrame:^(cef_frame_t *frame) {
      IFWithCefString(script, ^(const cef_string_t *code) {
        cef_string_t url{};
        frame->execute_java_script(frame, code, &url, 0);
      });
    }];
    [surface awaitProbe:token generation:generation attempts:25 done:finish];
  });
}

// Text that is committed, kept or dropped need not move the caret to another offset (日本 for にほ), and of a frame in
// another process Chromium then reports nothing. Nor does it say when the text has arrived: the script that reads it goes
// another way and can overtake it. So read at once and twice more; what is read last stands.
- (void)probeTextAfterComposition {
  [self probeText];
  __weak IFSurface *weak = self;
  for (int64_t ms : {50, 200})
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, ms * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [weak probeText]; });
}

// A frame in another process that is busy (a layout that takes seconds) answers late: ask the page again, for about 10 s,
// unless something newer is to be read by then.
- (void)awaitProbe:(NSUInteger)token generation:(NSUInteger)generation attempts:(int)attempts done:(void (^)(void))done {
  __weak IFSurface *weak = self;
  NSString *wait = [NSString stringWithFormat:kIFProbeWait, (unsigned long)token];
  IFCEFEvaluateJavaScript(self, wait.UTF8String, ^(NSString *result, NSString *error) {
    IFSurface *surface = weak;
    const BOOL late = !error && (!result || [result isEqualToString:@"null"]);
    if (surface && late && attempts > 1 && !surface.input.probeAgain && surface.input.generation == generation)
      return [surface awaitProbe:token generation:generation attempts:attempts - 1 done:done];
    if (surface && result && surface.input.generation == generation) [surface applyProbe:result];
    done();
  });
}

- (void)applyProbe:(NSString *)json {
  IFTextInput *state = self.input;
  id data = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
  if (![data isKindOfClass:NSDictionary.class]) return;
  NSArray *rect = data[@"rect"];
  if ([rect isKindOfClass:NSArray.class] && rect.count == 4)
    state.caretRect = NSMakeRect([rect[0] doubleValue], [rect[1] doubleValue], [rect[2] doubleValue], [rect[3] doubleValue]);
  NSString *before = data[@"before"], *selected = data[@"selected"], *after = data[@"after"];
  if (![before isKindOfClass:NSString.class] || ![selected isKindOfClass:NSString.class] ||
      ![after isKindOfClass:NSString.class])
    return;
  // Anchor the page's text at Chromium's offsets, and only when both agree on what is selected.
  NSRange selection = state.selection;
  if (![selected isEqualToString:state.selectedText] || selection.location == NSNotFound) {
    state.context = nil;
    return;
  }
  if (before.length > selection.location) before = [before substringFromIndex:before.length - selection.location];
  state.context = [@[before, selected, after] componentsJoinedByString:@""];
  state.contextStart = selection.location - before.length;
  [self.inputContext invalidateCharacterCoordinates];
}

@end

// Render handler callbacks, on the main (CEF UI) thread.
static void IFSurfaceSelectionChanged(IFSurface *surface, const cef_string_t *text, const cef_range_t *range) {
  if (!range) return;
  NSString *selected = text && text->length ?
      [NSString stringWithCharacters:(const unichar *)text->str length:text->length] : @"";
  uint32_t from = std::min(range->from, range->to), to = std::max(range->from, range->to);
  if (from == UINT32_MAX) return;
  [surface textSelectionChanged:selected range:NSMakeRange(from, to - from)];
}

static void IFSurfaceCompositionChanged(IFSurface *surface, const cef_range_t *range, size_t count,
                                        const cef_rect_t *bounds) {
  if (!range || range->from == UINT32_MAX) return;
  std::vector<NSRect> rects;
  const bool ownProcess = [surface focusedFrameHasOwnProcess];
  for (size_t i = 0; i < count; ++i) {
    NSRect rect = IFLayoutRect(surface, NSMakeRect(bounds[i].x, bounds[i].y, bounds[i].width, bounds[i].height));
    // The sizes in a frame of another process are the frame's own, see -compositionChanged:bounds:.
    if (ownProcess) rect.size = NSMakeSize(bounds[i].width, bounds[i].height);
    rects.push_back(rect);
  }
  uint32_t from = std::min(range->from, range->to), to = std::max(range->from, range->to);
  [surface compositionChanged:NSMakeRange(from, to - from) bounds:std::move(rects)];
}
