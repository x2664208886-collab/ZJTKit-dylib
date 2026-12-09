//
//  ZJTCLI.m — zjtool 命令行前端（macOS 桌面版 / 越狱机 root 下均可）
//
//  zjtool scan    [--filter KW] [--seconds 6]
//  zjtool open    --sn SN [--pwd PWD]
//  zjtool close   --sn SN [--pwd PWD]
//  zjtool enter   --sn SN [--pwd PWD]
//  zjtool exit    --sn SN [--pwd PWD]
//  zjtool trigger --sn SN [--pwd PWD]
//  zjtool apply   --sn SN [--baud 19200 --data 8 --stop 1 --parity 0 \
//                        --led KF --rows 4 --speed 30 --volume 80 --port 2 \
//                        --ip 192.168.0.10 --lane 出入口 --province 全国 --city 全省]
//  zjtool send    --sn SN --hex "AA 55 01 00 5A"
//  zjtool probe   --sn SN [--seconds 30] [--export profiles]
//  zjtool rec     --sn SN [--limit 20]
//  zjtool dump    --sn SN --save backup/SN.json
//  zjtool restore --sn SN --load backup/SN.json
//
#import "ZJTKit.h"
#import "ZJTRolling.h"
#import <Foundation/Foundation.h>

static NSMutableDictionary<NSString *, NSString *> *Args;

static NSString *arg(NSString *key, NSString *def) {
    NSString *v = Args[key];
    return v.length ? v : def;
}

static void waitUntil(BOOL (^cond)(void), NSTimeInterval timeout) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while (!cond() && [deadline timeIntervalSinceNow] > 0) {
        @autoreleasepool {
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                     beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        }
    }
}

static int connectIfNeeded(void) {
    ZJTKit *k = [ZJTKit shared];
    k.logHandler = ^(NSString *line) { fprintf(stdout, "%s\n", line.UTF8String); };
    if (k.state == ZJTLinkStateReady) return 0;

    NSString *sn = arg(@"sn", nil);
    NSString *pwd = arg(@"pwd", @"12345678");
    [k startScan:sn];
    waitUntil(^BOOL { return k.devices.count > 0; }, 8);
    ZJTDeviceInfo *hit = nil;
    for (ZJTDeviceInfo *d in k.devices) {
        if (!sn.length || [d.name containsString:sn]) { hit = d; break; }
    }
    if (!hit) { fprintf(stderr, "未找到设备 %s\n", sn.UTF8String ?: ""); return 1; }
    fprintf(stdout, "连接 %s (%s)\n", hit.name.UTF8String, hit.serial.UTF8String ?: "-");

    __block BOOL finished = NO;
    [k connect:hit password:pwd completion:^(BOOL ok, NSError *e) {
        finished = YES;
        if (!ok) fprintf(stderr, "连接失败: %s\n", e.localizedDescription.UTF8String);
    }];
    waitUntil(^BOOL { return finished; }, 12);
    return k.state == ZJTLinkStateReady ? 0 : 2;
}

static int runAction(ZJTGateAction a) {
    if (connectIfNeeded() != 0) return 2;
    __block BOOL done = NO; __block BOOL ok = NO;
    [[ZJTKit shared] gateAction:a completion:^(BOOL o, NSError *e) {
        ok = o; done = YES;
        fprintf(stdout, "%s %s\n", o ? "OK" : "FAIL", e.localizedDescription.UTF8String ?: "");
    }];
    waitUntil(^BOOL { return done; }, 5);
    return ok ? 0 : 3;
}

static NSArray<ZJTRollingSample *> *parseSamples(NSString *spec) {
    NSMutableArray *out = [NSMutableArray array];
    if (!spec.length) return out;
    NSDateFormatter *df = [NSDateFormatter new];
    df.dateFormat = @"HH:mm:ss";
    for (NSString *item in [spec componentsSeparatedByString:@","]) {
        NSArray *kv = [item componentsSeparatedByString:@"@"];
        NSString *code = [kv[0] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (!code.length) continue;
        NSTimeInterval ts = [[NSDate date] timeIntervalSince1970];
        if (kv.count > 1) {
            NSString *tv = kv[1];
            if (tv.length > 8) ts = tv.doubleValue;                  // epoch
            else {
                NSDate *d = [df dateFromString:tv];
                if (d) {
                    NSDateComponents *c = [[NSCalendar currentCalendar] components:
                        (NSCalendarUnitYear|NSCalendarUnitMonth|NSCalendarUnitDay) fromDate:[NSDate date]];
                    NSDateComponents *tc = [[NSCalendar currentCalendar] components:
                        (NSCalendarUnitHour|NSCalendarUnitMinute|NSCalendarUnitSecond) fromDate:d];
                    c.hour = tc.hour; c.minute = tc.minute; c.second = tc.second;
                    ts = [[NSCalendar currentCalendar] dateFromComponents:c].timeIntervalSince1970;
                }
            }
        }
        [out addObject:[ZJTRollingSample sample:code at:ts]];
    }
    return out;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "用法: zjtool <scan|open|close|enter|exit|trigger|apply|send|probe|rec|dump|restore> [--k v ...]\n");
            return 64;
        }
        Args = [NSMutableDictionary dictionary];
        for (int i = 2; i + 1 < argc; i += 2) {
            NSString *k = [@(argv[i]) stringByTrimmingCharactersInSet:
                           [NSCharacterSet characterSetWithCharactersInString:@"-"]];
            Args[k] = @(argv[i + 1]);
        }
        NSString *cmd = @(argv[1]);
        ZJTKit *k = [ZJTKit shared];
        k.logHandler = ^(NSString *line) { fprintf(stdout, "%s\n", line.UTF8String); };

        if ([cmd isEqualToString:@"scan"]) {
            [k startScan:arg(@"filter", nil)];
            waitUntil(^BOOL { return NO; }, [arg(@"seconds", @"6") doubleValue]);
            [k stopScan];
            for (ZJTDeviceInfo *d in k.devices) {
                printf("%-38s rssi=%-4ld sn=%-24s dir=%s\n",
                       d.name.UTF8String, (long)d.rssi,
                       (d.serial ?: @"-").UTF8String, (d.direction ?: @"-").UTF8String);
            }
            return 0;
        }
        if ([cmd isEqualToString:@"open"])    return runAction(ZJTGateActionOpen);
        if ([cmd isEqualToString:@"close"])   return runAction(ZJTGateActionClose);
        if ([cmd isEqualToString:@"enter"])   return runAction(ZJTGateActionEnter);
        if ([cmd isEqualToString:@"exit"])    return runAction(ZJTGateActionExit);

        if ([cmd isEqualToString:@"trigger"]) {
            if (connectIfNeeded() != 0) return 2;
            __block BOOL done = NO;
            [k triggerRecognition:^(BOOL o, NSError *e) {
                done = YES; fprintf(stdout, "%s\n", o ? "OK" : e.localizedDescription.UTF8String);
            }];
            waitUntil(^BOOL { return done; }, 5);
            return 0;
        }

        if ([cmd isEqualToString:@"apply"]) {
            ZJTConfig *c = [k.config copy] ?: [ZJTConfig defaultConfig];
            if (Args[@"baud"])     c.baudRate = [arg(@"baud", nil) integerValue];
            if (Args[@"data"])     c.dataBits = [arg(@"data", nil) integerValue];
            if (Args[@"stop"])     c.stopBits = [arg(@"stop", nil) doubleValue];
            if (Args[@"parity"])   c.parity = (ZJTParity)[arg(@"parity", nil) integerValue];
            if (Args[@"led"])      c.ledType = arg(@"led", nil);
            if (Args[@"rows"])     c.screenRows = [arg(@"rows", nil) integerValue];
            if (Args[@"speed"])    c.scrollSpeed = [arg(@"speed", nil) integerValue];
            if (Args[@"volume"])   c.volume = [arg(@"volume", nil) integerValue];
            if (Args[@"port"])     c.rs485Port = [arg(@"port", nil) integerValue];
            if (Args[@"ip"])       c.ipAddress = arg(@"ip", nil);
            if (Args[@"lane"])     c.laneName = arg(@"lane", nil);
            if (Args[@"province"]) c.province = arg(@"province", nil);
            if (Args[@"city"])     c.city = arg(@"city", nil);
            if (Args[@"protocol"]) c.displayProtocol = [arg(@"protocol", nil) integerValue];

            for (NSString *w in [c validate]) fprintf(stderr, "WARN %s\n", w.UTF8String);
            if (connectIfNeeded() != 0) return 2;
            __block BOOL done = NO;
            [k applyConfig:c completion:^(BOOL o, NSError *e) {
                done = YES;
                fprintf(stdout, "apply %s %s\n", o ? "OK" : "PARTIAL",
                        e.localizedDescription.UTF8String ?: "");
            }];
            waitUntil(^BOOL { return done; }, 30);
            return 0;
        }

        if ([cmd isEqualToString:@"send"]) {
            if (connectIfNeeded() != 0) return 2;
            NSData *f = [ZJTFrame hexToData:arg(@"hex", @"")];
            if (!f) { fprintf(stderr, "hex 非法\n"); return 64; }
            __block BOOL done = NO;
            [k sendRaw:f completion:^(NSData *ack, NSError *e) {
                done = YES;
                fprintf(stdout, "%s %s\n", e ? "FAIL" : "OK", e.localizedDescription.UTF8String ?: "");
            }];
            waitUntil(^BOOL { return done; }, 6);
            return 0;
        }

        if ([cmd isEqualToString:@"probe"]) {
            if (connectIfNeeded() != 0) return 2;
            [k beginProbe];
            [k probeHandshake];
            waitUntil(^BOOL { return NO; }, [arg(@"seconds", @"30") doubleValue]);
            NSString *p = [k endProbeAndExport:arg(@"export", @"profiles")];
            fprintf(stdout, "profile → %s\n", p.UTF8String);
            return 0;
        }

        if ([cmd isEqualToString:@"rec"]) {
            if (connectIfNeeded() != 0) return 2;
            __block BOOL done = NO;
            [k fetchRecords:[arg(@"limit", @"20") integerValue] completion:^(NSArray *rows, NSError *e) {
                done = YES;
                for (NSDictionary *r in rows) printf("%s\n", r.description.UTF8String);
            }];
            waitUntil(^BOOL { return done; }, 8);
            return 0;
        }

        if ([cmd isEqualToString:@"roll"]) {
            NSArray *samples = Args[@"trace"] ? [ZJTRollingSample fromTraceFile:arg(@"trace", nil)]
                                              : parseSamples(arg(@"samples", nil));
            if (samples.count == 0) {
                fprintf(stderr, "无样本：--samples \"12345687@15:43:12,...\" 或 --trace trace.log\n");
                return 64;
            }
            ZJTRollingAnalysis *a = [ZJTRolling analyze:samples];
            printf("样本数 %lu\n模型 %ld  置信度 %.2f\n%s\n",
                   (unsigned long)samples.count, (long)a.kind, a.confidence, a.detail.UTF8String);
            if (a.params.count) printf("参数 %s\n", a.params.description.UTF8String);

            if (Args[@"brute"]) {
                NSMutableArray *tokens = [NSMutableArray array];
                NSString *tk = arg(@"tokens", nil);
                if (tk.length) [tokens addObjectsFromArray:[tk componentsSeparatedByString:@","]];
                for (NSString *k in @[@"sn", @"project", @"deviceno"]) {
                    if (Args[k]) [tokens addObject:Args[k]];
                }
                for (NSString *extra in @[@"QY", @"888888", @"A0622130", @"COPCMD", @"KF", @"22"]) {
                    if (![tokens containsObject:extra]) [tokens addObject:extra];
                }
                NSArray *wins = Args[@"windows"]
                    ? ({ NSMutableArray *m = [NSMutableArray array];
                         for (NSString *w in [arg(@"windows", nil) componentsSeparatedByString:@","])
                             [m addObject:@(w.doubleValue)];
                         m; })
                    : @[@1, @10, @30, @60, @300, @3600];
                NSInteger len = [arg(@"len", @"8") integerValue];
                NSArray *hits = [ZJTRolling bruteHashModel:samples tokens:tokens length:len windows:wins];
                if (hits.count == 0) {
                    printf("哈希模型：未命中（%lu tokens × %lu windows）。下一步走密钥提取或 KeeLoq 表匹配。\n",
                           (unsigned long)tokens.count, (unsigned long)wins.count);
                } else {
                    for (NSDictionary *h in hits) printf("HIT %s\n", h.description.UTF8String);
                    a.params = [hits.firstObject mutableCopy];
                    a.kind = ZJTRollingKindTimeHash;
                    a.confidence = 0.95;
                }
            }

            if (Args[@"predict"]) {
                NSInteger n = [arg(@"predict", @"1") integerValue];
                NSArray *cands = [ZJTRolling expandCandidates:a
                                                       around:[[NSDate date] timeIntervalSince1970]
                                                         span:MAX(n, 1)];
                if (cands.count == 0) {
                    printf("无法预测：缺 secret。先 --brute 命中，或从二进制/内存提取密钥。\n");
                } else {
                    printf("候选码：\n");
                    for (NSString *c in cands) printf("  %s\n", c.UTF8String);
                    if (Args[@"sn"]) {
                        printf("（可用 zjtool send 灌回设备逐条验证）\n");
                    }
                }
            }
            return 0;
        }

        if ([cmd isEqualToString:@"keeloq"]) {
            NSString *plainHex = arg(@"plain", nil), *cipherHex = arg(@"cipher", nil);
            if (!plainHex.length) { fprintf(stderr, "--plain 必填（如 0x12345678）\n"); return 64; }
            uint32_t plain = (uint32_t)strtoul(plainHex.UTF8String, NULL, 0);
            printf("KeeLoq 自检: %s\n", [ZJTRolling keeLoqSelfTest] ? "PASS" : "FAIL");
            if (cipherHex.length) {
                uint32_t cipher = (uint32_t)strtoul(cipherHex.UTF8String, NULL, 0);
                NSMutableArray *cands = [[ZJTRolling keeLoqKeyCandidates] mutableCopy];
                if (Args[@"pwd"]) {
                    [cands insertObject:@([ZJTRolling keeLoqKeyFromPassphrase:arg(@"pwd", nil)]) atIndex:0];
                    printf("口令派生 key: %016llX\n",
                           (unsigned long long)[ZJTRolling keeLoqKeyFromPassphrase:arg(@"pwd", nil)]);
                }
                NSNumber *hit = [ZJTRolling matchKeeLoqKeyForPlain:plain cipher:cipher candidates:cands];
                if (hit) printf("MATCH key = %016llX\n", hit.unsignedLongLongValue);
                else printf("未匹配：密钥不在候选表内，需从固件/内存提取\n");
            } else {
                uint64_t k = Args[@"key"] ? strtoull(arg(@"key", nil).UTF8String, NULL, 0)
                                          : 0x5CEC67A99B3A5E15ULL;
                printf("enc(0x%08X) = 0x%08X\n", plain, [ZJTRolling keeLoqEncrypt:plain key:k]);
                printf("dec(0x%08X) = 0x%08X\n", plain, [ZJTRolling keeLoqDecrypt:plain key:k]);
            }
            return 0;
        }

        if ([cmd isEqualToString:@"dump"] || [cmd isEqualToString:@"restore"]) {
            NSString *path = arg([cmd isEqualToString:@"dump"] ? @"save" : @"load", nil);
            if (!path) { fprintf(stderr, "--save/--load 必填\n"); return 64; }
            if ([cmd isEqualToString:@"dump"]) {
                NSData *d = [NSJSONSerialization dataWithJSONObject:[[ZJTConfig defaultConfig] dictionaryRepresentation]
                                                            options:NSJSONWritingPrettyPrinted error:nil];
                [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                                          withIntermediateDirectories:YES attributes:nil error:nil];
                [d writeToFile:path atomically:YES];
                fprintf(stdout, "saved → %s\n", path.UTF8String);
            } else {
                NSDictionary *dict = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path]
                                                                    options:0 error:nil];
                ZJTConfig *c = [ZJTConfig configWithDictionary:dict];
                if (connectIfNeeded() != 0) return 2;
                __block BOOL done = NO;
                [k applyConfig:c completion:^(BOOL o, NSError *e) { done = YES; }];
                waitUntil(^BOOL { return done; }, 30);
                fprintf(stdout, "restored\n");
            }
            return 0;
        }

        fprintf(stderr, "未知命令: %s\n", cmd.UTF8String);
        return 64;
    }
}
