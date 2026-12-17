#include "include/capi/cef_app_capi.h"
#include "include/cef_api_hash.h"

int main(int argc, char **argv) {
    @autoreleasepool {
        cef_api_hash(CEF_API_VERSION, 0);
        cef_main_args_t args = {argc, argv};
        return cef_execute_process(&args, nullptr, nullptr);
    }
}
