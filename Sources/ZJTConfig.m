//
//  ZJTConfig.m — 配置模型 / 序列号解析 / 校验 / 持久化
//
#import "ZJTKit.h"

#pragma mark - ZJTDeviceInfo

@implementation ZJTDeviceInfo

+ (instancetype)infoFromPeripheralName:(NSString *)name
                            identifier:(NSString *)ident
                                  rssi:(NSInteger)rssi {
    ZJTDeviceInfo *i = [ZJTDeviceInfo new];
    i.name = name ?: @"";
    i.identifier = ident ?: @"";
    i.rssi = rssi;

    // "COPCMD-E10-LS26030038(出入口)" → serial + direction
    NSRange lp = [i.name rangeOfString:@"("];
    NSRange rp = [i.name rangeOfString:@")"];
    NSString *serial = i.name;
    if (lp.location != NSNotFound) {
        serial = [i.name substringToIndex:lp.location];
        if (rp.location != NSNotFound && rp.location > lp.location) {
            i.direction = [i.name substringWithRange:NSMakeRange(lp.location + 1,
                                                                 rp.location - lp.location - 1)];
        }
    }
    i.serial = [serial stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];

    NSDictionary *p = [self parseSerial:i.serial];
    i.vendorCode = p[@"vendorCode"];
    i.model      = p[@"model"];
    i.batch      = p[@"batch"];
    i.deviceNo   = p[@"seq"];
    if (i.deviceNo.length) i.bleName = [NSString stringWithFormat:@"@QY%@", i.deviceNo];
    return i;
}

/// 命名规则：PRODUCT-PLATFORM-VENDOR + BATCH(4) + SEQ(n) + [XY]
/// 注意：SEQ 位宽不统一（截图实测 4 位与 5 位并存），解析带 ambiguous 标记。
+ (NSDictionary *)parseSerial:(NSString *)serial {
    if (serial.length == 0) return @{};
    static NSRegularExpression *re;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        re = [NSRegularExpression regularExpressionWithPattern:
              @"^([A-Z]{2,6})-([A-Z0-9]{1,4})-([A-Z]{2})(\\d{4})(\\d{1,6})(XY)?$"
                                                      options:0 error:nil];
    });
    NSTextCheckingResult *m = [re firstMatchInString:serial options:0
                                               range:NSMakeRange(0, serial.length)];
    if (!m) return @{@"raw": serial, @"ambiguous": @YES};
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"product"]    = [serial substringWithRange:[m rangeAtIndex:1]];
    d[@"platform"]   = [serial substringWithRange:[m rangeAtIndex:2]];
    d[@"vendorCode"] = [serial substringWithRange:[m rangeAtIndex:3]];
    d[@"batch"]      = [serial substringWithRange:[m rangeAtIndex:4]];  // 26 年 03 月
    d[@"seq"]        = [serial substringWithRange:[m rangeAtIndex:5]];
    d[@"raw"]        = serial;
    if ([m rangeAtIndex:6].location != NSNotFound) {
        d[@"variant"] = [serial substringWithRange:[m rangeAtIndex:6]];
    }
    // 位宽不一致 → 序号可能被截断，标记以便上层不要用 seq 做唯一键
    if ([d[@"seq"] length] < 4) d[@"ambiguous"] = @YES;
    return d;
}
@end

#pragma mark - ZJTConfig

@implementation ZJTConfig

+ (instancetype)defaultConfig {
    ZJTConfig *c = [ZJTConfig new];
    c.projectId       = @"A0622130";
    c.deviceType      = @"P5 蓝牙相机";
    c.deviceName      = @"出入口";
    c.laneName        = @"出入口";
    c.ipAddress       = @"192.168.0.10";
    c.displayProtocol = 22;
    c.baudRate        = 19200;
    c.dataBits        = 8;
    c.stopBits        = 1.0;
    c.parity          = ZJTParityNone;
    c.rs485Port       = 1;
    c.ledType         = @"KF";
    c.screenRows      = 4;
    c.scrollSpeed     = 30;
    c.volume          = 80;
    c.province        = @"全国";
    c.city            = @"全省";
    c.roi             = CGRectMake(0.05, 0.30, 0.90, 0.45);
    c.advanced        = [NSMutableDictionary dictionary];
    return c;
}

- (id)copyWithZone:(NSZone *)zone {
    ZJTConfig *c = [ZJTConfig new];
    c.projectId = self.projectId; c.deviceType = self.deviceType;
    c.deviceName = self.deviceName; c.laneName = self.laneName;
    c.ipAddress = self.ipAddress; c.displayProtocol = self.displayProtocol;
    c.baudRate = self.baudRate; c.dataBits = self.dataBits;
    c.stopBits = self.stopBits; c.parity = self.parity; c.rs485Port = self.rs485Port;
    c.ledType = self.ledType; c.screenRows = self.screenRows;
    c.scrollSpeed = self.scrollSpeed; c.volume = self.volume;
    c.province = self.province; c.city = self.city; c.roi = self.roi;
    c.advanced = [self.advanced mutableCopy];
    return c;
}

- (void)setSerialForPort:(NSInteger)port baud:(NSInteger)baud
                    data:(NSInteger)data stop:(double)stop parity:(ZJTParity)parity {
    self.rs485Port = port; self.baudRate = baud; self.dataBits = data;
    self.stopBits = stop; self.parity = parity;
}

- (NSArray<NSString *> *)validate {
    NSMutableArray *w = [NSMutableArray array];

    NSArray *bauds = @[@1200,@2400,@4800,@9600,@19200,@38400,@57600,@115200];
    if (![bauds containsObject:@(self.baudRate)])
        [w addObject:[NSString stringWithFormat:@"波特率 %ld 不在常用档位", (long)self.baudRate]];
    if (self.dataBits < 5 || self.dataBits > 8)
        [w addObject:@"数据位必须在 5~8"];
    if (!(self.stopBits == 1.0 || self.stopBits == 1.5 || self.stopBits == 2.0))
        [w addObject:@"停止位必须是 1 / 1.5 / 2"];

    // 关键一致性检查：RS485 挂 LED 屏时 1.5 停止位大概率导致屏不显示
    if (self.stopBits == 1.5)
        [w addObject:@"停止位 1.5 在 RS485 屏显链路上可能导致无显示，建议改 1"];

    if (self.screenRows < 1 || self.screenRows > 8) [w addObject:@"显示屏行数 1~8"];
    if (self.scrollSpeed < 1 || self.scrollSpeed > 100) [w addObject:@"滚动速度 1~100"];
    if (self.volume < 0 || self.volume > 100) [w addObject:@"音量 0~100"];
    if (self.rs485Port != 1 && self.rs485Port != 2) [w addObject:@"485 端口只能是 1 或 2"];
    if (self.ledType.length == 0) [w addObject:@"LED 设备类型不能为空"];

    static NSRegularExpression *ipre;
    static dispatch_once_t o; dispatch_once(&o, ^{
        ipre = [NSRegularExpression regularExpressionWithPattern:
                @"^((25[0-5]|2[0-4]\\d|1\\d\\d|[1-9]?\\d)\\.){3}(25[0-5]|2[0-4]\\d|1\\d\\d|[1-9]?\\d)$"
                                                          options:0 error:nil];
    });
    if ([ipre numberOfMatchesInString:self.ipAddress ?: @"" options:0
                                range:NSMakeRange(0, self.ipAddress.length)] == 0)
        [w addObject:@"IP 格式非法"];

    if (self.displayProtocol <= 0) [w addObject:@"屏显协议号非法"];
    return w;
}

- (NSDictionary *)dictionaryRepresentation {
    return @{ @"projectId": self.projectId ?: @"",
              @"deviceType": self.deviceType ?: @"",
              @"deviceName": self.deviceName ?: @"",
              @"laneName": self.laneName ?: @"",
              @"ipAddress": self.ipAddress ?: @"",
              @"displayProtocol": @(self.displayProtocol),
              @"baudRate": @(self.baudRate), @"dataBits": @(self.dataBits),
              @"stopBits": @(self.stopBits), @"parity": @(self.parity),
              @"rs485Port": @(self.rs485Port),
              @"ledType": self.ledType ?: @"", @"screenRows": @(self.screenRows),
              @"scrollSpeed": @(self.scrollSpeed), @"volume": @(self.volume),
              @"province": self.province ?: @"", @"city": self.city ?: @"",
              @"roi": @[@(self.roi.origin.x), @(self.roi.origin.y),
                       @(self.roi.size.width), @(self.roi.size.height)],
              @"advanced": self.advanced ?: @{} };
}

+ (instancetype)configWithDictionary:(NSDictionary *)d {
    ZJTConfig *c = [self defaultConfig];
    if (![d isKindOfClass:[NSDictionary class]]) return c;
#define PICK(k, sel) if (d[k]) c.sel = d[k]
    PICK(@"projectId", projectId); PICK(@"deviceType", deviceType);
    PICK(@"deviceName", deviceName); PICK(@"laneName", laneName);
    PICK(@"ipAddress", ipAddress); PICK(@"ledType", ledType);
    PICK(@"province", province); PICK(@"city", city);
#undef PICK
    c.displayProtocol = [d[@"displayProtocol"] integerValue] ?: c.displayProtocol;
    c.baudRate    = [d[@"baudRate"] integerValue] ?: c.baudRate;
    c.dataBits    = [d[@"dataBits"] integerValue] ?: c.dataBits;
    c.stopBits    = d[@"stopBits"] ? [d[@"stopBits"] doubleValue] : c.stopBits;
    c.parity      = [d[@"parity"] integerValue];
    c.rs485Port   = [d[@"rs485Port"] integerValue] ?: 1;
    c.screenRows  = [d[@"screenRows"] integerValue] ?: 4;
    c.scrollSpeed = [d[@"scrollSpeed"] integerValue] ?: 30;
    c.volume      = [d[@"volume"] integerValue] ?: 80;
    NSArray *r = d[@"roi"];
    if (r.count == 4) c.roi = CGRectMake([r[0] doubleValue], [r[1] doubleValue],
                                         [r[2] doubleValue], [r[3] doubleValue]);
    if ([d[@"advanced"] isKindOfClass:[NSDictionary class]])
        c.advanced = [d[@"advanced"] mutableCopy];
    return c;
}
@end

#pragma mark - 密码规则（对应 S8 的文案）

@implementation ZJTKit (PasswordRule)

/// 原 App 文案：5~16 位，仅大小写字母与数字。
/// 实测纯数字可通过，这里按"与设备端一致"实现，但额外给出强度告警。
+ (NSString *)passwordRejectReason:(NSString *)pwd {
    if (pwd.length < 5 || pwd.length > 16) return @"长度必须 5~16 位";
    NSCharacterSet *bad = [[NSCharacterSet alphanumericCharacterSet] invertedSet];
    if ([pwd rangeOfCharacterFromSet:bad].location != NSNotFound) return @"不能含特殊符号";
    return nil;
}
+ (BOOL)isPasswordWeak:(NSString *)pwd {
    if ([pwd rangeOfCharacterFromSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]].location
        == NSNotFound) return YES;                          // 纯数字
    if ([pwd isEqualToString:@"12345678"] || [pwd isEqualToString:@"888888"] ||
        [pwd isEqualToString:@"88888888"] || [pwd isEqualToString:@"12345687"]) return YES;
    return NO;
}
@end
