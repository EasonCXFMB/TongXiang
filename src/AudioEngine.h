#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, TXChannelMode) {
    TXChannelModeStereo = 0,   // 立体声（原样）
    TXChannelModeMono,         // 单声道混合
    TXChannelModeLeft,         // 仅左声道
    TXChannelModeRight,        // 仅右声道
    TXChannelModeSwap,         // 左右互换
    TXChannelModeStereoPair,   // 立体声对：按位置把本机分配为左/右侧音箱
    TXChannelModeSpatial,      // 空间声像：方位决定左右，距离决定两端音量
};

@interface TXAudioDevice : NSObject
@property (nonatomic, copy) NSString *uid;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, assign) UInt32 deviceID;
@property (nonatomic, assign) BOOL isBuiltIn;
@property (nonatomic, assign) BOOL isAirPlay;
@end

extern NSString * const TXAudioEngineErrorDomain;

@interface TXAudioEngine : NSObject

+ (instancetype)sharedEngine;
+ (NSArray<NSString *> *)channelModeNames;

@property (nonatomic, readonly) BOOL isRunning;
@property (nonatomic, readonly) NSString *statusText;
@property (nonatomic, readonly, nullable) NSString *systemOutputName;
@property (nonatomic, readonly) BOOL systemOutputIsAirPlay;

// 本地扬声器相对 HomePod 的延后量（毫秒）；0 = 按设备实测延迟自动对齐
@property (nonatomic, assign) double syncLatencyMs;
@property (nonatomic, readonly) double estimatedDelayMs;

// 送进 MacBook 内置扬声器那一路的声道处理
@property (nonatomic, assign) TXChannelMode channelMode;
- (void)setMacPositionX:(double)x y:(double)y;
- (void)setHomePodPositionX:(double)x y:(double)y;

// 空间参数（只读诊断）
@property (nonatomic, readonly) double currentPan;      // -1 最左 ... +1 最右
@property (nonatomic, readonly) double macGain;
@property (nonatomic, readonly) double homePodGain;
@property (nonatomic, readonly) BOOL systemVolumeControllable;
@property (nonatomic, readonly) BOOL audioCaptureAuthorized;
// 当前 2x2 矩阵 [m0,m1,m2,m3]：outL = m0*L + m1*R，outR = m2*L + m3*R
@property (nonatomic, readonly) NSArray<NSNumber *> *channelMatrix;

@property (nonatomic, copy, nullable) void (^onStatusChanged)(void);

// 诊断用（自检程序读取）
@property (nonatomic, readonly) UInt64 ioCallbackCount;
@property (nonatomic, readonly) UInt64 nonZeroSampleCount;
@property (nonatomic, readonly) double tapSampleRate;

- (void)refresh;
- (void)startMonitoring;
// 启动时调用：若上次进程被强制结束导致 HomePod 音量未还原，这里自动补还原
- (void)restoreLeftoverSystemVolume;
- (BOOL)start:(NSError **)error;
- (void)stop;

@end

NS_ASSUME_NONNULL_END
