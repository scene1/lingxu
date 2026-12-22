#include "MenuImage.h"
CFArrayRef describePins(const CGWindowID *numbers, size_t count) {
    CFMutableArrayRef ids = CFArrayCreateMutable(NULL, count, NULL);
    for (size_t i = 0; i < count; ++i)
        CFArrayAppendValue(ids, (const void *)(uintptr_t)numbers[i]);
    CFArrayRef result = CGWindowListCreateDescriptionFromArray(ids);
    CFRelease(ids);
    return result;
}
CGImageRef menuImage(CGWindowID id) {
    // CoreGraphics expects raw window IDs, not CFNumber objects.
    const void *value = (const void *)(uintptr_t)id;
    CFArrayRef ids = CFArrayCreate(NULL, &value, 1, NULL);
    CGImageRef image = CGWindowListCreateImageFromArray(CGRectNull,ids,
        kCGWindowImageBoundsIgnoreFraming | kCGWindowImageBestResolution);
    CFRelease(ids);
    return image;
}
#import <Foundation/Foundation.h>
#include <dlfcn.h>
@protocol NightClient
- (BOOL)getBlueLightStatus:(void *)data;
- (BOOL)setEnabled:(BOOL)value;
@end
int nightMode(int desired) {
    static id<NightClient> client;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness",RTLD_LAZY);
        client = [NSClassFromString(@"CBBlueLightClient") new];
    });
    if (![(id)client respondsToSelector:@selector(getBlueLightStatus:)]) return -1;
    if (desired >= 0 && [(id)client respondsToSelector:@selector(setEnabled:)]) [client setEnabled:desired!=0];
    uint64_t buf[128]={0};
    if (![client getBlueLightStatus:buf]) return -1;
    return ((unsigned char*)buf)[1]!=0;
}
int radioPower(int desired) {
    void *lib = dlopen("/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth",RTLD_LAZY);
    if (!lib) return -1;
    int (*readPower)(void)=dlsym(lib,"IOBluetoothPreferenceGetControllerPowerState");
    void (*writePower)(int)=dlsym(lib,"IOBluetoothPreferenceSetControllerPowerState");
    if (desired>=0 && writePower && readPower) writePower(desired);
    int result=readPower ? readPower() : -1;
    dlclose(lib);
    return result;
}
