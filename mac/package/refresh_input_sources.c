// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Rebuilds the input source cache of whoever runs it (as root: the system-wide cache that the "+"
// list of System Settings reads). uninstall.sh needs it AFTER the app is deleted, when there is no
// app left whose --register could do this. It is the same call as the one in the input method's
// --register (TISRegisterInputSource), pointed at the folder of input methods.
//
// On the tested macOS (27.0.1) the call ignores its argument and returns 0 whatever happens, so
// the caller reads the cache itself to see whether it worked. uninstall.sh compiles this into a
// scratch folder and runs it; nothing here is installed.

#include <Carbon/Carbon.h>
#include <stdio.h>
#include <string.h>

int main(int argc, char **argv) {
    const char *folder = argc > 1 ? argv[1] : "/Library/Input Methods";
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(
        kCFAllocatorDefault, (const UInt8 *)folder, (CFIndex)strlen(folder), true);
    if (url == NULL) {
        fprintf(stderr, "refresh_input_sources: bad path\n");
        return 2;
    }
    OSStatus status = TISRegisterInputSource(url);
    CFRelease(url);
    printf("TISRegisterInputSource status=%d\n", (int)status);
    return status == noErr ? 0 : 1;
}
