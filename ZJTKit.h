//
//  ZJTKit.h — 本地端闸机控制 dylib 公共契约
//  对应「智能调试宝」全部界面功能，导出 ObjC 类 + C 函数两层 API。
//

#ifndef ZJTKIT_H
#define ZJTKIT_H

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

#define ZJT_EXPORT __attribute__((visibility("default")))

NS_ASSUME_NONNULL_BEGIN

#pragma mark - 枚举

typedef NS_ENUM(NSInteger, ZJTGateAction) {
    ZJTGateActionOpen   = 1,   // 手动开闸
    ZJTGateActionClose  = 2,   // 手动关闸
    ZJTGateActionEnter  = 3,   // 手动入场
    ZJTGateActionExit   = 4,   // 手动出场
};

typedef NS_ENUM(NSInteger, ZJTChecksumType) {
    ZJTChecksumNone       = 0,
    ZJTChecksumSum8       = 1,
    ZJTChecksumXor8       = 2,
    ZJTChecksumCRC16Modbus= 3,
    ZJTChecksumCRC16CCITT = 4,
};

typedef NS_ENUM(NSInteger, ZJTParity) {
    ZJTParityNone = 0, ZJTParityEven = 1, ZJTParityOdd = 2,
};

typedef NS_ENUM(NSInteger, ZJTLinkState) {
    ZJTLinkStateIdle = 0, ZJTLinkStateScanning, ZJTLinkStateConnecting,
    ZJTLinkStateHandshaking, ZJTLinkStateReady, ZJTLinkStateFailed,
};

#pragma mark - 设备

@interface ZJTDeviceInfo : NSObject
@property (nonatomic, copy)   NSString *name;        // COPCMD-E10-LS26030038(出入口)
@property (nonatomic, copy)   NSString *identifier;  // CBPeripheral.identifier.UUIDString
@property (nonatomic, assign) NSInteger rssi;
@property (nonatomic, copy, nullable) NSString *serial;      // COPCMD-E10-LS26030038
@property (nonatomic, copy, nullable) NSString *batch;       // 2603
@property (nonatomic, copy, nullable) NSString *vendorCode;  // LS
@property (nonatomic, copy, nullable) NSString *model;       // E10 / XY 变体
@property (nonatomic, copy, nullable) NSString *direction;   // 入口/出口/出入口
@property (nonatomic, copy, nullable) NSString *bleName;     // @QY888888
@property (nonatomic, copy, nullable) NSString *deviceNo;    // 888888
+ (instancetype)infoFromPeripheralName:(NSString *)name identifier:(NSString *)ident rssi:(NSInteger)rssi;
+ (NSDictionary *)parseSerial:(NSString *)serial;   // 拆解命名规则，见 README 4.x
@end

#pragma mark - 配置模型（对应 5 个界面全部字段）

@interface ZJTConfig : NSObject <NSCopying>
// 基础
@property (nonatomic, copy) NSString *projectId;      // A0622130
@property (nonatomic, copy) NSString *deviceType;     // P5 蓝牙相机
@property (nonatomic, copy) NSString *deviceName;     // 出入口
@property (nonatomic, copy) NSString *laneName;       // 车道名称
@property (nonatomic, copy) NSString *ipAddress;      // 192.168.0.10
@property (nonatomic, assign) NSInteger displayProtocol; // 屏显协议 22
// RS485 ×2（port 1 / 2 各自一套）
@property (nonatomic, assign) NSInteger baudRate;     // 19200
@property (nonatomic, assign) NSInteger dataBits;     // 8
@property (nonatomic, assign) double    stopBits;     // 1 / 1.5
@property (nonatomic, assign) ZJTParity parity;       // 无校验
@property (nonatomic, assign) NSInteger rs485Port;    // 1 / 2
// 屏显协议
@property (nonatomic, copy)   NSString *ledType;      // KF
@property (nonatomic, assign) NSInteger screenRows;   // 4
@property (nonatomic, assign) NSInteger scrollSpeed;  // 30
@property (nonatomic, assign) NSInteger volume;       // 80
// 归属
@property (nonatomic, copy) NSString *province;       // 全国
@property (nonatomic, copy) NSString *city;           // 全省
// 识别
@property (nonatomic, assign) CGRect roi;             // 识别区域，归一化坐标
// 高级参数透传
@property (nonatomic, strong) NSMutableDictionary<NSString *, id> *advanced;

+ (instancetype)defaultConfig;                        // 截图实测出厂组合
- (NSArray<NSString *> *)validate;                    // 返回告警列表（空=通过）
- (NSDictionary *)dictionaryRepresentation;
+ (instancetype)configWithDictionary:(NSDictionary *)dict;
// 便捷：按端口取/写串口参数
- (void)setSerialForPort:(NSInteger)port baud:(NSInteger)baud
                    data:(NSInteger)data stop:(double)stop parity:(ZJTParity)parity;
@end

#pragma mark - 帧

@interface ZJTFrame : NSObject
@property (nonatomic, strong) NSData *raw;
@property (nonatomic, assign) uint8_t cmd;
+ (NSData *)frameWithCmd:(uint8_t)cmd payload:(nullable NSData *)payload
                 checksum:(ZJTChecksumType)type;
/// 同一命令 × 全部校验算法的候选帧，用于发送阶段自动判定
+ (NSArray<NSData *> *)candidateFramesWithCmd:(uint8_t)cmd payload:(nullable NSData *)payload;
+ (uint16_t)crc16Modbus:(NSData *)data;
+ (uint16_t)crc16CCITT:(NSData *)data;
+ (NSData *)hexToData:(NSString *)hex;
+ (NSString *)dataToHex:(NSData *)data;
/// profile 覆盖点：帧头与命令字表
+ (void)setHeaderHex:(nullable NSString *)hex;
+ (void)setCommandMap:(nullable NSDictionary<NSString *, NSNumber *> *)map;
+ (uint8_t)cmdFor:(NSString *)name fallback:(uint8_t)fb;
+ (ZJTChecksumType)detectChecksumForFrame:(NSData *)full;
+ (NSData *)tlvWithPairs:(NSArray<NSArray *> *)pairs;
+ (NSData *)u8:(uint8_t)v;
+ (NSData *)u16:(uint16_t)v;
+ (NSData *)u32:(uint32_t)v;
+ (NSData *)string:(NSString *)s;
@end

#pragma mark - 核心

@interface ZJTKit : NSObject

+ (instancetype)shared;

@property (nonatomic, readonly) ZJTLinkState state;
@property (nonatomic, strong, readonly) ZJTConfig *config;
@property (nonatomic, copy, nullable) void (^logHandler)(NSString *line);
@property (nonatomic, copy, nullable) void (^stateHandler)(ZJTLinkState state, NSError *_Nullable err);

#pragma mark 连接层（S1 / S6 / S8）
- (void)setProject:(NSString *)project deviceType:(NSString *)type deviceName:(NSString *)name;
- (void)startScan:(nullable NSString *)filter;
- (void)stopScan;
- (NSArray<ZJTDeviceInfo *> *)devices;
- (void)connect:(ZJTDeviceInfo *)device password:(NSString *)password
     completion:(void (^)(BOOL ok, NSError *_Nullable err))completion;
- (void)disconnect;
- (void)changePassword:(NSString *)newPassword
            completion:(void (^)(BOOL ok, NSError *_Nullable err))completion;

#pragma mark 配置层（S2 / S3 / S4 / S5）
- (void)readConfig:(void (^)(ZJTConfig *_Nullable cfg, NSError *_Nullable err))completion;
- (void)applyConfig:(ZJTConfig *)cfg
         completion:(void (^)(BOOL ok, NSError *_Nullable err))completion;
- (void)setSerialForPort:(NSInteger)port baud:(NSInteger)baud data:(NSInteger)data
                    stop:(double)stop parity:(ZJTParity)parity
              completion:(void (^)(BOOL ok, NSError *_Nullable err))completion;
- (void)setDisplayLedType:(NSString *)led rows:(NSInteger)rows speed:(NSInteger)speed
                   volume:(NSInteger)volume port:(NSInteger)port
               completion:(void (^)(BOOL ok, NSError *_Nullable err))completion;
- (void)setProtocol:(NSInteger)protocol baud:(NSInteger)baud
         completion:(void (^)(BOOL ok, NSError *_Nullable err))completion;
- (void)setIP:(NSString *)ip completion:(void (^)(BOOL ok, NSError *_Nullable err))completion;
- (void)setLaneName:(NSString *)lane
         completion:(void (^)(BOOL ok, NSError *_Nullable err))completion;
- (void)setProvince:(NSString *)province city:(NSString *)city
         completion:(void (^)(BOOL ok, NSError *_Nullable err))completion;
- (void)setROI:(CGRect)roi completion:(void (^)(BOOL ok, NSError *_Nullable err))completion;
- (void)setAdvancedParams:(NSDictionary<NSString *, id> *)params
               completion:(void (^)(BOOL ok, NSError *_Nullable err))completion;
- (void)restoreDefaults:(void (^)(BOOL ok, NSError *_Nullable err))completion;

#pragma mark 动作层（S5 八个按钮）
- (void)gateAction:(ZJTGateAction)action
        completion:(void (^)(BOOL ok, NSError *_Nullable err))completion;
- (void)triggerRecognition:(void (^)(BOOL ok, NSError *_Nullable err))completion;
- (void)fetchRecords:(NSInteger)limit
          completion:(void (^)(NSArray<NSDictionary *> *_Nullable rows, NSError *_Nullable err))completion;
- (void)syncWhitelist:(NSArray<NSDictionary *> *)entries
           completion:(void (^)(BOOL ok, NSError *_Nullable err))completion;

#pragma mark 探测 / 运维
- (void)beginProbe;                                   // 开始把收发帧落盘
- (NSString *)endProbeAndExport:(NSString *)path;     // 生成 profile JSON
- (void)sendRaw:(NSData *)frame
     completion:(void (^)(NSData *_Nullable ack, NSError *_Nullable err))completion;
- (void)probeHandshake;                               // 判定明文/摘要/挑战应答

@end

#pragma mark - 密码规则（对应 S8 界面文案）

@interface ZJTKit (PasswordRule)
/// 通过返回 nil，否则返回拒绝原因（避免 ARC 下二级指针传参问题）
+ (nullable NSString *)passwordRejectReason:(NSString *)pwd;
+ (BOOL)isPasswordWeak:(NSString *)pwd;
@end

#pragma mark - C 层导出

#ifdef __cplusplus
extern "C" {
#endif
ZJT_EXPORT void ZJTGateOpen(void);
ZJT_EXPORT void ZJTGateClose(void);
ZJT_EXPORT void ZJTTrigger(void);
ZJT_EXPORT int  ZJTConnect(const char *serial, const char *password);
ZJT_EXPORT int  ZJTSendRaw(const uint8_t *buf, size_t len);
ZJT_EXPORT void ZJTSetLogPath(const char *path);
#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
#endif /* ZJTKIT_H */
