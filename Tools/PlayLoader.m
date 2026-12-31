// Standalone PlayTools entry point. Only the launched Catalyst process gets
// the iOS hardware identifier. Never change CPU, kernel or display properties.
#import <PlayTools/PlayTools-Swift.h>
#include <errno.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>
#include <sys/utsname.h>

// These APIs can run before Foundation starts and from arbitrary threads.
// Publish the launch snapshot once, and leave early/unconfigured calls native.
static char device[sizeof(((struct utsname *)0)->machine)];
static _Atomic size_t deviceSize;

static int readMachine(void *output, size_t *length, size_t size) {
    if (!output) {
        *length = size;
        return 0;
    }
    if (*length < size) {
        memcpy(output, device, *length);
        errno = ENOMEM;
        return -1;
    }
    memcpy(output, device, size);
    *length = size;
    return 0;
}

static int deviceSysctl(int *name, u_int count, void *out, size_t *length, void *input, size_t inputSize) {
    size_t size = atomic_load(&deviceSize);
    if (size && !input && !inputSize && length && count == 2 && name &&
        name[0] == CTL_HW && name[1] == HW_MACHINE) {
        return readMachine(out, length, size);
    }
    return sysctl(name, count, out, length, input, inputSize);
}

static int deviceSysctlByName(const char *name, void *out, size_t *length, void *input, size_t inputSize) {
    size_t size = atomic_load(&deviceSize);
    if (size && !input && !inputSize && length && name && strcmp(name, "hw.machine") == 0) {
        return readMachine(out, length, size);
    }
    return sysctlbyname(name, out, length, input, inputSize);
}

static int deviceUname(struct utsname *value) {
    int result = uname(value);
    size_t size = atomic_load(&deviceSize);
    if (result == 0 && size) memcpy(value->machine, device, sizeof(value->machine));
    return result;
}

// Standard dyld interpose tuples in the linked framework. Calls originating
// here still resolve to libc, including all unrelated queries and writes.
__attribute__((used, section("__DATA,__interpose")))
static const struct { const void *replacement; const void *original; } machineQueries[] = {
    { (const void *)deviceSysctl, (const void *)sysctl },
    { (const void *)deviceSysctlByName, (const void *)sysctlbyname },
    { (const void *)deviceUname, (const void *)uname }
};

static void __attribute__((constructor)) initialize(void) {
    const char *model = getenv("MHY_IOS_DEVICE_MODEL");
    if (model && *model) {
        size_t size = strnlen(model, sizeof(device));
        if (size < sizeof(device)) {
            memcpy(device, model, size + 1);
            atomic_store(&deviceSize, size + 1);
        }
    }
    [PlayCover launch];
}
