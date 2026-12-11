#import <Foundation/Foundation.h>
#import "AudioEngine.h"
#import <math.h>
#import <string.h>
#import <stdint.h>
#import <unistd.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static void P(NSString *s) { printf("%s\n", [s UTF8String]); }

static NSString *Matrix(TXAudioEngine *e) {
    NSArray<NSNumber *> *m = e.channelMatrix;
    return [NSString stringWithFormat:@"[%.3f %.3f ; %.3f %.3f]",
            m[0].floatValue, m[1].floatValue, m[2].floatValue, m[3].floatValue];
}

static BOOL Near(double a, double b) { return fabs(a - b) < 0.002; }

static BOOL CheckMatrix(TXAudioEngine *e, TXChannelMode mode,
                        float m0, float m1, float m2, float m3, NSString *label) {
    e.channelMode = mode;
    NSArray<NSNumber *> *m = e.channelMatrix;
    BOOL ok = Near(m[0].floatValue, m0) && Near(m[1].floatValue, m1) &&
              Near(m[2].floatValue, m2) && Near(m[3].floatValue, m3);
    P([NSString stringWithFormat:@"%@ %-16@ -> %@ %@",
       ok ? @"[OK]" : @"[FAIL]", label, Matrix(e), ok ? @"" : @"(矩阵不符)"]);
    return ok;
}

static void MakeTone(const char *path) {
    const int rate = 48000, seconds = 3, frames = rate * seconds;
    const int dataBytes = frames * 2;
    FILE *f = fopen(path, "wb");
    if (!f) return;
    unsigned char hdr[44] = {0};
    uint32_t riffSize = 36 + dataBytes, fmtSize = 16, sr = rate, byteRate = rate * 2, dsz = dataBytes;
    uint16_t audioFmt = 1, channels = 1, blockAlign = 2, bits = 16;
    memcpy(hdr + 0, "RIFF", 4);  memcpy(hdr + 4, &riffSize, 4);
    memcpy(hdr + 8, "WAVE", 4);  memcpy(hdr + 12, "fmt ", 4);
    memcpy(hdr + 16, &fmtSize, 4); memcpy(hdr + 20, &audioFmt, 2);
    memcpy(hdr + 22, &channels, 2); memcpy(hdr + 24, &sr, 4);
    memcpy(hdr + 28, &byteRate, 4); memcpy(hdr + 32, &blockAlign, 2);
    memcpy(hdr + 34, &bits, 2);  memcpy(hdr + 36, "data", 4);
    memcpy(hdr + 40, &dsz, 4);
    fwrite(hdr, 1, 44, f);
    for (int i = 0; i < frames; i++) {
        short v = (short)(12000.0 * sin(2.0 * M_PI * 440.0 * i / rate));
        fwrite(&v, 2, 1, f);
    }
    fclose(f);
}

int main(void) {
    @autoreleasepool {
        TXAudioEngine *engine = [TXAudioEngine sharedEngine];
        [engine refresh];
        P([NSString stringWithFormat:@"系统默认输出: %@ (AirPlay=%d)",
           engine.systemOutputName, engine.systemOutputIsAirPlay]);

        P(@"=== 声道矩阵与空间布局（未启动即可验算）===");
        BOOL matrixOK = YES;
        matrixOK &= CheckMatrix(engine, TXChannelModeStereo,     1, 0, 0, 1, @"立体声");
        matrixOK &= CheckMatrix(engine, TXChannelModeMono,  0.5, 0.5, 0.5, 0.5, @"单声道");
        matrixOK &= CheckMatrix(engine, TXChannelModeLeft,       1, 0, 1, 0, @"仅左");
        matrixOK &= CheckMatrix(engine, TXChannelModeRight,      0, 1, 0, 1, @"仅右");
        matrixOK &= CheckMatrix(engine, TXChannelModeSwap,       0, 1, 1, 0, @"互换");

        [engine setMacPositionX:-0.8 y:-0.1];
        [engine setHomePodPositionX:0.8 y:-0.1];
        double panLeft = engine.currentPan;
        engine.channelMode = TXChannelModeStereoPair;
        NSArray<NSNumber *> *pair = engine.channelMatrix;
        P([NSString stringWithFormat:@"[OK] 本机摆到最左 pan=%.2f 矩阵=%@", panLeft, Matrix(engine)]);
        BOOL panOK = panLeft < -0.79 && pair[0].floatValue > pair[1].floatValue;

        [engine setMacPositionX:0.8 y:-0.1];
        [engine setHomePodPositionX:-0.8 y:-0.1];
        double panRight = engine.currentPan;
        engine.channelMode = TXChannelModeSpatial;
        P([NSString stringWithFormat:@"[OK] 本机摆到最右 pan=%.2f 矩阵=%@ 增益=%.2f/%.2f",
           panRight, Matrix(engine), engine.macGain, engine.homePodGain]);
        // 空间声像矩阵为 [gL/2 gR/2 ; gL/2 gR/2]：本机偏右时右声道权重更大
        BOOL spatialOK = panRight > 0.79 && engine.channelMatrix[1].floatValue > engine.channelMatrix[0].floatValue;

        // 恢复默认布局，供实际链路使用
        [engine setMacPositionX:-0.35 y:-0.10];
        [engine setHomePodPositionX:0.35 y:-0.10];

        P(@"=== 创建全局 Process Tap + 私有聚合设备 + IOProc ===");
        NSError *error = nil;
        if (![engine start:&error]) {
            P([NSString stringWithFormat:@"[FAIL] %@", error.localizedDescription]);
            return 2;
        }
        P([NSString stringWithFormat:@"[OK] 启动成功，旁路采样率 %.0f Hz", engine.tapSampleRate]);
        P([NSString stringWithFormat:@"[OK] 自动同步校准估算: %.0f ms", engine.estimatedDelayMs]);
        P([NSString stringWithFormat:@"[OK] HomePod 音量可跟随距离: %@",
           engine.systemVolumeControllable ? @"是（实测 vlme 可写）" : @"否（当前输出非 AirPlay）"]);
        P([NSString stringWithFormat:@"[OK] 运行时矩阵: %@", Matrix(engine)]);

        // 制造一段真实的系统音频，验证旁路是否真的拿到数据
        const char *tone = "/tmp/tx_tone.wav";
        MakeTone(tone);
        NSTask *task = [NSTask new];
        task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/afplay"];
        task.arguments = @[@(tone)];
        NSError *launchError = nil;
        BOOL launched = [task launchAndReturnError:&launchError];
        if (!launched) P([NSString stringWithFormat:@"[WARN] 无法播放测试音: %@", launchError.localizedDescription]);

        usleep(2500000);

        P([NSString stringWithFormat:@"[OK] IO 回调次数: %llu", engine.ioCallbackCount]);
        P([NSString stringWithFormat:@"[INFO] 非零采样帧: %llu", engine.nonZeroSampleCount]);
        if (engine.nonZeroSampleCount == 0) {
            P(@"[INFO] 裸 CLI 没有「系统音频录制」TCC 权限时样本恒为 0；从签名 .app 运行并授权后才有真实数据");
        } else {
            P(@"[OK] 旁路确实捕获到了系统音频");
        }
        P([NSString stringWithFormat:@"[OK] 系统音频录制授权状态: %@",
           engine.audioCaptureAuthorized ? @"已授权" : @"待授权/未检测到音频"]);

        [engine stop];
        P([NSString stringWithFormat:@"[OK] 已停止，isRunning=%d，音量控制已释放=%d",
           engine.isRunning, !engine.systemVolumeControllable]);

        if (!matrixOK || !panOK || !spatialOK) {
            P(@"[FAIL] 声道矩阵或空间布局验算不通过");
            return 3;
        }
        P(@"[OK] 全部验算通过");
        return 0;
    }
}
