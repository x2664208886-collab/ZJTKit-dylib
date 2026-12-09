//
//  ZJTFrame.m — 帧构造 / 校验算法族 / 候选帧穷举
//
//  帧布局（占位，可被 profiles/ZJT.json 覆盖）：
//      [HDR(2)] [CMD(1)] [LEN(1)] [PAYLOAD(LEN)] [CHK(1|2)]
//  命令字同样是占位：真实值由 -beginProbe 抓包后写入 profile 并调用
//  +setCommandMap: 覆盖。任何"写死命令字"的实现都只对某一固件批次成立。
//
#import "ZJTKit.h"

static NSData *gHeader = nil;                 // 默认 AA 55
static NSDictionary<NSString *, NSNumber *> *gCmdMap = nil;

@implementation ZJTFrame

+ (void)load {
    if (!gHeader) gHeader = [self hexToData:@"AA55"];
}

+ (void)setHeaderHex:(NSString *)hex { gHeader = [self hexToData:hex] ?: gHeader; }
+ (void)setCommandMap:(NSDictionary<NSString *, NSNumber *> *)map { gCmdMap = map; }

+ (uint8_t)cmdFor:(NSString *)name fallback:(uint8_t)fb {
    NSNumber *n = gCmdMap[name];
    return n ? n.unsignedCharValue : fb;
}

#pragma mark - 构造

+ (NSData *)frameWithCmd:(uint8_t)cmd payload:(NSData *)payload
                checksum:(ZJTChecksumType)type {
    NSMutableData *d = [NSMutableData dataWithData:gHeader ?: [NSData dataWithBytes:"\xAA\x55" length:2]];
    [d appendBytes:&cmd length:1];
    uint8_t len = (uint8_t)MIN(payload.length, 255);
    [d appendBytes:&len length:1];
    if (len) [d appendData:[payload subdataWithRange:NSMakeRange(0, len)]];

    switch (type) {
        case ZJTChecksumNone: break;
        case ZJTChecksumSum8: {
            uint8_t s = 0; const uint8_t *p = d.bytes;
            for (NSUInteger i = 0; i < d.length; i++) s += p[i];
            [d appendBytes:&s length:1];
            break;
        }
        case ZJTChecksumXor8: {
            uint8_t x = 0; const uint8_t *p = d.bytes;
            for (NSUInteger i = 0; i < d.length; i++) x ^= p[i];
            [d appendBytes:&x length:1];
            break;
        }
        case ZJTChecksumCRC16Modbus: {
            uint16_t c = [self crc16Modbus:d];
            uint8_t b[2] = { (uint8_t)(c & 0xFF), (uint8_t)(c >> 8) };  // 小端
            [d appendBytes:b length:2];
            break;
        }
        case ZJTChecksumCRC16CCITT: {
            uint16_t c = [self crc16CCITT:d];
            uint8_t b[2] = { (uint8_t)(c >> 8), (uint8_t)(c & 0xFF) };  // 大端
            [d appendBytes:b length:2];
            break;
        }
    }
    return d;
}

+ (NSArray<NSData *> *)candidateFramesWithCmd:(uint8_t)cmd payload:(NSData *)payload {
    NSMutableArray *a = [NSMutableArray array];
    for (ZJTChecksumType t = ZJTChecksumNone; t <= ZJTChecksumCRC16CCITT; t++) {
        [a addObject:[self frameWithCmd:cmd payload:payload checksum:t]];
    }
    return a;
}

#pragma mark - 校验

+ (uint16_t)crc16Modbus:(NSData *)data {
    uint16_t crc = 0xFFFF;
    const uint8_t *p = data.bytes;
    for (NSUInteger i = 0; i < data.length; i++) {
        crc ^= p[i];
        for (int j = 0; j < 8; j++)
            crc = (crc & 1) ? (crc >> 1) ^ 0xA001 : (crc >> 1);
    }
    return crc;
}

+ (uint16_t)crc16CCITT:(NSData *)data {
    uint16_t crc = 0xFFFF;
    const uint8_t *p = data.bytes;
    for (NSUInteger i = 0; i < data.length; i++) {
        crc ^= (uint16_t)p[i] << 8;
        for (int j = 0; j < 8; j++)
            crc = (crc & 0x8000) ? (crc << 1) ^ 0x1021 : (crc << 1);
    }
    return crc;
}

/// 用已知帧反推校验算法（回放/学习阶段调用）
+ (ZJTChecksumType)detectChecksumForFrame:(NSData *)full {
    if (full.length < 5) return ZJTChecksumNone;
    NSData *body = [full subdataWithRange:NSMakeRange(0, full.length - 1)];
    uint8_t tail1 = ((const uint8_t *)full.bytes)[full.length - 1];
    uint8_t s = 0; const uint8_t *p = body.bytes;
    for (NSUInteger i = 0; i < body.length; i++) s += p[i];
    if (s == tail1) return ZJTChecksumSum8;
    uint8_t x = 0; for (NSUInteger i = 0; i < body.length; i++) x ^= p[i];
    if (x == tail1) return ZJTChecksumXor8;
    if (full.length >= 6) {
        NSData *b2 = [full subdataWithRange:NSMakeRange(0, full.length - 2)];
        uint16_t lo = ((const uint8_t *)full.bytes)[full.length - 2];
        uint16_t hi = ((const uint8_t *)full.bytes)[full.length - 1];
        if ([self crc16Modbus:b2] == (uint16_t)(lo | (hi << 8))) return ZJTChecksumCRC16Modbus;
        if ([self crc16CCITT:b2]  == (uint16_t)((lo << 8) | hi)) return ZJTChecksumCRC16CCITT;
    }
    return ZJTChecksumNone;
}

#pragma mark - TLV 载荷编码（配置类指令用）

/// 简易 TLV：type(1) len(1) value(n)。真实固件若为定长字段表，
/// 在 profile 里给出 fieldMap 后由 ZJTDeviceManager 走定长编码。
+ (NSData *)tlvWithPairs:(NSArray<NSArray *> *)pairs {
    NSMutableData *d = [NSMutableData data];
    for (NSArray *kv in pairs) {
        uint8_t t = [kv[0] unsignedCharValue];
        NSData *v = kv[1];
        uint8_t l = (uint8_t)MIN(v.length, 255);
        [d appendBytes:&t length:1];
        [d appendBytes:&l length:1];
        [d appendData:[v subdataWithRange:NSMakeRange(0, l)]];
    }
    return d;
}

+ (NSData *)u8:(uint8_t)v  { return [NSData dataWithBytes:&v length:1]; }
+ (NSData *)u16:(uint16_t)v{ uint8_t b[2] = { (uint8_t)(v >> 8), (uint8_t)v }; return [NSData dataWithBytes:b length:2]; }
+ (NSData *)u32:(uint32_t)v{ uint8_t b[4] = { (uint8_t)(v>>24),(uint8_t)(v>>16),(uint8_t)(v>>8),(uint8_t)v }; return [NSData dataWithBytes:b length:4]; }
+ (NSData *)string:(NSString *)s { return [s dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data]; }

#pragma mark - Hex

+ (NSData *)hexToData:(NSString *)hex {
    NSMutableString *s = [hex mutableCopy];
    [s replaceOccurrencesOfString:@" " withString:@"" options:0 range:NSMakeRange(0, s.length)];
    [s replaceOccurrencesOfString:@"0x" withString:@"" options:NSCaseInsensitiveSearch
                         range:NSMakeRange(0, s.length)];
    if (s.length % 2) return nil;
    NSMutableData *d = [NSMutableData dataWithCapacity:s.length / 2];
    for (NSUInteger i = 0; i < s.length; i += 2) {
        unsigned int b = 0;
        if (![[NSScanner scannerWithString:[s substringWithRange:NSMakeRange(i, 2)]] scanHexInt:&b])
            return nil;
        uint8_t v = (uint8_t)b;
        [d appendBytes:&v length:1];
    }
    return d;
}

+ (NSString *)dataToHex:(NSData *)data {
    const uint8_t *p = data.bytes;
    NSMutableString *s = [NSMutableString stringWithCapacity:data.length * 3];
    for (NSUInteger i = 0; i < data.length; i++) {
        [s appendFormat:@"%02X", p[i]];
        if (i + 1 < data.length) [s appendString:@" "];
    }
    return s;
}
@end
