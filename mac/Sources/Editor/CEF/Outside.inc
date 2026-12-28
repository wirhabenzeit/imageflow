// What Chromium sends of its own accord: nothing. Included at the end of Bridge.mm, after HiddenPage.inc, whose helpers it uses.
//
// No page asks for these requests, so no request handler hears of them (Guard.inc, HiddenPage.inc). Two things stop them:
// - What is known to ask is switched off, below. Names Chromium does not know do nothing, so with a new version of CEF look at its net log (`--log-net-log=FILE`), as
//   checks/template-trust.mjs does. A new one of them fails that check, and gets nowhere all the same.
// - What Chromium asks for itself goes to a proxy that is not there, whatever it is. An editor and a hidden page have contexts of their own, which begin with the same proxy
//   and then open it to the sites of their book (EditorContext.inc, HiddenPage.inc). If the proxy cannot be set, there are no pages.

namespace {

/// Added to the features that a launch argument switches off.
const char *const kIFFeaturesOff[] = {
  "AutofillServerCommunication",                // asks a server what the fields of a form are for, with hashes of their names and labels
  "AimEnabled", "AimServerEligibilityEnabled",  // asks www.google.com, for each context, whether the search has its AI mode
  "NetworkTimeServiceQuerying",                 // asks clients2.google.com for the time
  "OptimizationHints",
  "MediaRouter",                                // looks for Chromecasts in the local network
  // Not a request, but as unasked for: with it Chromium starts its two notification services on every launch, only so that macOS asks the user to allow the
  // notifications of the app and of "ImageFlow Helper (Alerts)" (NotificationDispatcherMojo). The app shows none, and the silent pushes of CloudKit need no permission.
  "SystemNotifications",
};
const char *const kIFSwitches[] = {
  "disable-component-update",  // else Chromium fetches parts of itself from update.googleapis.com
  "disable-background-networking", "disable-sync", "disable-domain-reliability", "no-pings",
  // Chromium keeps nothing here that a key would protect: its folder is a temporary one. Else it may ask the user for "Chromium Safe Storage" in the Keychain.
  "use-mock-keychain",
};

void IFSwitchOff(cef_command_line_t *line) {
  cef_string_t name{}, value{};
  for (const char *one : kIFSwitches) {
    IFSetCefString(&name, one);
    line->append_switch(line, &name);
  }
  IFSetCefString(&name, "disable-features");
  NSMutableArray<NSString *> *features = [NSMutableArray array];
  if (line->has_switch(line, &name)) [features addObject:IFHPTake(line->get_switch_value(line, &name))];
  for (const char *one : kIFFeaturesOff) [features addObject:@(one)];
  IFSetCefString(&value, [features componentsJoinedByString:@","].UTF8String);
  line->append_switch_with_value(line, &name, &value);
  cef_string_clear(&name);
  cef_string_clear(&value);
}

cef_value_t *IFParsedValue(id value) {
  NSData *json = [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingFragmentsAllowed error:nil];
  return cef_parse_json_buffer(json.bytes, json.length, JSON_PARSER_RFC);
}

/// What every context begins with.
void IFSetDefaults(cef_preferences_type_t type, cef_preference_registrar_t *registrar) {
  NSDictionary<NSString *, id> *defaults = type == CEF_PREFERENCES_TYPE_GLOBAL ? @{
    // Names are looked up as the Mac does it. Chromium would else try out a server of its own choice for them, past any proxy.
    @"dns_over_https.mode": @"off",
  } : @{
    @"autofill.profile_enabled": @NO,
    @"autofill.credit_card_enabled": @NO,
    @"credentials_enable_service": @NO,
    // The app decides which sites are reached, and Google is not told of them.
    @"safebrowsing.enabled": @NO,
    @"search.suggest_enabled": @NO,
    @"alternate_error_pages.enabled": @NO,
  };
  for (NSString *name in defaults) {
    cef_string_t key{}, error{};
    IFSetCefString(&key, name.UTF8String);
    cef_value_t *value = IFParsedValue(defaults[name]);
    if (!value || !registrar->set_default_preference(registrar, &key, value, &error)) {
      fprintf(stderr, "ImageFlow: Chromium has no preference %s\n", name.UTF8String);
    }
    cef_string_clear(&key);
    cef_string_clear(&error);
  }
}

NSDictionary *IFNowhere() {
  return @{@"mode": @"fixed_servers", @"server": @"127.0.0.1:9", @"bypass_list": @"<-loopback>"};
}

/// Chromium asks for the first things before `IFCloseOutside`: `folder`, which is new and its own, has the proxy in the settings it reads as it starts.
bool IFSeedProxy(NSString *folder) {
  NSData *settings = [NSJSONSerialization dataWithJSONObject:@{@"proxy": IFNowhere()} options:0 error:nil];
  NSString *profile = [folder stringByAppendingPathComponent:@"Default"];
  return [settings writeToFile:[folder stringByAppendingPathComponent:@"Local State"] atomically:YES] &&
         [NSFileManager.defaultManager createDirectoryAtPath:profile withIntermediateDirectories:YES attributes:nil error:nil] &&
         [settings writeToFile:[profile stringByAppendingPathComponent:@"Preferences"] atomically:YES];
}

/// Before there is a context of a page.
void IFCloseOutside() {
  NSDictionary *nowhere = IFNowhere();
  // The browser process's own, which its updates, field trials and clock use.
  IFHPRef<cef_preference_manager_t> process(cef_preference_manager_get_global());
  cef_string_t key{}, error{};
  IFSetCefString(&key, "proxy");
  cef_value_t *value = IFParsedValue(nowhere);
  const bool closed = process.object && value && process.object->set_preference(process.object, &key, value, &error);
  cef_string_clear(&key);
  cef_string_clear(&error);
  // The default context, which no page uses, and which those of the pages begin as copies of.
  IFHPRef<cef_request_context_t> context(cef_request_context_get_global_context());
  gOutsideClosed = context.object && IFHPPrefer(context.object, @"proxy", nowhere) && closed;
  gOutsideFailed = !gOutsideClosed;
  if (!gOutsideClosed) fprintf(stderr, "ImageFlow: Chromium's own requests could not be stopped, so it shows no pages\n");
}

void IFKeepInside(cef_app_t *app, cef_browser_process_handler_t *browser) {
  app->on_before_command_line_processing = [](cef_app_t *, const cef_string_t *process, cef_command_line_t *line) {
    // The browser process, which hands its features on to the others.
    if (!process || !process->length) IFSwitchOff(line);
    line->base.release(&line->base);
  };
  browser->on_register_custom_preferences = [](cef_browser_process_handler_t *, cef_preferences_type_t type, cef_preference_registrar_t *registrar) {
    IFSetDefaults(type, registrar);
  };
  browser->on_context_initialized = [](cef_browser_process_handler_t *) { IFCloseOutside(); };
}

}  // namespace
