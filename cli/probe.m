#import <Foundation/Foundation.h>
#import <CoreAudio/CoreAudio.h>

static NSString *Str(AudioObjectID d, AudioObjectPropertySelector s) {
    AudioObjectPropertyAddress a = { s, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    CFStringRef v = NULL; UInt32 sz = sizeof(v);
    if (AudioObjectGetPropertyData(d, &a, 0, NULL, &sz, &v) != noErr || !v) return @"?";
    return (__bridge_transfer NSString *)v;
}

static UInt32 U32(AudioObjectID d, AudioObjectPropertySelector s) {
    AudioObjectPropertyAddress a = { s, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    UInt32 v = 0, sz = sizeof(v);
    AudioObjectGetPropertyData(d, &a, 0, NULL, &sz, &v);
    return v;
}

static NSString *FourCC(UInt32 v) {
    char c[5] = { (v >> 24) & 255, (v >> 16) & 255, (v >> 8) & 255, v & 255, 0 };
    return @(c);
}

static void ProbeControls(AudioObjectID dev, AudioObjectPropertyScope scope, NSString *scopeName) {
    AudioObjectPropertyAddress a = { kAudioObjectPropertyControlList, scope, kAudioObjectPropertyElementMain };
    UInt32 sz = 0;
    OSStatus st = AudioObjectGetPropertyDataSize(dev, &a, 0, NULL, &sz);
    if (st != noErr || sz == 0) {
        printf("      [%s] 无 control 列表 (st=%d size=%u)\n", scopeName.UTF8String, (int)st, (unsigned)sz);
        return;
    }
    UInt32 n = sz / (UInt32)sizeof(AudioObjectID);
    AudioObjectID *ids = calloc(n, sizeof(AudioObjectID));
    st = AudioObjectGetPropertyData(dev, &a, 0, NULL, &sz, ids);
    if (st != noErr) { printf("      [%s] 读取 control 列表失败 st=%d\n", scopeName.UTF8String, (int)st); free(ids); return; }
    printf("      [%s] control 数量: %u\n", scopeName.UTF8String, (unsigned)n);
    for (UInt32 i = 0; i < n; i++) {
        AudioObjectID c = ids[i];
        UInt32 cls = U32(c, kAudioObjectPropertyClass);
        UInt32 cscope = U32(c, kAudioControlPropertyScope);
        UInt32 celm = U32(c, kAudioControlPropertyElement);
        printf("        #%u id=%u class=%s scope=%s element=%u",
               (unsigned)i, (unsigned)c, FourCC(cls).UTF8String, FourCC(cscope).UTF8String, (unsigned)celm);

        if (cls == kAudioStereoPanControlClassID) {
            AudioObjectPropertyAddress pa = { kAudioStereoPanControlPropertyValue, scope, celm };
            Float32 val = -99; UInt32 psz = sizeof(val);
            OSStatus r = AudioObjectGetPropertyData(c, &pa, 0, NULL, &psz, &val);
            printf(" | PAN read st=%d value=%.3f", (int)r, val);
            if (r == noErr) {
                Float32 test = 0.0f;
                OSStatus w = AudioObjectSetPropertyData(c, &pa, 0, NULL, sizeof(test), &test);
                printf(" write(0.0) st=%d", (int)w);
                if (w == noErr) AudioObjectSetPropertyData(c, &pa, 0, NULL, sizeof(val), &val);
            }
        }
        if (cls == kAudioVolumeControlClassID) {
            AudioObjectPropertyAddress pa = { kAudioLevelControlPropertyScalarValue, scope, celm };
            Float32 val = -99; UInt32 psz = sizeof(val);
            OSStatus r = AudioObjectGetPropertyData(c, &pa, 0, NULL, &psz, &val);
            printf(" | VOLUME read st=%d value=%.3f", (int)r, val);
            if (r == noErr) {
                Float32 test = val > 0.5f ? val - 0.01f : val + 0.01f;
                OSStatus w = AudioObjectSetPropertyData(c, &pa, 0, NULL, sizeof(test), &test);
                printf(" write(%.3f) st=%d", test, (int)w);
                if (w == noErr) AudioObjectSetPropertyData(c, &pa, 0, NULL, sizeof(val), &val);
            }
        }
        printf("\n");
    }
    free(ids);
}

int main(void) {
    @autoreleasepool {
        AudioObjectPropertyAddress da = { kAudioHardwarePropertyDefaultOutputDevice,
                                          kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
        AudioObjectID def = kAudioObjectUnknown; UInt32 sz = sizeof(def);
        AudioObjectGetPropertyData(kAudioObjectSystemObject, &da, 0, NULL, &sz, &def);

        AudioObjectPropertyAddress a = { kAudioHardwarePropertyDevices,
                                          kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
        sz = 0; AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &a, 0, NULL, &sz);
        UInt32 n = sz / (UInt32)sizeof(AudioObjectID);
        AudioObjectID *ids = calloc(n, sizeof(AudioObjectID));
        AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &sz, ids);

        printf("=== 输出设备控制能力探测 (默认输出 id=%u) ===\n", (unsigned)def);
        for (UInt32 i = 0; i < n; i++) {
            AudioObjectID d = ids[i];
            UInt32 transport = U32(d, kAudioDevicePropertyTransportType);
            printf("  [%s] id=%u name=%s uid=%s transport=%s\n",
                   d == def ? "*" : " ", (unsigned)d, Str(d, kAudioObjectPropertyName).UTF8String,
                   Str(d, kAudioDevicePropertyDeviceUID).UTF8String, FourCC(transport).UTF8String);
            ProbeControls(d, kAudioObjectPropertyScopeOutput, @"output");
        }
        free(ids);
        return 0;
    }
}
