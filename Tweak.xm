//
//  Tweak.xm — 侦察层（P1）
//
//  作用：
//   1) 抓原 App 与设备之间每一帧 TX/RX，落盘为 profile 原料；
//   2) 动态挂一个悬浮球，点一下 = 开闸（不依赖原 App 的任何界面）；
//   3) 可选 dump 相关类名，帮助定位"设置蓝牙连接密码"等入口。
//
//  注入后可用环境变量/偏好控制：
//   ZJT_DUMP=1    启动时打印蓝牙相关类名
//   ZJT_AUTOOPEN=1 悬浮球长按直接发开闸帧（跳过弹窗确认）
//

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <CoreBluetooth/CoreBluetooth.h>
#import "ZJTKit.h"

static NSMutableArray<NSString *> *gTrace;
static UITextView *gPanel;
static BOOL gPanelVisible = NO;

static NSString *ZJTHex(NSData *d) { return [ZJTFrame dataToHex:d]; }

static void ZJTAppendTrace(NSString *line) {
    if (!gTrace) gTrace = [NSMutableArray array];
    NSDateFormatter *df = [NSDateFormatter new];
    df.dateFormat = @"HH:mm:ss.SSS";
    NSString *s = [NSString stringWithFormat:@"[%@] %@", [df stringFromDate:[NSDate date]], line];
    [gTrace addObject:s];
    if (gTrace.count > 500) [gTrace removeObjectAtIndex:0];
    NSLog(@"[ZJTTRACE] %@", s);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gPanel && gPanelVisible) {
            gPanel.text = [gPanel.text stringByAppendingFormat:@"\n%@", s];
            [gPanel scrollRangeToVisible:NSMakeRange(gPanel.text.length - 1, 1)];
        }
    });
    // 落盘
    static NSString *path;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *dir = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject ?: NSTemporaryDirectory();
        path = [dir stringByAppendingPathComponent:@"ZJTKit/trace.log"];
        [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                                  withIntermediateDirectories:YES attributes:nil error:nil];
    });
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!fh) {
        [[NSFileManager defaultManager] createFileAtPath:path contents:nil attributes:nil];
        fh = [NSFileHandle fileHandleForWritingAtPath:path];
    }
    [fh seekToEndOfFile];
    [fh writeData:[[s stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding]];
    [fh closeFile];
}

#pragma mark - RX hook：给 App 的 CBPeripheralDelegate 打补丁

static void ZJTInstallRXHookOnClass(Class cls) {
    SEL sel = @selector(peripheral:didUpdateValueForCharacteristic:error:);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    NSString *tag = [NSString stringWithFormat:@"zjt_rx_%@", NSStringFromClass(cls)];
    if (objc_getAssociatedObject(cls, NSSelectorFromString(tag))) return;
    objc_setAssociatedObject(cls, NSSelectorFromString(tag), @YES, OBJC_ASSOCIATION_RETAIN);

    IMP orig = method_getImplementation(m);
    __block IMP block_orig = orig;
    IMP repl = imp_implementationWithBlock(^(id slf, CBPeripheral *p, CBCharacteristic *c, NSError *e) {
        if (c.value.length) ZJTAppendTrace([NSString stringWithFormat:@"RX %@ %@",
                                            c.UUID.UUIDString, ZJTHex(c.value)]);
        ((void (*)(id, SEL, CBPeripheral *, CBCharacteristic *, NSError *))block_orig)(slf, sel, p, c, e);
    });
    method_setImplementation(m, repl);
}

#pragma mark - 悬浮控制球（注入即用，不依赖原 App UI）

@interface ZJTFloat : NSObject
+ (void)attach;
@end

@implementation ZJTFloat

+ (void)attach {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIWindow *win = UIApplication.sharedApplication.keyWindow;
        if (!win) {
            for (UIWindow *w in UIApplication.sharedApplication.windows)
                if (w.isKeyWindow) { win = w; break; }
        }
        if (!win) return;

        UIButton *ball = [UIButton buttonWithType:UIButtonTypeCustom];
        ball.frame = CGRectMake(12, 160, 52, 52);
        ball.backgroundColor = [UIColor colorWithRed:0.86 green:0.30 blue:0.22 alpha:0.92];
        ball.layer.cornerRadius = 26;
        ball.layer.masksToBounds = YES;
        ball.titleLabel.font = [UIFont boldSystemFontOfSize:13];
        ball.titleLabel.numberOfLines = 2;
        [ball setTitle:@"开闸\nZJT" forState:UIControlStateNormal];
        [ball addTarget:self action:@selector(tap:) forControlEvents:UIControlEventTouchUpInside];
        UILongPressGestureRecognizer *lp =
            [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(longPress:)];
        [ball addGestureRecognizer:lp];
        ball.tag = 0x5A17;
        [win addSubview:ball];
        ball.center = CGPointMake(win.bounds.size.width - 40, 200);

        UITextView *tv = [[UITextView alloc] initWithFrame:CGRectMake(0, 0, 1, 1)];
        tv.editable = NO; tv.font = [UIFont fontWithName:@"Menlo" size:10];
        tv.backgroundColor = [UIColor colorWithWhite:0 alpha:0.78];
        tv.textColor = [UIColor colorWithRed:0.6 green:1.0 blue:0.6 alpha:1];
        gPanel = tv;
    });
}

+ (void)tap:(UIButton *)b {
    if (!gPanel.superview) {
        UIWindow *win = b.window;
        gPanel.frame = CGRectMake(10, 90, win.bounds.size.width - 20, 320);
        gPanel.text = gTrace.count ? [gTrace componentsJoinedByString:@"\n"] : @"(暂无帧)";
        [win addSubview:gPanel];
        gPanelVisible = YES;
    } else {
        [gPanel removeFromSuperview];
        gPanelVisible = NO;
    }
}

+ (void)longPress:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    ZJTAppendTrace(@"MANUAL → ZJTGateOpen");
    [[ZJTKit shared] gateAction:ZJTGateActionOpen completion:^(BOOL ok, NSError *e) {
        ZJTAppendTrace(ok ? @"OPEN ok" : [NSString stringWithFormat:@"OPEN failed: %@", e.localizedDescription]);
    }];
}
@end

#pragma mark - Hooks

%hook CBPeripheral

- (void)writeValue:(NSData *)data forCharacteristic:(CBCharacteristic *)ch
              type:(CBCharacteristicWriteType)type {
    ZJTAppendTrace([NSString stringWithFormat:@"TX %@ %@", ch.UUID.UUIDString, ZJTHex(data)]);
    %orig;
}

- (void)setDelegate:(id<CBPeripheralDelegate>)delegate {
    if (delegate) ZJTInstallRXHookOnClass(object_getClass(delegate));
    %orig;
}

- (void)discoverCharacteristics:(NSArray<CBUUID *> *)characteristicUUIDs
                     forService:(CBService *)service {
    %orig;
    ZJTAppendTrace([NSString stringWithFormat:@"DISCOVER svc=%@", service.UUID.UUIDString]);
}

- (void)setNotifyValue:(BOOL)enabled forCharacteristic:(CBCharacteristic *)ch {
    ZJTAppendTrace([NSString stringWithFormat:@"NOTIFY %@ %@", ch.UUID.UUIDString, enabled ? @"on" : @"off"]);
    %orig;
}

%end

#pragma mark - 启动

%ctor {
    @autoreleasepool {
        NSLog(@"[ZJTKit] loaded into %@", [[NSBundle mainBundle] bundleIdentifier]);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [ZJTFloat attach];
        });

        if ([[[NSProcessInfo processInfo] environment][@"ZJT_DUMP"] boolValue]) {
            unsigned int n = 0;
            Class *all = objc_copyClassList(&n);
            NSMutableArray *hits = [NSMutableArray array];
            for (unsigned int i = 0; i < n; i++) {
                NSString *name = NSStringFromClass(all[i]);
                if ([name containsString:@"Blue"] || [name containsString:@"Device"] ||
                    [name containsString:@"Debug"] || [name containsString:@"Serial"] ||
                    [name containsString:@"Led"]    || [name containsString:@"Gate"]) {
                    [hits addObject:name];
                }
            }
            free(all);
            NSLog(@"[ZJTDUMP] %lu classes:\n%@", (unsigned long)hits.count,
                  [hits componentsJoinedByString:@"\n"]);
        }
    }
}
