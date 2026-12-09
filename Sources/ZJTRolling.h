//
//  ZJTRolling.h — 滚动密码（rolling code）分析 / 预测 / 密钥恢复
//
//  用途：设备每次连接下发的一次性口令（或遥控器跳码）不是固定串，
//  本模块负责判定它属于哪一族模型，并在能恢复密钥的情况下预测下一个有效码。
//
//  三类可行路径（按命中率排序）：
//    ① 弱算法拟合：LCG / 计数器明文 / 哈希截断 —— 可直接外推
//    ② 密钥提取：口令当密钥 / 二进制常量 / 内存 dump —— 恢复后任意时刻可算
//    ③ 在线验证：把候选码灌回 BLE，用 ACK 做判别式
//
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, ZJTRollingKind) {
    ZJTRollingKindUnknown   = 0,
    ZJTRollingKindFixed     = 1,   // 每次都一样：固定码
    ZJTRollingKindCounter   = 2,   // f(secret, counter)
    ZJTRollingKindTimeHash  = 3,   // f(secret, floor(t/W))
    ZJTRollingKindChallenge = 4,   // f(secret, nonce)，须先拿 nonce
    ZJTRollingKindLCG       = 5,   // 线性同余，可解
    ZJTRollingKindKeeLoq    = 6,   // HCS301 系列跳码
};

@interface ZJTRollingSample : NSObject
@property (nonatomic, copy)   NSString *code;        // 口令原文或 hex
@property (nonatomic, assign) NSTimeInterval timestamp;
@property (nonatomic, assign) uint64_t counter;      // 若已知计数
@property (nonatomic, copy, nullable) NSString *nonceHex;
+ (instancetype)sample:(NSString *)code at:(NSTimeInterval)t;
+ (NSArray<ZJTRollingSample *> *)fromTraceFile:(NSString *)path;
@end

@interface ZJTRollingAnalysis : NSObject
@property (nonatomic, assign) ZJTRollingKind kind;
@property (nonatomic, assign) double confidence;      // 0~1
@property (nonatomic, copy)   NSString *detail;
@property (nonatomic, strong) NSDictionary *params;   // window/hash/template/secret/lcg
@end

@interface ZJTRolling : NSObject

#pragma mark 识别
/// 结构分析：等长数字码、差分、二阶差分、时间相关性
+ (ZJTRollingAnalysis *)analyze:(NSArray<ZJTRollingSample *> *)samples;

#pragma mark 预测
/// 仅在 kind=LCG / Fixed 或 params 里已恢复 secret 时可给出
+ (nullable NSString *)predictNext:(ZJTRollingAnalysis *)a at:(NSTimeInterval)t;

#pragma mark ① 弱算法拟合（无密钥搜索）
/// 在 tokens × windows × hashes × templates 里搜索能同时命中全部样本的构造
+ (NSArray<NSDictionary *> *)bruteHashModel:(NSArray<ZJTRollingSample *> *)samples
                                     tokens:(NSArray<NSString *> *)tokens
                                     length:(NSInteger)len
                                    windows:(NSArray<NSNumber *> *)windows;

/// 三个连续样本解 a,c,m
+ (BOOL)fitLCG:(NSArray<NSNumber *> *)codes modulus:(int64_t)m out:(int64_t[_Nonnull 3])acm;

#pragma mark ② KeeLoq（HCS301）
+ (uint32_t)keeLoqEncrypt:(uint32_t)data key:(uint64_t)key;
+ (uint32_t)keeLoqDecrypt:(uint32_t)data key:(uint64_t)key;
/// 把 ASCII 口令展开成 64-bit 密钥（设备常把 8 字符口令直接当 key）
+ (uint64_t)keeLoqKeyFromPassphrase:(NSString *)pwd;
/// 内置弱密钥 / 出厂密钥候选表
+ (NSArray<NSNumber *> *)keeLoqKeyCandidates;
/// 用候选密钥逐条验证已知 明文→密文 对
+ (nullable NSNumber *)matchKeeLoqKeyForPlain:(uint32_t)plain
                                       cipher:(uint32_t)cipher
                                   candidates:(nullable NSArray<NSNumber *> *)candidates;
/// 加解密互逆自检
+ (BOOL)keeLoqSelfTest;

#pragma mark ③ 在线判别
/// 生成 n 个候选码（用于灌回 BLE 逐个试）
+ (NSArray<NSString *> *)expandCandidates:(ZJTRollingAnalysis *)a around:(NSTimeInterval)t span:(NSInteger)span;
@end

NS_ASSUME_NONNULL_END
