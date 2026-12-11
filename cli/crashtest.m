#import <Foundation/Foundation.h>
#import "AudioEngine.h"

// 模拟两种运行阶段，用来验证「进程被强制结束后下次启动自动还原 HomePod 音量」。
//   crashtest crash   : 正常 start（会记录原音量并调整），然后不 stop 直接退出
//   crashtest restore : 只执行启动时的崩溃恢复，不做任何音频旁路

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *mode = argc > 1 ? @(argv[1]) : @"restore";
        TXAudioEngine *engine = [TXAudioEngine sharedEngine];
        [engine refresh];

        if ([mode isEqualToString:@"crash"]) {
            engine.channelMode = TXChannelModeSpatial;
            [engine setMacPositionX:-0.35 y:-0.10];
            [engine setHomePodPositionX:0.35 y:0.85];
            NSError *error = nil;
            if (![engine start:&error]) {
                printf("[FAIL] start: %s\n", [error.localizedDescription UTF8String]);
                return 2;
            }
            printf("[OK] 已启动并调整 HomePod 音量；不调用 stop，直接退出（模拟崩溃）\n");
            printf("[OK] 音量控制捕获状态: %s\n", engine.systemVolumeControllable ? "是" : "否");
            return 0;
        }

        [engine restoreLeftoverSystemVolume];
        printf("[OK] 已执行启动时的崩溃恢复（若有残留则还原音量并清除状态）\n");
        return 0;
    }
}
