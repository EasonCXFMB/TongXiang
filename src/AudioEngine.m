#import "AudioEngine.h"
#import <CoreAudio/CoreAudio.h>
#import <CoreAudio/CATapDescription.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreFoundation/CoreFoundation.h>
#import <stdatomic.h>
#import <math.h>
#import <unistd.h>

NSString * const TXAudioEngineErrorDomain = @"TXAudioEngineErrorDomain";

static NSString * const kAggregateUID  = @"com.tongxiang.tap.aggregate";
static NSString * const kAggregateName = @"同响 · 系统音频旁路";

// 听音位固定在布局图下方中央（归一化坐标）
static double const kListenerX = 0.0;
static double const kListenerY = -0.85;

@interface TXAudioEngine ()
- (void)defaultOutputDidChange;
@end

#pragma mark - 环形缓冲（realtime 安全，无锁、无分配）

typedef struct {
    Float32 *samples;              // 交错立体声，长度 capacity * 2
    UInt64 capacity;               // 帧数，2 的幂
    UInt64 mask;
    UInt64 writeFrame;
    _Atomic UInt32 delayFrames;
    _Atomic UInt64 callbacks;
    _Atomic UInt64 nonZero;
    // 2x2 声道矩阵：outL = m0*L + m1*R；outR = m2*L + m3*R
    _Atomic Float32 m0, m1, m2, m3;
} TXRing;

static inline void TXRingWrite(TXRing *r, UInt64 frame, Float32 L, Float32 R) {
    UInt64 i = (frame & r->mask) * 2;
    r->samples[i] = L;
    r->samples[i + 1] = R;
}

static inline void TXRingRead(TXRing *r, UInt64 frame, Float32 *L, Float32 *R) {
    UInt64 i = (frame & r->mask) * 2;
    *L = r->samples[i];
    *R = r->samples[i + 1];
}

static inline void TXReadStereo(const AudioBufferList *list, UInt32 f, Float32 *L, Float32 *R) {
    *L = 0; *R = 0;
    if (!list || list->mNumberBuffers == 0) return;
    if (list->mNumberBuffers >= 2) {
        if (list->mBuffers[0].mData) *L = ((const Float32 *)list->mBuffers[0].mData)[f];
        if (list->mBuffers[1].mData) *R = ((const Float32 *)list->mBuffers[1].mData)[f];
    } else {
        UInt32 ch = list->mBuffers[0].mNumberChannels;
        const Float32 *p = (const Float32 *)list->mBuffers[0].mData;
        if (!p) return;
        if (ch >= 2) { *L = p[f * 2]; *R = p[f * 2 + 1]; }
        else { *L = *R = p[f]; }
    }
}

static inline void TXWriteStereo(AudioBufferList *list, UInt32 f, Float32 L, Float32 R) {
    if (!list || list->mNumberBuffers == 0) return;
    if (list->mNumberBuffers >= 2) {
        if (list->mBuffers[0].mData) ((Float32 *)list->mBuffers[0].mData)[f] = L;
        if (list->mBuffers[1].mData) ((Float32 *)list->mBuffers[1].mData)[f] = R;
    } else {
        UInt32 ch = list->mBuffers[0].mNumberChannels;
        Float32 *p = (Float32 *)list->mBuffers[0].mData;
        if (!p) return;
        if (ch >= 2) { p[f * 2] = L; p[f * 2 + 1] = R; }
        else p[f] = (L + R) * 0.5f;
    }
}

#pragma mark - Core Audio helpers

static NSString *TXStringProperty(AudioObjectID dev, AudioObjectPropertySelector sel) {
    AudioObjectPropertyAddress addr = { sel, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    CFStringRef value = NULL;
    UInt32 size = sizeof(value);
    if (AudioObjectGetPropertyData(dev, &addr, 0, NULL, &size, &value) != noErr || value == NULL) return nil;
    return (__bridge_transfer NSString *)value;
}

static UInt32 TXUInt32Property(AudioObjectID dev, AudioObjectPropertySelector sel) {
    AudioObjectPropertyAddress addr = { sel, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    UInt32 value = 0;
    UInt32 size = sizeof(value);
    if (AudioObjectGetPropertyData(dev, &addr, 0, NULL, &size, &value) != noErr) return 0;
    return value;
}

static UInt32 TXLatencyFrames(AudioObjectID dev) {
    AudioObjectPropertyAddress addr = { kAudioDevicePropertyLatency,
                                        kAudioDevicePropertyScopeOutput,
                                        kAudioObjectPropertyElementMain };
    UInt32 value = 0;
    UInt32 size = sizeof(value);
    if (AudioObjectGetPropertyData(dev, &addr, 0, NULL, &size, &value) != noErr) return 0;
    return value;
}

static BOOL TXHasOutputChannels(AudioObjectID dev) {
    AudioObjectPropertyAddress addr = { kAudioDevicePropertyStreamConfiguration,
                                        kAudioDevicePropertyScopeOutput,
                                        kAudioObjectPropertyElementMain };
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(dev, &addr, 0, NULL, &size) != noErr || size == 0) return NO;
    AudioBufferList *list = (AudioBufferList *)calloc(1, size);
    if (!list) return NO;
    OSStatus st = AudioObjectGetPropertyData(dev, &addr, 0, NULL, &size, list);
    BOOL has = NO;
    if (st == noErr) {
        for (UInt32 i = 0; i < list->mNumberBuffers; i++)
            if (list->mBuffers[i].mNumberChannels > 0) { has = YES; break; }
    }
    free(list);
    return has;
}

static AudioObjectID TXDefaultOutputDevice(void) {
    AudioObjectPropertyAddress addr = { kAudioHardwarePropertyDefaultOutputDevice,
                                        kAudioObjectPropertyScopeGlobal,
                                        kAudioObjectPropertyElementMain };
    AudioObjectID dev = kAudioObjectUnknown;
    UInt32 size = sizeof(dev);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &addr, 0, NULL, &size, &dev) != noErr)
        return kAudioObjectUnknown;
    return dev;
}

// 把自己从 tap 里排除，避免本地回放被再次采集形成啸叫
static AudioObjectID TXOwnProcessObject(void) {
    AudioObjectPropertyAddress addr = { kAudioHardwarePropertyTranslatePIDToProcessObject,
                                        kAudioObjectPropertyScopeGlobal,
                                        kAudioObjectPropertyElementMain };
    pid_t pid = getpid();
    AudioObjectID obj = kAudioObjectUnknown;
    UInt32 size = sizeof(obj);
    AudioObjectGetPropertyData(kAudioObjectSystemObject, &addr, (UInt32)sizeof(pid), &pid, &size, &obj);
    return obj;
}

static TXAudioDevice *TXBuiltInOutput(void) {
    AudioObjectPropertyAddress addr = { kAudioHardwarePropertyDevices,
                                        kAudioObjectPropertyScopeGlobal,
                                        kAudioObjectPropertyElementMain };
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &addr, 0, NULL, &size) != noErr || size == 0) return nil;
    UInt32 count = size / (UInt32)sizeof(AudioObjectID);
    AudioObjectID *ids = (AudioObjectID *)calloc(count, sizeof(AudioObjectID));
    if (!ids) return nil;
    TXAudioDevice *found = nil;
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &addr, 0, NULL, &size, ids) == noErr) {
        for (UInt32 i = 0; i < count; i++) {
            if (!TXHasOutputChannels(ids[i])) continue;
            NSString *uid = TXStringProperty(ids[i], kAudioDevicePropertyDeviceUID);
            UInt32 transport = TXUInt32Property(ids[i], kAudioDevicePropertyTransportType);
            BOOL builtIn = (transport == kAudioDeviceTransportTypeBuiltIn) ||
                           [uid rangeOfString:@"BuiltInSpeaker" options:NSCaseInsensitiveSearch].location != NSNotFound;
            if (builtIn) {
                found = [TXAudioDevice new];
                found.uid = uid;
                found.name = TXStringProperty(ids[i], kAudioObjectPropertyName) ?: @"MacBook 扬声器";
                found.deviceID = ids[i];
                found.isBuiltIn = YES;
                break;
            }
        }
    }
    free(ids);
    return found;
}

// 找出设备的音量控制（实测 AirPlay 设备暴露 vlme 且可写；StereoPan 只有内置扬声器有）
static AudioObjectID TXFindVolumeControl(AudioObjectID dev,
                                         AudioObjectPropertyScope *outScope,
                                         UInt32 *outElement) {
    AudioObjectPropertyAddress addr = { kAudioObjectPropertyControlList,
                                        kAudioObjectPropertyScopeOutput,
                                        kAudioObjectPropertyElementMain };
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(dev, &addr, 0, NULL, &size) != noErr || size == 0)
        return kAudioObjectUnknown;
    UInt32 count = size / (UInt32)sizeof(AudioObjectID);
    AudioObjectID *ids = (AudioObjectID *)calloc(count, sizeof(AudioObjectID));
    if (!ids) return kAudioObjectUnknown;
    AudioObjectID found = kAudioObjectUnknown;
    if (AudioObjectGetPropertyData(dev, &addr, 0, NULL, &size, ids) == noErr) {
        for (UInt32 i = 0; i < count; i++) {
            AudioObjectPropertyAddress clsAddr = { kAudioObjectPropertyClass,
                                                   kAudioObjectPropertyScopeGlobal,
                                                   kAudioObjectPropertyElementMain };
            UInt32 cls = 0; UInt32 s = sizeof(cls);
            if (AudioObjectGetPropertyData(ids[i], &clsAddr, 0, NULL, &s, &cls) != noErr ||
                cls != kAudioVolumeControlClassID) continue;
            AudioObjectPropertyAddress scAddr = { kAudioControlPropertyScope,
                                                  kAudioObjectPropertyScopeGlobal,
                                                  kAudioObjectPropertyElementMain };
            UInt32 cscope = kAudioObjectPropertyScopeOutput, celm = kAudioObjectPropertyElementMain;
            s = sizeof(cscope);
            AudioObjectGetPropertyData(ids[i], &scAddr, 0, NULL, &s, &cscope);
            s = sizeof(celm);
            AudioObjectPropertyAddress elAddr = { kAudioControlPropertyElement,
                                                  kAudioObjectPropertyScopeGlobal,
                                                  kAudioObjectPropertyElementMain };
            AudioObjectGetPropertyData(ids[i], &elAddr, 0, NULL, &s, &celm);
            found = ids[i];
            if (outScope) *outScope = cscope;
            if (outElement) *outElement = celm;
            break;
        }
    }
    free(ids);
    return found;
}

static AudioObjectID TXDeviceWithUID(NSString *wanted) {
    if (!wanted.length) return kAudioObjectUnknown;
    AudioObjectPropertyAddress addr = { kAudioHardwarePropertyDevices,
                                        kAudioObjectPropertyScopeGlobal,
                                        kAudioObjectPropertyElementMain };
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &addr, 0, NULL, &size) != noErr || size == 0)
        return kAudioObjectUnknown;
    UInt32 count = size / (UInt32)sizeof(AudioObjectID);
    AudioObjectID *ids = (AudioObjectID *)calloc(count, sizeof(AudioObjectID));
    if (!ids) return kAudioObjectUnknown;
    AudioObjectID found = kAudioObjectUnknown;
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &addr, 0, NULL, &size, ids) == noErr) {
        for (UInt32 i = 0; i < count; i++) {
            NSString *uid = TXStringProperty(ids[i], kAudioDevicePropertyDeviceUID);
            if ([uid isEqualToString:wanted]) { found = ids[i]; break; }
        }
    }
    free(ids);
    return found;
}

// 崩溃恢复状态：进程被强杀时 applicationWillTerminate 不会执行，需靠这个文件在下一次启动时还原音量
static NSString *TXVolumeStatePath(void) {
    NSString *dir = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject
                     stringByAppendingPathComponent:@"TongXiang"];
    return [dir stringByAppendingPathComponent:@"volume-state.plist"];
}

static BOOL TXGetVolumeScalar(AudioObjectID ctrl, AudioObjectPropertyScope scope,
                              UInt32 element, Float32 *outValue) {
    AudioObjectPropertyAddress addr = { kAudioLevelControlPropertyScalarValue, scope, element };
    UInt32 size = sizeof(*outValue);
    return AudioObjectGetPropertyData(ctrl, &addr, 0, NULL, &size, outValue) == noErr;
}

static BOOL TXSetVolumeScalar(AudioObjectID ctrl, AudioObjectPropertyScope scope,
                              UInt32 element, Float32 value) {
    AudioObjectPropertyAddress addr = { kAudioLevelControlPropertyScalarValue, scope, element };
    return AudioObjectSetPropertyData(ctrl, &addr, 0, NULL, sizeof(value), &value) == noErr;
}

static void TXSetCFNumber(CFMutableDictionaryRef dict, CFStringRef key, int value) {
    CFNumberRef n = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &value);
    CFDictionarySetValue(dict, key, n);
    CFRelease(n);
}

static NSError *TXError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:TXAudioEngineErrorDomain code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

static double TXClamp(double v, double lo, double hi) { return fmin(hi, fmax(lo, v)); }

#pragma mark - TXAudioDevice

@implementation TXAudioDevice
@end

#pragma mark - TXAudioEngine

static OSStatus TXDefaultOutputListener(AudioObjectID objectID, UInt32 numberAddresses,
                                        const AudioObjectPropertyAddress addresses[], void *clientData) {
    (void)objectID; (void)numberAddresses; (void)addresses;
    TXAudioEngine *engine = (__bridge TXAudioEngine *)clientData;
    dispatch_async(dispatch_get_main_queue(), ^{ [engine defaultOutputDidChange]; });
    return noErr;
}

@implementation TXAudioEngine {
    AudioObjectID _tapID;
    AudioObjectID _aggregateID;
    AudioDeviceIOProcID _ioProcID;
    TXRing *_ring;
    Float64 _sampleRate;
    double _estimatedDelayMs;
    BOOL _running;
    BOOL _monitoring;
    NSString *_status;
    NSString *_systemOutputName;
    BOOL _systemOutputIsAirPlay;

    TXChannelMode _channelMode;
    double _macX, _macY, _homePodX, _homePodY;
    float _matrix[4];

    AudioObjectID _volumeControlID;
    AudioObjectPropertyScope _volumeScope;
    UInt32 _volumeElement;
    Float32 _volumeOriginal;
    Float32 _volumeLastApplied;
    BOOL _volumeCaptured;
}

+ (instancetype)sharedEngine {
    static TXAudioEngine *shared = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[TXAudioEngine alloc] init]; });
    return shared;
}

+ (NSArray<NSString *> *)channelModeNames {
    return @[@"立体声（原样）", @"单声道混合", @"仅左声道", @"仅右声道",
             @"左右互换", @"立体声对（按位置分左右）", @"空间声像（音频跟随位置）"];
}

- (instancetype)init {
    if ((self = [super init])) {
        _tapID = kAudioObjectUnknown;
        _aggregateID = kAudioObjectUnknown;
        _volumeControlID = kAudioObjectUnknown;
        _ioProcID = NULL;
        _sampleRate = 48000.0;
        _status = @"未启用";
        _channelMode = TXChannelModeSpatial;
        _macX = -0.35; _macY = -0.10;
        _homePodX = 0.35; _homePodY = -0.10;
        _matrix[0] = 1; _matrix[1] = 0; _matrix[2] = 0; _matrix[3] = 1;
        [self applyMatrix];
    }
    return self;
}

- (void)dealloc {
    [self stop];
    [self stopMonitoring];
}

#pragma mark 状态

- (void)refresh {
    AudioObjectID dev = TXDefaultOutputDevice();
    NSString *uid = TXStringProperty(dev, kAudioDevicePropertyDeviceUID) ?: @"";
    NSString *name = TXStringProperty(dev, kAudioObjectPropertyName);
    UInt32 transport = TXUInt32Property(dev, kAudioDevicePropertyTransportType);
    _systemOutputName = name ?: @"未知设备";
    _systemOutputIsAirPlay = (transport == kAudioDeviceTransportTypeAirPlay) ||
                             [uid rangeOfString:@"airplay" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                             [name rangeOfString:@"HomePod" options:NSCaseInsensitiveSearch].location != NSNotFound;
    [self updateStatus];
}

- (void)defaultOutputDidChange {
    [self refresh];
    // 输出设备换了，重新绑定音量控制
    if (_running) {
        [self captureSystemVolumeControl];
        [self applySpatialVolume];
    }
    if (_onStatusChanged) _onStatusChanged();
}

- (void)startMonitoring {
    if (_monitoring) return;
    AudioObjectPropertyAddress addr = { kAudioHardwarePropertyDefaultOutputDevice,
                                        kAudioObjectPropertyScopeGlobal,
                                        kAudioObjectPropertyElementMain };
    AudioObjectAddPropertyListener(kAudioObjectSystemObject, &addr, TXDefaultOutputListener, (__bridge void *)self);
    _monitoring = YES;
    [self refresh];
}

- (void)stopMonitoring {
    if (!_monitoring) return;
    AudioObjectPropertyAddress addr = { kAudioHardwarePropertyDefaultOutputDevice,
                                        kAudioObjectPropertyScopeGlobal,
                                        kAudioObjectPropertyElementMain };
    AudioObjectRemovePropertyListener(kAudioObjectSystemObject, &addr, TXDefaultOutputListener, (__bridge void *)self);
    _monitoring = NO;
}

- (void)updateStatus {
    if (!_running) { _status = @"未启用"; return; }
    _status = _systemOutputIsAirPlay
        ? @"运行中 · HomePod + MacBook 扬声器同时出声"
        : @"运行中 · 当前系统输出不是 HomePod";
}

- (NSString *)statusText {
    if (!_running) return _status;
    if (_ring && atomic_load_explicit(&_ring->callbacks, memory_order_relaxed) > 20 &&
        atomic_load_explicit(&_ring->nonZero, memory_order_relaxed) == 0) {
        return [_status stringByAppendingString:@" ｜ 未收到音频，请允许「系统音频录制」权限"];
    }
    return _status;
}

- (BOOL)isRunning { return _running; }
- (NSString *)systemOutputName { return _systemOutputName; }
- (BOOL)systemOutputIsAirPlay { return _systemOutputIsAirPlay; }
- (double)tapSampleRate { return _sampleRate; }
- (UInt64)ioCallbackCount { return _ring ? atomic_load_explicit(&_ring->callbacks, memory_order_relaxed) : 0; }
- (UInt64)nonZeroSampleCount { return _ring ? atomic_load_explicit(&_ring->nonZero, memory_order_relaxed) : 0; }

- (BOOL)audioCaptureAuthorized {
    return _running && _ring &&
           atomic_load_explicit(&_ring->callbacks, memory_order_relaxed) > 20 &&
           atomic_load_explicit(&_ring->nonZero, memory_order_relaxed) > 0;
}

- (double)estimatedDelayMs { return _estimatedDelayMs; }

- (double)effectiveDelayMs {
    if (_syncLatencyMs > 0) return _syncLatencyMs;
    // Core Audio 不上报 AirPlay 的编码/缓冲延迟，设备实测差为 0 时回退到 HomePod 的典型值
    return (_estimatedDelayMs > 0) ? _estimatedDelayMs : 2000.0;
}

- (void)applyDelayToRing {
    if (!_ring) return;
    double frames = [self effectiveDelayMs] / 1000.0 * _sampleRate;
    UInt64 max = _ring->capacity - 1;
    UInt32 value = (UInt32)fmin(fmax(frames, 0), (double)max);
    atomic_store_explicit(&_ring->delayFrames, value, memory_order_relaxed);
}

- (void)setSyncLatencyMs:(double)ms {
    _syncLatencyMs = ms;
    [self applyDelayToRing];
}

#pragma mark 声道矩阵与空间布局

- (double)currentPan {
    // 两台设备的左右相对位置：本机在 HomePod 左侧 -> 本机偏左声道
    return TXClamp((_macX - _homePodX) / 2.0, -1.0, 1.0);
}

- (double)macGain {
    double dx = _macX - kListenerX, dy = _macY - kListenerY;
    double dist = sqrt(dx * dx + dy * dy);
    return TXClamp(1.25 - 0.45 * dist, 0.30, 1.25);
}

- (double)homePodGain {
    double dx = _homePodX - kListenerX, dy = _homePodY - kListenerY;
    double dist = sqrt(dx * dx + dy * dy);
    return TXClamp(1.25 - 0.45 * dist, 0.30, 1.25);
}

- (void)applyMatrix {
    float a = 1, b = 0, c = 0, d = 1;   // outL = a*L + b*R；outR = c*L + d*R
    double pan = [self currentPan];
    double gain = [self macGain];

    switch (_channelMode) {
        case TXChannelModeStereo:
            a = 1; b = 0; c = 0; d = 1;
            break;
        case TXChannelModeMono:
            a = b = c = d = 0.5f;
            break;
        case TXChannelModeLeft:
            a = 1; b = 0; c = 1; d = 0;
            break;
        case TXChannelModeRight:
            a = 0; b = 1; c = 0; d = 1;
            break;
        case TXChannelModeSwap:
            a = 0; b = 1; c = 1; d = 0;
            break;
        case TXChannelModeStereoPair: {
            // 按位置把本机变成「一侧音箱」：越靠左越只出左声道内容
            float wL = (float)((1.0 - pan) * 0.5);
            float wR = (float)((1.0 + pan) * 0.5);
            a = c = wL; b = d = wR;
            break;
        }
        case TXChannelModeSpatial: {
            // 等功率声像 + 距离衰减：先把立体声 downmix 成单点声源，再摆到设备所在方位
            double angle = (pan + 1.0) * M_PI_4;
            float gL = (float)(cos(angle) * gain);
            float gR = (float)(sin(angle) * gain);
            a = c = gL * 0.5f;
            b = d = gR * 0.5f;
            break;
        }
    }

    _matrix[0] = a; _matrix[1] = b; _matrix[2] = c; _matrix[3] = d;
    if (!_ring) return;
    atomic_store_explicit(&_ring->m0, a, memory_order_relaxed);
    atomic_store_explicit(&_ring->m1, b, memory_order_relaxed);
    atomic_store_explicit(&_ring->m2, c, memory_order_relaxed);
    atomic_store_explicit(&_ring->m3, d, memory_order_relaxed);
}

- (NSArray<NSNumber *> *)channelMatrix {
    return @[@(_matrix[0]), @(_matrix[1]), @(_matrix[2]), @(_matrix[3])];
}

- (TXChannelMode)channelMode { return _channelMode; }

- (void)setChannelMode:(TXChannelMode)mode {
    _channelMode = mode;
    [self applyMatrix];
    [self applySpatialVolume];
}

- (void)setMacPositionX:(double)x y:(double)y {
    _macX = TXClamp(x, -0.92, 0.92);
    _macY = TXClamp(y, -0.92, 0.92);
    [self applyMatrix];
    [self applySpatialVolume];
}

- (void)setHomePodPositionX:(double)x y:(double)y {
    _homePodX = TXClamp(x, -0.92, 0.92);
    _homePodY = TXClamp(y, -0.92, 0.92);
    [self applyMatrix];
    [self applySpatialVolume];
}

#pragma mark 系统输出音量（HomePod 那一路，仅空间声像模式下跟随距离）

- (BOOL)systemVolumeControllable { return _volumeCaptured; }

- (void)restoreLeftoverSystemVolume {
    NSString *path = TXVolumeStatePath();
    NSDictionary *state = [NSDictionary dictionaryWithContentsOfFile:path];
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    if (!state) return;
    NSString *uid = state[@"uid"];
    NSNumber *original = state[@"original"];
    if (![uid isKindOfClass:[NSString class]] || ![original isKindOfClass:[NSNumber class]]) return;
    AudioObjectID dev = TXDeviceWithUID(uid);
    if (dev == kAudioObjectUnknown) return;
    AudioObjectPropertyScope scope = kAudioObjectPropertyScopeOutput;
    UInt32 element = kAudioObjectPropertyElementMain;
    AudioObjectID ctrl = TXFindVolumeControl(dev, &scope, &element);
    if (ctrl != kAudioObjectUnknown) TXSetVolumeScalar(ctrl, scope, element, original.floatValue);
}

- (void)captureSystemVolumeControl {
    [self restoreSystemVolume];
    if (!_systemOutputIsAirPlay) return;
    AudioObjectID dev = TXDefaultOutputDevice();
    AudioObjectPropertyScope scope = kAudioObjectPropertyScopeOutput;
    UInt32 element = kAudioObjectPropertyElementMain;
    AudioObjectID ctrl = TXFindVolumeControl(dev, &scope, &element);
    if (ctrl == kAudioObjectUnknown) return;
    Float32 original = 0;
    if (!TXGetVolumeScalar(ctrl, scope, element, &original)) return;
    _volumeControlID = ctrl;
    _volumeScope = scope;
    _volumeElement = element;
    _volumeOriginal = original;
    _volumeLastApplied = original;
    _volumeCaptured = YES;

    NSString *path = TXVolumeStatePath();
    [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                              withIntermediateDirectories:YES attributes:nil error:nil];
    NSDictionary *state = @{@"uid": TXStringProperty(dev, kAudioDevicePropertyDeviceUID) ?: @"",
                            @"original": @(original)};
    [state writeToFile:path atomically:YES];
}

- (void)restoreSystemVolume {
    if (_volumeCaptured) {
        TXSetVolumeScalar(_volumeControlID, _volumeScope, _volumeElement, _volumeOriginal);
        _volumeCaptured = NO;
        _volumeControlID = kAudioObjectUnknown;
        _volumeLastApplied = 0;
    } else {
        // 没有自己捕获的控制时，也顺手清掉可能存在的上次残留
        [self restoreLeftoverSystemVolume];
    }
    [[NSFileManager defaultManager] removeItemAtPath:TXVolumeStatePath() error:nil];
}

- (void)applySpatialVolume {
    if (!_volumeCaptured) return;
    Float32 target = _volumeOriginal;
    if (_channelMode == TXChannelModeSpatial) {
        target = (Float32)TXClamp(_volumeOriginal * [self homePodGain], 0.0, 1.0);
    }
    if (fabs(target - _volumeLastApplied) < 0.003) return;
    if (TXSetVolumeScalar(_volumeControlID, _volumeScope, _volumeElement, target)) {
        _volumeLastApplied = target;
    }
}

#pragma mark 启动 / 停止

- (BOOL)start:(NSError **)error {
    if (_running) return YES;

    [self refresh];
    TXAudioDevice *builtIn = TXBuiltInOutput();
    if (!builtIn || !builtIn.uid) {
        if (error) *error = TXError(1, @"未找到 MacBook 内置扬声器");
        return NO;
    }

    // 1) 全局立体声旁路：捕获所有进程音频，排除自身；CATapUnmuted 保证音频照常送往系统默认输出（HomePod）
    AudioObjectID own = TXOwnProcessObject();
    NSArray *excluded = (own != kAudioObjectUnknown) ? @[@(own)] : @[];
    CATapDescription *tapDesc = [[CATapDescription alloc] initStereoGlobalTapButExcludeProcesses:excluded];
    tapDesc.name = @"同响 · 系统音频旁路";
    tapDesc.privateTap = YES;
    tapDesc.muteBehavior = CATapUnmuted;

    AudioObjectID tapID = kAudioObjectUnknown;
    OSStatus st = AudioHardwareCreateProcessTap(tapDesc, &tapID);
    if (st != noErr || tapID == kAudioObjectUnknown) {
        if (error) *error = TXError(2, [NSString stringWithFormat:@"创建系统音频旁路失败 (OSStatus %d)，请确认已授予系统音频录制权限", (int)st]);
        return NO;
    }
    _tapID = tapID;

    // 2) 读取 tap 的 UID 与格式
    AudioObjectPropertyAddress uidAddr = { kAudioTapPropertyUID,
                                           kAudioObjectPropertyScopeGlobal,
                                           kAudioObjectPropertyElementMain };
    CFStringRef tapUID = NULL;
    UInt32 size = sizeof(tapUID);
    st = AudioObjectGetPropertyData(_tapID, &uidAddr, 0, NULL, &size, &tapUID);
    if (st != noErr || tapUID == NULL) {
        [self stop];
        if (error) *error = TXError(3, @"无法读取旁路标识");
        return NO;
    }

    AudioObjectPropertyAddress fmtAddr = { kAudioTapPropertyFormat,
                                           kAudioObjectPropertyScopeGlobal,
                                           kAudioObjectPropertyElementMain };
    AudioStreamBasicDescription asbd = {0};
    size = sizeof(asbd);
    if (AudioObjectGetPropertyData(_tapID, &fmtAddr, 0, NULL, &size, &asbd) == noErr && asbd.mSampleRate > 0) {
        _sampleRate = asbd.mSampleRate;
    }

    // 自动估算：系统输出(AirPlay)相对内置扬声器的固有延迟差，就是本地需要延后的量
    UInt32 remoteLatency = TXLatencyFrames(TXDefaultOutputDevice());
    UInt32 localLatency = TXLatencyFrames(builtIn.deviceID);
    _estimatedDelayMs = (remoteLatency > localLatency)
        ? fmin((double)(remoteLatency - localLatency) / _sampleRate * 1000.0, 3000.0)
        : 0.0;

    // 尝试让内置扬声器与旁路使用同一采样率（失败则由聚合设备自动做漂移补偿）
    AudioObjectPropertyAddress rateAddr = { kAudioDevicePropertyNominalSampleRate,
                                            kAudioObjectPropertyScopeGlobal,
                                            kAudioObjectPropertyElementMain };
    Float64 rate = _sampleRate;
    AudioObjectSetPropertyData(builtIn.deviceID, &rateAddr, 0, NULL, sizeof(rate), &rate);

    // 3) 私有聚合设备：tap 作为输入，内置扬声器作为输出
    CFMutableDictionaryRef subTap = CFDictionaryCreateMutable(kCFAllocatorDefault, 0,
                                                              &kCFTypeDictionaryKeyCallBacks,
                                                              &kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(subTap, CFSTR("uid"), tapUID);
    CFMutableArrayRef taps = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
    CFArrayAppendValue(taps, subTap);
    CFRelease(subTap);

    CFMutableDictionaryRef subDev = CFDictionaryCreateMutable(kCFAllocatorDefault, 0,
                                                              &kCFTypeDictionaryKeyCallBacks,
                                                              &kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(subDev, CFSTR("uid"), (__bridge CFStringRef)builtIn.uid);
    TXSetCFNumber(subDev, CFSTR("drift"), 1);
    CFMutableArrayRef subs = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
    CFArrayAppendValue(subs, subDev);
    CFRelease(subDev);

    CFMutableDictionaryRef desc = CFDictionaryCreateMutable(kCFAllocatorDefault, 0,
                                                           &kCFTypeDictionaryKeyCallBacks,
                                                           &kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(desc, CFSTR("name"),      (__bridge CFStringRef)kAggregateName);
    CFDictionarySetValue(desc, CFSTR("uid"),       (__bridge CFStringRef)kAggregateUID);
    CFDictionarySetValue(desc, CFSTR("taps"),      taps);
    CFDictionarySetValue(desc, CFSTR("subdevices"), subs);
    CFDictionarySetValue(desc, CFSTR("master"),    (__bridge CFStringRef)builtIn.uid);
    TXSetCFNumber(desc, CFSTR("private"), 1);
    TXSetCFNumber(desc, CFSTR("tapautostart"), 1);
    CFRelease(taps);
    CFRelease(subs);

    AudioObjectID aggregateID = kAudioObjectUnknown;
    st = AudioHardwareCreateAggregateDevice(desc, &aggregateID);
    CFRelease(desc);
    CFRelease(tapUID);
    if (st != noErr || aggregateID == kAudioObjectUnknown) {
        [self stop];
        if (error) *error = TXError(4, [NSString stringWithFormat:@"创建旁路输出设备失败 (OSStatus %d)", (int)st]);
        return NO;
    }
    _aggregateID = aggregateID;

    // 4) 环形缓冲：最长 4 秒，用于把本地声音推迟到与 AirPlay 对齐
    UInt64 needed = (UInt64)(_sampleRate * 4.0);
    UInt64 capacity = 1;
    while (capacity < needed) capacity <<= 1;
    TXRing *ring = (TXRing *)calloc(1, sizeof(TXRing));
    ring->samples = (Float32 *)calloc((size_t)capacity * 2, sizeof(Float32));
    ring->capacity = capacity;
    ring->mask = capacity - 1;
    ring->writeFrame = 0;
    atomic_init(&ring->delayFrames, 0);
    atomic_init(&ring->callbacks, 0);
    atomic_init(&ring->nonZero, 0);
    atomic_init(&ring->m0, 1.0f);
    atomic_init(&ring->m1, 0.0f);
    atomic_init(&ring->m2, 0.0f);
    atomic_init(&ring->m3, 1.0f);
    if (!ring->samples) { free(ring); [self stop]; if (error) *error = TXError(5, @"内存分配失败"); return NO; }
    _ring = ring;
    [self applyDelayToRing];
    [self applyMatrix];

    // 5) 实时回调：输入(tap) → 环形缓冲 → 延迟读取 → 声道矩阵 → 输出(内置扬声器)
    TXRing *capturedRing = ring;
    dispatch_queue_t ioQueue = dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0);
    st = AudioDeviceCreateIOProcIDWithBlock(&_ioProcID, _aggregateID, ioQueue,
        ^(const AudioTimeStamp *inNow,
          const AudioBufferList *inInputData, const AudioTimeStamp *inInputTime,
          AudioBufferList *outOutputData, const AudioTimeStamp *inOutputTime) {
            (void)inNow; (void)inInputTime; (void)inOutputTime;

            UInt32 frames = 0;
            if (inInputData && inInputData->mNumberBuffers > 0) {
                frames = inInputData->mBuffers[0].mDataByteSize / (UInt32)sizeof(Float32);
                if (inInputData->mBuffers[0].mNumberChannels > 1) frames /= inInputData->mBuffers[0].mNumberChannels;
            }
            if (frames == 0 && outOutputData && outOutputData->mNumberBuffers > 0) {
                frames = outOutputData->mBuffers[0].mDataByteSize / (UInt32)sizeof(Float32);
                if (outOutputData->mBuffers[0].mNumberChannels > 1) frames /= outOutputData->mBuffers[0].mNumberChannels;
            }

            UInt64 base = capturedRing->writeFrame;
            UInt64 localNonZero = 0;
            for (UInt32 f = 0; f < frames; f++) {
                Float32 L, R;
                TXReadStereo(inInputData, f, &L, &R);
                if (L != 0.0f || R != 0.0f) localNonZero++;
                TXRingWrite(capturedRing, base + f, L, R);
            }
            capturedRing->writeFrame = base + frames;

            UInt32 delay = atomic_load_explicit(&capturedRing->delayFrames, memory_order_relaxed);
            UInt64 maxDelay = capturedRing->capacity - 1;
            if ((UInt64)delay > maxDelay) delay = (UInt32)maxDelay;

            float a = atomic_load_explicit(&capturedRing->m0, memory_order_relaxed);
            float b = atomic_load_explicit(&capturedRing->m1, memory_order_relaxed);
            float c = atomic_load_explicit(&capturedRing->m2, memory_order_relaxed);
            float d = atomic_load_explicit(&capturedRing->m3, memory_order_relaxed);
            for (UInt32 f = 0; f < frames; f++) {
                Float32 L, R;
                TXRingRead(capturedRing, base + f - (UInt64)delay, &L, &R);
                TXWriteStereo(outOutputData, f, a * L + b * R, c * L + d * R);
            }
            atomic_fetch_add_explicit(&capturedRing->callbacks, 1, memory_order_relaxed);
            atomic_fetch_add_explicit(&capturedRing->nonZero, localNonZero, memory_order_relaxed);
        });

    if (st != noErr) {
        _ioProcID = NULL;
        [self stop];
        if (error) *error = TXError(6, [NSString stringWithFormat:@"注册音频回调失败 (OSStatus %d)", (int)st]);
        return NO;
    }

    st = AudioDeviceStart(_aggregateID, _ioProcID);
    if (st != noErr) {
        [self stop];
        if (error) *error = TXError(7, [NSString stringWithFormat:@"启动音频流失败 (OSStatus %d)", (int)st]);
        return NO;
    }

    [self captureSystemVolumeControl];
    [self applySpatialVolume];
    _running = YES;
    [self refresh];
    return YES;
}

- (void)stop {
    [self restoreSystemVolume];
    if (_aggregateID != kAudioObjectUnknown && _ioProcID) {
        AudioDeviceStop(_aggregateID, _ioProcID);
        AudioDeviceDestroyIOProcID(_aggregateID, _ioProcID);
    }
    _ioProcID = NULL;
    if (_aggregateID != kAudioObjectUnknown) {
        AudioHardwareDestroyAggregateDevice(_aggregateID);
        _aggregateID = kAudioObjectUnknown;
    }
    if (_tapID != kAudioObjectUnknown) {
        AudioHardwareDestroyProcessTap(_tapID);
        _tapID = kAudioObjectUnknown;
    }
    if (_ring) {
        free(_ring->samples);
        free(_ring);
        _ring = NULL;
    }
    _running = NO;
    [self updateStatus];
}

@end
