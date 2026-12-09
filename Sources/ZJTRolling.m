//
//  ZJTRolling.m — 滚动密码分析 / 预测 / KeeLoq
//
#import "ZJTRolling.h"
#import <CommonCrypto/CommonCrypto.h>

#pragma mark - 前向声明（同文件内私有方法）

@interface ZJTRollingSample (Private)
+ (nullable NSData *)hexData:(NSString *)hex;
+ (nullable NSString *)asciiDigitsIn:(NSData *)d;
@end

@interface ZJTRolling (Private)
+ (int64_t)modInverse:(int64_t)a mod:(int64_t)m;
+ (NSString *)normalize:(NSString *)code length:(NSInteger)len;
+ (NSString *)digest:(NSString *)src hash:(NSString *)h trunc:(NSInteger)trunc length:(NSInteger)len;
@end

#pragma mark - 样本

@implementation ZJTRollingSample
+ (instancetype)sample:(NSString *)code at:(NSTimeInterval)t {
    ZJTRollingSample *s = [ZJTRollingSample new];
    s.code = code; s.timestamp = t;
    return s;
}

+ (NSArray<ZJTRollingSample *> *)fromTraceFile:(NSString *)path {
    NSString *txt = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    if (!txt.length) return @[];
    NSMutableArray *out = [NSMutableArray array];
    NSDateFormatter *df = [NSDateFormatter new];
    df.dateFormat = @"HH:mm:ss.SSS";
    NSDate *today = [NSDate date];

    for (NSString *line in [txt componentsSeparatedByString:@"\n"]) {
        if ([line rangeOfString:@"TX "].location == NSNotFound) continue;
        // 取行尾 hex
        NSArray *parts = [line componentsSeparatedByString:@" "];
        NSMutableString *hex = [NSMutableString string];
        for (NSString *p in parts) {
            if (p.length == 2 && [p rangeOfCharacterFromSet:
                [[NSCharacterSet characterSetWithCharactersInString:@"0123456789ABCDEFabcdef"] invertedSet]].location == NSNotFound)
                [hex appendString:p];
        }
        NSData *d = [self hexData:hex];
        if (!d) continue;
        NSString *code = [self asciiDigitsIn:d];
        if (!code) continue;
        // 时间戳：行首 [HH:mm:ss.SSS]
        NSTimeInterval ts = [[NSDate date] timeIntervalSince1970];
        NSRange r = [line rangeOfString:@"["];
        if (r.location != NSNotFound) {
            NSString *t = [line substringWithRange:NSMakeRange(r.location + 1, MIN(12, line.length - r.location - 1))];
            NSDate *parsed = [df dateFromString:t];
            if (parsed) {
                NSDateComponents *c = [[NSCalendar currentCalendar]
                    components:(NSCalendarUnitYear|NSCalendarUnitMonth|NSCalendarUnitDay) fromDate:today];
                NSDateComponents *tc = [[NSCalendar currentCalendar]
                    components:(NSCalendarUnitHour|NSCalendarUnitMinute|NSCalendarUnitSecond) fromDate:parsed];
                c.hour = tc.hour; c.minute = tc.minute; c.second = tc.second;
                ts = [[NSCalendar currentCalendar] dateFromComponents:c].timeIntervalSince1970;
            }
        }
        [out addObject:[self sample:code at:ts]];
    }
    return out;
}

+ (nullable NSData *)hexData:(NSString *)hex {
    if (hex.length < 2 || hex.length % 2) return nil;
    NSMutableData *d = [NSMutableData data];
    for (NSUInteger i = 0; i < hex.length; i += 2) {
        unsigned int b;
        if (![[NSScanner scannerWithString:[hex substringWithRange:NSMakeRange(i, 2)]] scanHexInt:&b]) return nil;
        uint8_t v = (uint8_t)b; [d appendBytes:&v length:1];
    }
    return d;
}

/// 从原始帧里抽出连续 ASCII 数字串（长度 ≥ 5），即候选口令
+ (nullable NSString *)asciiDigitsIn:(NSData *)d {
    const uint8_t *p = d.bytes;
    NSMutableString *cur = [NSMutableString string];
    for (NSUInteger i = 0; i < d.length; i++) {
        if (p[i] >= '0' && p[i] <= '9') [cur appendFormat:@"%c", p[i]];
        else { if (cur.length >= 5) return cur; [cur setString:@""]; }
    }
    return cur.length >= 5 ? cur : nil;
}
@end

#pragma mark - 分析结果

@implementation ZJTRollingAnalysis
- (NSString *)description {
    return [NSString stringWithFormat:@"kind=%ld conf=%.2f %@ %@",
            (long)self.kind, self.confidence, self.detail, self.params ?: @{}];
}
@end

#pragma mark - 主逻辑

@implementation ZJTRolling

#pragma mark 结构分析

+ (ZJTRollingAnalysis *)analyze:(NSArray<ZJTRollingSample *> *)samples {
    ZJTRollingAnalysis *a = [ZJTRollingAnalysis new];
    a.kind = ZJTRollingKindUnknown; a.confidence = 0; a.detail = @"样本不足";
    if (samples.count == 0) return a;

    NSMutableArray<NSNumber *> *nums = [NSMutableArray array];
    BOOL allDigits = YES;
    for (ZJTRollingSample *s in samples) {
        if ([s.code rangeOfCharacterFromSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]].location != NSNotFound) {
            allDigits = NO; break;
        }
        [nums addObject:@([s.code longLongValue])];
    }

    // 固定码
    NSMutableSet *uniq = [NSMutableSet set];
    for (ZJTRollingSample *s in samples) [uniq addObject:s.code];
    if (uniq.count == 1) {
        a.kind = ZJTRollingKindFixed; a.confidence = 1.0;
        a.detail = @"所有样本相同：固定码，不存在滚动";
        return a;
    }

    if (!allDigits) {
        a.kind = ZJTRollingKindKeeLoq; a.confidence = 0.4;
        a.detail = @"非纯数字码，疑似二进制跳码（HCS301 类），走 KeeLoq 密钥匹配";
        return a;
    }

    // 差分 / 二阶差分 → LCG 或计数器
    if (nums.count >= 3) {
        int64_t d1 = nums[1].longLongValue - nums[0].longLongValue;
        int64_t d2 = nums[2].longLongValue - nums[1].longLongValue;
        if (d1 != d2) {
            BOOL secondEqual = YES;
            int64_t prevD = d1;
            for (NSUInteger i = 2; i < nums.count; i++) {
                int64_t d = nums[i].longLongValue - nums[i - 1].longLongValue;
                if (d - prevD != d2 - d1) { secondEqual = NO; break; }
                prevD = d;
            }
            if (secondEqual) {
                int64_t m = (int64_t)pow(10, [samples.lastObject.code length]);
                int64_t acm[3];
                if ([self fitLCG:nums modulus:m out:acm]) {
                    a.kind = ZJTRollingKindLCG; a.confidence = 0.9;
                    a.params = @{@"a": @(acm[0]), @"c": @(acm[1]), @"m": @(acm[2]),
                                 @"last": nums.lastObject};
                    a.detail = [NSString stringWithFormat:@"二阶差分恒定 → LCG (a=%lld c=%lld m=%lld)",
                                acm[0], acm[1], acm[2]];
                    return a;
                }
            }
        } else {
            a.kind = ZJTRollingKindCounter; a.confidence = 0.7;
            a.params = @{@"step": @(d1), @"last": nums.lastObject, @"unknown": @"secret"};
            a.detail = @"等差递增 → 计数器型，缺 secret 无法外推，需提取密钥";
            return a;
        }
    }

    // 同一时刻多个码 → 挑战应答
    NSMutableDictionary *byTime = [NSMutableDictionary dictionary];
    for (ZJTRollingSample *s in samples) {
        NSString *k = [NSString stringWithFormat:@"%.0f", floor(s.timestamp / 30.0)];
        NSMutableSet *set = byTime[k] ?: [NSMutableSet set];
        [set addObject:s.code]; byTime[k] = set;
    }
    for (NSString *k in byTime) {
        if ([byTime[k] count] > 1) {
            a.kind = ZJTRollingKindChallenge; a.confidence = 0.75;
            a.detail = @"同一时间窗内出现多个不同码 → 挑战应答（依赖 nonce），须抓 nonce 对";
            return a;
        }
    }

    // 时间相关 | 无序变化
    a.kind = ZJTRollingKindTimeHash; a.confidence = 0.35;
    a.detail = @"码随时序变化但非线性：优先做强口令模型搜索（bruteHashModel），再考虑提密钥";
    return a;
}

#pragma mark LCG

+ (BOOL)fitLCG:(NSArray<NSNumber *> *)codes modulus:(int64_t)m out:(int64_t[_Nonnull 3])acm {
    if (codes.count < 3 || m <= 1) return NO;
    int64_t x1 = codes[0].longLongValue, x2 = codes[1].longLongValue, x3 = codes[2].longLongValue;
    int64_t d1 = (x2 - x1) % m, d2 = (x3 - x2) % m;
    // a = d2 * d1^-1 mod m
    int64_t inv = [self modInverse:d1 mod:m];
    if (inv == 0) return NO;
    int64_t a = ((d2 % m) * (inv % m)) % m;
    if (a < 0) a += m;
    int64_t c = ((x2 - a * x1) % m + m) % m;
    // 验证全部样本
    int64_t x = x1;
    for (NSUInteger i = 1; i < codes.count; i++) {
        x = (a * x + c) % m;
        if (x != codes[i].longLongValue) return NO;
    }
    acm[0] = a; acm[1] = c; acm[2] = m;
    return YES;
}

+ (int64_t)modInverse:(int64_t)a mod:(int64_t)m {
    int64_t t = 0, newT = 1, r = m, newR = ((a % m) + m) % m;
    while (newR != 0) {
        int64_t q = r / newR;
        int64_t tmp = t - q * newT; t = newT; newT = tmp;
        tmp = r - q * newR; r = newR; newR = tmp;
    }
    if (r > 1) return 0;
    return ((t % m) + m) % m;
}

#pragma mark 预测

+ (NSString *)predictNext:(ZJTRollingAnalysis *)a at:(NSTimeInterval)t {
    if (a.kind == ZJTRollingKindFixed) return nil;   // 无需预测，直接用原码
    if (a.kind == ZJTRollingKindLCG) {
        int64_t A = [a.params[@"a"] longLongValue], C = [a.params[@"c"] longLongValue];
        int64_t M = [a.params[@"m"] longLongValue], x = [a.params[@"last"] longLongValue];
        int64_t nx = (A * x + C) % M;
        NSInteger len = MAX((NSInteger)lround(log10((double)M)), 1);
        return [NSString stringWithFormat:@"%0*lld", (int)len, (long long)nx];
    }
    NSString *secret = a.params[@"secret"];
    NSString *tpl = a.params[@"template"];
    NSNumber *win = a.params[@"window"] ?: @30;
    NSString *hashName = a.params[@"hash"] ?: @"md5";
    NSInteger trunc = [a.params[@"trunc"] integerValue];
    NSInteger len = [a.params[@"len"] integerValue] ?: 8;
    if (!secret.length || !tpl.length) return nil;

    int64_t v = (int64_t)floor(t / win.doubleValue);
    NSString *s = [tpl stringByReplacingOccurrencesOfString:@"{tok}" withString:secret];
    s = [s stringByReplacingOccurrencesOfString:@"{v}" withString:[NSString stringWithFormat:@"%lld", v]];
    return [self digest:s hash:hashName trunc:trunc length:len];
}

#pragma mark 弱口令模型搜索

+ (NSArray<NSDictionary *> *)bruteHashModel:(NSArray<ZJTRollingSample *> *)samples
                                     tokens:(NSArray<NSString *> *)tokens
                                     length:(NSInteger)len
                                    windows:(NSArray<NSNumber *> *)windows {
    if (samples.count < 2) return @[];
    NSArray *hashes = @[@"md5", @"sha1", @"sha256"];
    NSArray *tpls = @[ @"{tok}{v}", @"{v}{tok}", @"{tok}:{v}", @"{tok}-{v}",
                       @"{tok}{v}{tok}", @"{v}", @"{tok}" ];
    NSMutableArray *hits = [NSMutableArray array];
    ZJTRollingSample *s0 = samples[0];
    NSString *want0 = [self normalize:s0.code length:len];

    for (NSString *tok in tokens) {
        for (NSNumber *w in windows) {
            for (NSString *tpl in tpls) {
                for (NSString *h in hashes) {
                    for (NSInteger trunc = 0; trunc <= 3; trunc++) {
                        int64_t v = (int64_t)floor(s0.timestamp / w.doubleValue);
                        NSString *src = [tpl stringByReplacingOccurrencesOfString:@"{tok}" withString:tok ?: @""];
                        src = [src stringByReplacingOccurrencesOfString:@"{v}"
                                                            withString:[NSString stringWithFormat:@"%lld", v]];
                        NSString *c0 = [self digest:src hash:h trunc:trunc length:len];
                        if (![c0 isEqualToString:want0]) continue;

                        BOOL allOK = YES;
                        for (ZJTRollingSample *s in samples) {
                            int64_t vv = (int64_t)floor(s.timestamp / w.doubleValue);
                            NSString *src2 = [tpl stringByReplacingOccurrencesOfString:@"{tok}" withString:tok ?: @""];
                            src2 = [src2 stringByReplacingOccurrencesOfString:@"{v}"
                                                                   withString:[NSString stringWithFormat:@"%lld", vv]];
                            NSString *c = [self digest:src2 hash:h trunc:trunc length:len];
                            if (![c isEqualToString:[self normalize:s.code length:len]]) { allOK = NO; break; }
                        }
                        if (allOK) {
                            [hits addObject:@{@"token": tok, @"window": w, @"template": tpl,
                                              @"hash": h, @"trunc": @(trunc), @"len": @(len),
                                              @"confidence": @0.95}];
                        }
                    }
                }
            }
        }
    }
    return hits;
}

+ (NSString *)normalize:(NSString *)code length:(NSInteger)len {
    NSString *d = [code stringByTrimmingCharactersInSet:
                   [[NSCharacterSet decimalDigitCharacterSet] invertedSet]];
    if (d.length >= len && len > 0) d = [d substringFromIndex:d.length - len];
    while (len > 0 && d.length < len) d = [@"0" stringByAppendingString:d];
    return d;
}

/// trunc: 0=hex 前 len 位数字, 1=hex 后 len 位, 2=大整数 mod 10^len, 3=逐字节 %10 拼接
+ (NSString *)digest:(NSString *)src hash:(NSString *)h trunc:(NSInteger)trunc length:(NSInteger)len {
    NSData *in = [src dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char d[CC_SHA256_DIGEST_LENGTH];
    NSUInteger n = 0;
    if ([h isEqualToString:@"md5"])       { CC_MD5(in.bytes, (CC_LONG)in.length, d); n = 16; }
    else if ([h isEqualToString:@"sha1"]) { CC_SHA1(in.bytes, (CC_LONG)in.length, d); n = 20; }
    else                                  { CC_SHA256(in.bytes, (CC_LONG)in.length, d); n = 32; }

    NSMutableString *hex = [NSMutableString string];
    for (NSUInteger i = 0; i < n; i++) [hex appendFormat:@"%02x", d[i]];

    if (trunc == 0 || trunc == 1) {
        NSMutableString *digits = [NSMutableString string];
        for (NSUInteger i = 0; i < hex.length; i++) {
            unichar c = [hex characterAtIndex:i];
            if (c >= '0' && c <= '9') [digits appendFormat:@"%C", c];
        }
        if (digits.length >= len && len > 0)
            return trunc == 0 ? [digits substringToIndex:len]
                              : [digits substringFromIndex:digits.length - len];
        return [self normalize:digits length:len];
    }
    if (trunc == 2) {
        __int128 v = 0; int64_t mod = 1;
        for (NSInteger i = 0; i < len; i++) mod *= 10;
        for (NSUInteger i = 0; i < n; i++) v = (v * 256 + d[i]) % mod;
        return [NSString stringWithFormat:@"%0*lld", (int)len, (long long)v];
    }
    // trunc == 3
    NSMutableString *s = [NSMutableString string];
    for (NSUInteger i = 0; i < n && (NSInteger)s.length < len; i++)
        [s appendFormat:@"%d", d[i] % 10];
    return s.length >= len ? [s substringToIndex:len] : [self normalize:s length:len];
}

#pragma mark KeeLoq（HCS301）

static const uint32_t kNLF = 0x3A5C742E;

static inline uint32_t keeloqIdx(uint32_t d) {
    return ((d >> 31) & 1) | (((d >> 26) & 1) << 1) | (((d >> 20) & 1) << 2)
         | (((d >> 9) & 1) << 3) | (((d >> 1) & 1) << 4);
}

+ (uint32_t)keeLoqEncrypt:(uint32_t)data key:(uint64_t)key {
    for (int i = 0; i < 528; i++) {
        uint32_t nlf = (kNLF >> keeloqIdx(data)) & 1;
        uint32_t t = nlf ^ (data & 1) ^ (uint32_t)((key >> (i & 63)) & 1);
        data = (data >> 1) | (t << 31);
    }
    return data;
}

+ (uint32_t)keeLoqDecrypt:(uint32_t)data key:(uint64_t)key {
    for (int i = 527; i >= 0; i--) {
        uint32_t prev = data << 1;
        uint32_t nlf = (kNLF >> keeloqIdx(prev)) & 1;
        uint32_t bit0 = (data >> 31) ^ nlf ^ (uint32_t)((key >> (i & 63)) & 1);
        data = prev | (bit0 & 1);
    }
    return data;
}

+ (uint64_t)keeLoqKeyFromPassphrase:(NSString *)pwd {
    uint8_t b[8] = {0};
    NSData *d = [pwd dataUsingEncoding:NSUTF8StringEncoding];
    memcpy(b, d.bytes, MIN(d.length, 8));
    uint64_t k = 0;
    for (int i = 0; i < 8; i++) k = (k << 8) | b[i];
    return k;
}

+ (NSArray<NSNumber *> *)keeLoqKeyCandidates {
    return @[ @0x0000000000000000ULL, @0xFFFFFFFFFFFFFFFFULL,
              @0x0123456789ABCDEFULL, @0x123456789ABCDEF0ULL,
              @0x5CEC67A99B3A5E15ULL, @0xDEADBEEFCAFEBABEULL,
              @0x8888888888888888ULL, @0x3141592653589793ULL ];
}

+ (NSNumber *)matchKeeLoqKeyForPlain:(uint32_t)plain cipher:(uint32_t)cipher
                          candidates:(NSArray<NSNumber *> *)candidates {
    if (!candidates) candidates = [self keeLoqKeyCandidates];
    for (NSNumber *k in candidates) {
        if ([self keeLoqEncrypt:plain key:k.unsignedLongLongValue] == cipher) return k;
    }
    return nil;
}

+ (BOOL)keeLoqSelfTest {
    uint32_t p = 0x12345678;
    uint64_t k = 0x5CEC67A99B3A5E15ULL;
    return [self keeLoqDecrypt:[self keeLoqEncrypt:p key:k] key:k] == p;
}

#pragma mark 候选展开（在线判别）

+ (NSArray<NSString *> *)expandCandidates:(ZJTRollingAnalysis *)a
                                   around:(NSTimeInterval)t span:(NSInteger)span {
    NSMutableArray *out = [NSMutableArray array];
    if (a.kind == ZJTRollingKindLCG) {
        int64_t A = [a.params[@"a"] longLongValue], C = [a.params[@"c"] longLongValue];
        int64_t M = [a.params[@"m"] longLongValue], x = [a.params[@"last"] longLongValue];
        NSInteger len = (NSInteger)lround(log10((double)M));
        for (NSInteger i = 0; i < MAX(span, 1); i++) {
            x = (A * x + C) % M;
            [out addObject:[NSString stringWithFormat:@"%0*lld", (int)len, (long long)x]];
        }
        return out;
    }
    NSString *secret = a.params[@"secret"], *tpl = a.params[@"template"];
    NSNumber *win = a.params[@"window"] ?: @30;
    if (secret.length && tpl.length) {
        for (NSInteger i = -span; i <= span; i++) {
            NSTimeInterval tt = t + i * win.doubleValue;
            NSString *c = [self predictNext:a at:tt];
            if (c) [out addObject:c];
        }
    }
    return out;
}

@end
