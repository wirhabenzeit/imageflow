#include <dlfcn.h>
#include <libgen.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <string.h>
#include <string>

#include "include/capi/cef_app_capi.h"
#include "include/cef_api_hash.h"

namespace {

// Chromium runs this program for its sub-processes and, with the sandbox on (Bridge.mm), passes --seatbelt-client
// to those it sandboxes. Such a process has to enter the sandbox itself before CEF runs, as CefScopedSandboxContext
// does in the C++ wrapper. Returns false when the process must not run.
bool EnterSandbox(int argc, char **argv) {
    bool requested = false, renderer = false;
    for (int i = 1; i < argc; i++) {
        if (strncmp(argv[i], "--seatbelt-client=", 18) == 0) requested = true;
        if (strcmp(argv[i], "--type=renderer") == 0) renderer = true;
    }
    if (!requested) {
        // Renderers run the book's template code: without a sandbox to enter (--no-sandbox), there is no renderer.
        if (renderer) fprintf(stderr, "ImageFlow Helper: refusing to run a renderer without Chromium's sandbox\n");
        return !renderer;
    }
    uint32_t size = 0;
    _NSGetExecutablePath(nullptr, &size);
    std::string path(size, '\0');
    if (_NSGetExecutablePath(path.data(), &size) != 0) return false;
    // From Frameworks/<Helper>.app/Contents/MacOS to the framework beside the helper apps.
    const std::string library = std::string(dirname(path.data())) +
        "/../../../Chromium Embedded Framework.framework/Libraries/libcef_sandbox.dylib";
    void *handle = dlopen(library.c_str(), RTLD_LAZY | RTLD_LOCAL | RTLD_FIRST);
    if (!handle) {
        fprintf(stderr, "ImageFlow Helper: cannot load the sandbox library: %s\n", dlerror());
        return false;
    }
    auto initialize = reinterpret_cast<void *(*)(int, char **)>(dlsym(handle, "cef_sandbox_initialize"));
    // The context lasts until the process ends, which is also when the system releases it.
    if (initialize && initialize(argc, argv)) return true;
    fprintf(stderr, "ImageFlow Helper: cannot enter Chromium's sandbox\n");
    return false;
}

}  // namespace

int main(int argc, char **argv) {
    @autoreleasepool {
        if (!EnterSandbox(argc, argv)) return 1;
        cef_api_hash(CEF_API_VERSION, 0);
        cef_main_args_t args = {argc, argv};
        return cef_execute_process(&args, nullptr, nullptr);
    }
}
