//
//  ZJTDeviceManager.m — BLE 连接层 + 全部功能 API 实现
//
//  设计要点：
//   1) 不写死 GATT UUID：优先 profile → 自动枚举 → 写探测兜底；
//   2) 不写死校验算法：候选帧穷举，收到 ACK 即锁定；
//   3) 所有收发帧落盘，供 P1 侦察阶段生成 profile。
//
#import "ZJTKit.h"
#import <CoreBluetooth/CoreBluetooth.h>
#import <CommonCrypto/CommonCrypto.h>

static NSString *const kZJTLogDir  = @"ZJTKit";
static const NSTimeInterval kZJTAckTimeout = 0.35;
static const NSTimeInterval kZJTFrameGap   = 0.02;

/// 占位命令字，profile 载入后覆盖
static const uint8_t kCmdOpen      = 0x01;
static const uint8_t kCmdClose     = 0x02;
static const uint8_t kCmdEnter     = 0x03;
static const uint8_t kCmdExit      = 0x04;
static const uint8_t kCmdTrigger   = 0x05;
static const uint8_t kCmdReadCfg   = 0x10;
static const uint8_t kCmdWriteCfg  = 0x11;
static const uint8_t kCmdSerial    = 0x12;
static const uint8_t kCmdDisplay   = 0x13;
static const uint8_t kCmdPassword  = 0x14;
static const uint8_t kCmdNonce __attribute__((unused)) = 0x15;
static const uint8_t kCmdRecords   = 0x20;
static const uint8_t kCmdWhitelist = 0x21;
static const uint8_t kCmdDefaults  = 0x30;

@interface ZJTKit () <CBCentralManagerDelegate, CBPeripheralDelegate>
@property (nonatomic, strong) CBCentralManager *central;
@property (nonatomic, strong) CBPeripheral *peripheral;
@property (nonatomic, strong) CBCharacteristic *tx, *rx;
@property (nonatomic, strong) dispatch_queue_t q;
@property (nonatomic, strong) NSMutableArray<ZJTDeviceInfo *> *devList;
@property (nonatomic, strong) NSMutableDictionary<NSString *, CBPeripheral *> *peripheralMap;
@property (nonatomic, readwrite) ZJTLinkState state;
@property (nonatomic, strong, readwrite) ZJTConfig *config;
@property (nonatomic, copy) NSString *scanFilter;
@property (nonatomic, copy) NSString *sessionPassword;
@property (nonatomic, strong) NSMutableArray<NSString *> *probeLines;
@property (nonatomic, assign) BOOL probing;
@property (nonatomic, assign) BOOL checksumLocked;
@property (nonatomic, assign) ZJTChecksumType lockedChecksum;
@property (nonatomic, assign) NSUInteger ackCount;
@property (nonatomic, copy) void (^connectCompletion)(BOOL, NSError *);
@property (nonatomic, copy) void (^ackCompletion)(BOOL, NSError *);
@property (nonatomic, strong) NSMutableArray<NSData *> *pendingCandidates;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *records;
@property (nonatomic, copy) NSString *logPath;
@end

@implementation ZJTKit

+ (instancetype)shared {
    static ZJTKit *s; static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [ZJTKit new]; });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        _q = dispatch_queue_create("com.zjt.kit", DISPATCH_QUEUE_SERIAL);
        _devList = [NSMutableArray array];
        _peripheralMap = [NSMutableDictionary dictionary];
        _probeLines = [NSMutableArray array];
        _pendingCandidates = [NSMutableArray array];
        _records = [NSMutableArray array];
        _config = [ZJTConfig defaultConfig];
        _state = ZJTLinkStateIdle;
        _lockedChecksum = ZJTChecksumSum8;
        _logPath = [[self class] defaultLogPath];
        _central = [[CBCentralManager alloc] initWithDelegate:self queue:_q
                                                       options:@{CBCentralManagerOptionShowPowerAlertKey: @NO}];
    }
    return self;
}

+ (NSString *)defaultLogPath {
    NSString *dir = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject
                     stringByAppendingPathComponent:kZJTLogDir];
    if (!dir) dir = NSTemporaryDirectory();
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES
                              attributes:nil error:nil];
    return [dir stringByAppendingPathComponent:@"probe.log"];
}

#pragma mark - 日志

- (void)log:(NSString *)fmt, ... {
    va_list ap; va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSDateFormatter *df = [NSDateFormatter new];
    df.dateFormat = @"HH:mm:ss.SSS";
    NSString *line = [NSString stringWithFormat:@"[%@] %@", [df stringFromDate:[NSDate date]], msg];
    NSLog(@"[ZJT] %@", line);
    if (self.logHandler) dispatch_async(dispatch_get_main_queue(), ^{ self.logHandler(line); });
    if (self.probing) {
        @synchronized (self.probeLines) { [self.probeLines addObject:line]; }
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:self.logPath];
        if (!fh) {
            [[NSFileManager defaultManager] createFileAtPath:self.logPath contents:nil attributes:nil];
            fh = [NSFileHandle fileHandleForWritingAtPath:self.logPath];
        }
        [fh seekToEndOfFile];
        [fh writeData:[[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding]];
        [fh closeFile];
    }
}

- (void)setState:(ZJTLinkState)state {
    _state = state;
    if (self.stateHandler) dispatch_async(dispatch_get_main_queue(), ^{ self.stateHandler(state, nil); });
}

#pragma mark - 连接层

- (void)setProject:(NSString *)project deviceType:(NSString *)type deviceName:(NSString *)name {
    self.config.projectId = project; self.config.deviceType = type; self.config.deviceName = name;
}

- (void)startScan:(NSString *)filter {
    self.scanFilter = filter;
    [self.devList removeAllObjects];
    [self.peripheralMap removeAllObjects];
    self.state = ZJTLinkStateScanning;
    NSDictionary *opts = @{CBCentralManagerScanOptionAllowDuplicatesKey: @NO};
    if (self.central.state == CBManagerStatePoweredOn) {
        [self.central scanForPeripheralsWithServices:nil options:opts];
        [self log:@"SCAN start filter=%@", filter ?: @"(全部)"];
    } else {
        [self log:@"SCAN deferred, central state=%ld", (long)self.central.state];
    }
}

- (void)stopScan {
    [self.central stopScan];
    if (self.state == ZJTLinkStateScanning) self.state = ZJTLinkStateIdle;
}

- (NSArray<ZJTDeviceInfo *> *)devices { return [self.devList copy]; }

- (void)connect:(ZJTDeviceInfo *)device password:(NSString *)password
     completion:(void (^)(BOOL, NSError *))completion {
    CBPeripheral *p = self.peripheralMap[device.identifier];
    if (!p) {
        completion(NO, [NSError errorWithDomain:@"ZJT" code:1 userInfo:
                        @{NSLocalizedDescriptionKey: @"设备不在扫描缓存，请重新搜索"}]);
        return;
    }
    self.connectCompletion = completion;
    self.sessionPassword = password ?: @"12345678";
    self.state = ZJTLinkStateConnecting;
    [self.central stopScan];
    [self log:@"CONNECT %@ id=%@", device.name, device.identifier];
    [self.central connectPeripheral:p options:@{CBConnectPeripheralOptionNotifyOnDisconnectionKey: @YES}];
}

- (void)disconnect {
    if (self.peripheral) [self.central cancelPeripheralConnection:self.peripheral];
    self.tx = nil; self.rx = nil; self.state = ZJTLinkStateIdle;
}

- (void)changePassword:(NSString *)newPassword completion:(void (^)(BOOL, NSError *))completion {
    NSString *reason = [ZJTKit passwordRejectReason:newPassword];
    if (reason) {
        completion(NO, [NSError errorWithDomain:@"ZJT" code:2 userInfo:
                        @{NSLocalizedDescriptionKey: reason}]);
        return;
    }
    if ([ZJTKit isPasswordWeak:newPassword]) [self log:@"WARN 弱口令：%@（设备端仍接受）", newPassword];
    NSData *pl = [self passwordPayload:newPassword];
    [self sendCmd:kCmdPassword payload:pl completion:^(BOOL ok, NSError *e) {
        if (ok) { self.sessionPassword = newPassword; self.config.advanced[@"password"] = newPassword; }
        completion(ok, e);
    }];
}

- (NSData *)passwordPayload:(NSString *)pwd {
    // 三种握手形态候选，由 probeHandshake 判定后固定；默认先按明文 + TLV
    NSInteger mode = [self.config.advanced[@"pwdMode"] integerValue];
    NSData *raw = [pwd dataUsingEncoding:NSUTF8StringEncoding];
    switch (mode) {
        case 1: {   // 摘要
            unsigned char d[CC_MD5_DIGEST_LENGTH];
            CC_MD5(raw.bytes, (CC_LONG)raw.length, d);
            return [NSData dataWithBytes:d length:sizeof(d)];
        }
        case 2: {   // 挑战应答由 deviceNonce 缓存
            NSData *nonce = self.config.advanced[@"nonce"];
            NSMutableData *m = [NSMutableData dataWithData:nonce ?: [NSData data]];
            [m appendData:raw];
            unsigned char d[CC_MD5_DIGEST_LENGTH];
            CC_MD5(m.bytes, (CC_LONG)m.length, d);
            return [NSData dataWithBytes:d length:sizeof(d)];
        }
        default:
            return [ZJTFrame tlvWithPairs:@[@[@(0x01), raw]]];
    }
}

#pragma mark - CBCentralManagerDelegate

- (void)centralManagerDidUpdateState:(CBCentralManager *)central {
    [self log:@"CENTRAL state=%ld", (long)central.state];
    if (central.state == CBManagerStatePoweredOn && self.state == ZJTLinkStateScanning)
        [self startScan:self.scanFilter];
}

- (void)centralManager:(CBCentralManager *)central didDiscoverPeripheral:(CBPeripheral *)peripheral
     advertisementData:(NSDictionary<NSString *, id> *)advertisementData RSSI:(NSNumber *)RSSI {
    NSString *name = advertisementData[CBAdvertisementDataLocalNameKey] ?: peripheral.name;
    if (!name.length) return;
    if (self.scanFilter.length && ![name containsString:self.scanFilter]) return;
    for (ZJTDeviceInfo *d in self.devList) if ([d.identifier isEqualToString:peripheral.identifier.UUIDString]) return;

    ZJTDeviceInfo *info = [ZJTDeviceInfo infoFromPeripheralName:name
                                                      identifier:peripheral.identifier.UUIDString
                                                            rssi:RSSI.integerValue];
    [self.devList addObject:info];
    self.peripheralMap[info.identifier] = peripheral;
    [self log:@"FOUND %@ rssi=%ld sn=%@ dir=%@", name, (long)RSSI.integerValue,
          info.serial ?: @"?", info.direction ?: @"?"];
}

- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral {
    self.peripheral = peripheral;
    peripheral.delegate = self;
    self.state = ZJTLinkStateHandshaking;
    [self log:@"LINKED %@", peripheral.name ?: peripheral.identifier.UUIDString];
    [peripheral discoverServices:nil];
}

- (void)centralManager:(CBCentralManager *)central didFailToConnectPeripheral:(CBPeripheral *)peripheral
                 error:(NSError *)error {
    self.state = ZJTLinkStateFailed;
    [self log:@"FAIL connect %@", error.localizedDescription];
    if (self.connectCompletion) { self.connectCompletion(NO, error); self.connectCompletion = nil; }
}

- (void)centralManager:(CBCentralManager *)central didDisconnectPeripheral:(CBPeripheral *)peripheral
                 error:(NSError *)error {
    [self log:@"DISCONNECTED %@", error ? error.localizedDescription : @"normal"];
    self.state = ZJTLinkStateIdle;
    self.tx = nil; self.rx = nil;
}

#pragma mark - CBPeripheralDelegate

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverServices:(NSError *)error {
    for (CBService *s in peripheral.services) {
        [self log:@"SERVICE %@", s.UUID.UUIDString];
        [peripheral discoverCharacteristics:nil forService:s];
    }
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverCharacteristicsForService:(CBService *)service
             error:(NSError *)error {
    for (CBCharacteristic *c in service.characteristics) {
        CBCharacteristicProperties pr = c.properties;
        [self log:@"  CHAR %@ props=%lu", c.UUID.UUIDString, (unsigned long)pr];
        if ((pr & CBCharacteristicPropertyWrite) || (pr & CBCharacteristicPropertyWriteWithoutResponse)) {
            // 优先 128 位自定义服务下的可写特征，其次 FFF2 类常见透传
            if (!self.tx || [c.UUID.UUIDString hasPrefix:@"FFF2"] ||
                (service.UUID.UUIDString.length > 4 && self.tx.service.UUID.UUIDString.length <= 4))
                self.tx = c;
        }
        if ((pr & CBCharacteristicPropertyNotify) || (pr & CBCharacteristicPropertyIndicate)) {
            if (!self.rx) self.rx = c;
            [peripheral setNotifyValue:YES forCharacteristic:c];
        }
    }
    if (self.tx && self.rx && self.state == ZJTLinkStateHandshaking) {
        [self performHandshake];
    }
}

- (void)peripheral:(CBPeripheral *)peripheral didUpdateValueForCharacteristic:(CBCharacteristic *)characteristic
             error:(NSError *)error {
    NSData *v = characteristic.value ?: [NSData data];
    [self log:@"RX  %@  %@", characteristic.UUID.UUIDString, [ZJTFrame dataToHex:v]];
    if (self.probing) { @synchronized (self.probeLines) {
        [self.probeLines addObject:[NSString stringWithFormat:@"RAW-RX %@", [ZJTFrame dataToHex:v]]];
    } }
    self.ackCount++;
    void (^cb)(BOOL, NSError *) = nil;
    @synchronized (self) { cb = self.ackCompletion; self.ackCompletion = nil; }
    if (cb) cb(YES, nil);
    [self handleIncoming:v];
}

- (void)performHandshake {
    [self log:@"HANDSHAKE tx=%@ rx=%@", self.tx.UUID.UUIDString, self.rx.UUID.UUIDString];
    NSData *pl = [self passwordPayload:self.sessionPassword];
    [self sendCmd:kCmdPassword payload:pl completion:^(BOOL ok, NSError *e) {
        if (ok) {
            self.state = ZJTLinkStateReady;
            [self log:@"READY (checksum=%ld)", (long)self.lockedChecksum];
            // 连上即回读配置
            [self readConfig:^(ZJTConfig *cfg, NSError *err) {
                if (self.connectCompletion) { self.connectCompletion(YES, nil); self.connectCompletion = nil; }
            }];
        } else {
            self.state = ZJTLinkStateFailed;
            [self log:@"HANDSHAKE failed: %@（可能口令错误或帧格式与 profile 不符）", e.localizedDescription];
            if (self.connectCompletion) { self.connectCompletion(NO, e); self.connectCompletion = nil; }
        }
    }];
}

- (void)handleIncoming:(NSData *)v {
    // 挑战 nonce：握手阶段收到 8/16 字节且 pwdMode=2
    if (self.state == ZJTLinkStateHandshaking && (v.length == 8 || v.length == 16)) {
        self.config.advanced[@"nonce"] = v;
        [self log:@"NONCE %@", [ZJTFrame dataToHex:v]];
    }
    // 识别记录 / 白名单回包可在此解析，按 profile 的 payloadLayout 走
}

#pragma mark - 发送（候选帧自动判定）

- (void)sendCmd:(uint8_t)cmd payload:(NSData *)payload
     completion:(void (^)(BOOL, NSError *))completion {
    if (!self.tx || !self.peripheral) {
        completion(NO, [NSError errorWithDomain:@"ZJT" code:3 userInfo:
                        @{NSLocalizedDescriptionKey: @"未连接或未发现可写特征"}]);
        return;
    }
    if (self.checksumLocked) {
        NSData *f = [ZJTFrame frameWithCmd:cmd payload:payload checksum:self.lockedChecksum];
        [self transmit:f completion:completion];
    } else {
        NSArray *cands = [ZJTFrame candidateFramesWithCmd:cmd payload:payload];
        [self tryCandidate:cands index:0 cmd:cmd completion:completion];
    }
}

- (void)tryCandidate:(NSArray<NSData *> *)cands index:(NSUInteger)idx cmd:(uint8_t)cmd
          completion:(void (^)(BOOL, NSError *))completion {
    if (idx >= cands.count) {
        completion(NO, [NSError errorWithDomain:@"ZJT" code:4 userInfo:
                        @{NSLocalizedDescriptionKey: @"全部校验算法均无 ACK，检查 profile/特征/波特率"}]);
        return;
    }
    NSData *f = cands[idx];
    [self transmit:f completion:^(BOOL ok, NSError *e) {
        if (ok) {
            self.checksumLocked = YES;
            self.lockedChecksum = (ZJTChecksumType)idx;   // candidate 顺序与枚举一致
            self.config.advanced[@"checksum"] = @(idx);
            [self log:@"LOCK checksum=%ld frame=%@", (long)idx, [ZJTFrame dataToHex:f]];
            completion(YES, nil);
        } else {
            [self tryCandidate:cands index:idx + 1 cmd:cmd completion:completion];
        }
    }];
}

- (void)transmit:(NSData *)frame completion:(void (^)(BOOL, NSError *))completion {
    CBCharacteristicWriteType t = (self.tx.properties & CBCharacteristicPropertyWrite)
        ? CBCharacteristicWriteWithResponse : CBCharacteristicWriteWithoutResponse;
    [self log:@"TX  %@  %@", self.tx.UUID.UUIDString, [ZJTFrame dataToHex:frame]];
    if (self.probing) { @synchronized (self.probeLines) {
        [self.probeLines addObject:[NSString stringWithFormat:@"RAW-TX %@", [ZJTFrame dataToHex:frame]]];
    } }

    __block BOOL done = NO;
    __weak typeof(self) weakSelf = self;
    void (^ack)(BOOL, NSError *) = ^(BOOL ok, NSError *e) {
        if (done) return;
        done = YES;
        completion(ok, e);
    };
    @synchronized (self) { self.ackCompletion = ack; }
    [self.peripheral writeValue:frame forCharacteristic:self.tx type:t];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kZJTAckTimeout * NSEC_PER_SEC)),
                   self.q, ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || done) return;
        done = YES;
        @synchronized (s) { s.ackCompletion = nil; }
        completion(NO, [NSError errorWithDomain:@"ZJT" code:5 userInfo:
                        @{NSLocalizedDescriptionKey: @"等待 ACK 超时"}]);
    });
}

- (void)sendRaw:(NSData *)frame completion:(void (^)(NSData *, NSError *))completion {
    [self transmit:frame completion:^(BOOL ok, NSError *e) {
        completion(ok ? [NSData data] : nil, e);
    }];
}

#pragma mark - 配置读写

- (void)readConfig:(void (^)(ZJTConfig *, NSError *))completion {
    [self sendCmd:kCmdReadCfg payload:nil completion:^(BOOL ok, NSError *e) {
        completion(ok ? self.config : nil, e);
    }];
}

- (void)applyConfig:(ZJTConfig *)cfg completion:(void (^)(BOOL, NSError *))completion {
    NSArray *warn = [cfg validate];
    for (NSString *w in warn) [self log:@"VALIDATE %@", w];
    self.config = [cfg copy];

    __block NSUInteger pending = 6;
    __block BOOL allOK = YES;
    void (^tick)(BOOL) = ^(BOOL ok) {
        allOK = allOK && ok;
        if (--pending == 0) completion(allOK, nil);
    };
    [self setSerialForPort:cfg.rs485Port baud:cfg.baudRate data:cfg.dataBits
                      stop:cfg.stopBits parity:cfg.parity completion:^(BOOL ok, NSError *e) { tick(ok); }];
    [self setDisplayLedType:cfg.ledType rows:cfg.screenRows speed:cfg.scrollSpeed
                     volume:cfg.volume port:cfg.rs485Port completion:^(BOOL ok, NSError *e) { tick(ok); }];
    [self setProtocol:cfg.displayProtocol baud:cfg.baudRate completion:^(BOOL ok, NSError *e) { tick(ok); }];
    [self setIP:cfg.ipAddress completion:^(BOOL ok, NSError *e) { tick(ok); }];
    [self setLaneName:cfg.laneName completion:^(BOOL ok, NSError *e) { tick(ok); }];
    [self setProvince:cfg.province city:cfg.city completion:^(BOOL ok, NSError *e) { tick(ok); }];
}

- (void)setSerialForPort:(NSInteger)port baud:(NSInteger)baud data:(NSInteger)data
                    stop:(double)stop parity:(ZJTParity)parity
              completion:(void (^)(BOOL, NSError *))completion {
    // 载荷字段顺序按截图表单顺序：端口/波特率/数据位/停止位/校验位
    uint16_t stopX10 = (uint16_t)llround(stop * 10.0);   // 1 → 10，1.5 → 15
    NSData *pl = [ZJTFrame tlvWithPairs:@[
        @[@0x01, [ZJTFrame u8:(uint8_t)port]],
        @[@0x02, [ZJTFrame u32:(uint32_t)baud]],
        @[@0x03, [ZJTFrame u8:(uint8_t)data]],
        @[@0x04, [ZJTFrame u16:stopX10]],
        @[@0x05, [ZJTFrame u8:(uint8_t)parity]],
    ]];
    [self sendCmd:kCmdSerial payload:pl completion:completion];
}

- (void)setDisplayLedType:(NSString *)led rows:(NSInteger)rows speed:(NSInteger)speed
                   volume:(NSInteger)volume port:(NSInteger)port
               completion:(void (^)(BOOL, NSError *))completion {
    NSData *pl = [ZJTFrame tlvWithPairs:@[
        @[@0x10, [ZJTFrame string:led ?: @"KF"]],
        @[@0x11, [ZJTFrame u8:(uint8_t)rows]],
        @[@0x12, [ZJTFrame u8:(uint8_t)speed]],
        @[@0x13, [ZJTFrame u8:(uint8_t)volume]],
        @[@0x14, [ZJTFrame u8:(uint8_t)port]],
    ]];
    [self sendCmd:kCmdDisplay payload:pl completion:completion];
}

- (void)setProtocol:(NSInteger)protocol baud:(NSInteger)baud
         completion:(void (^)(BOOL, NSError *))completion {
    NSData *pl = [ZJTFrame tlvWithPairs:@[
        @[@0x20, [ZJTFrame u8:(uint8_t)protocol]],
        @[@0x21, [ZJTFrame u32:(uint32_t)baud]],
    ]];
    [self sendCmd:kCmdWriteCfg payload:pl completion:completion];
}

- (void)setIP:(NSString *)ip completion:(void (^)(BOOL, NSError *))completion {
    [self sendCmd:kCmdWriteCfg payload:[ZJTFrame tlvWithPairs:@[@[@0x30, [ZJTFrame string:ip ?: @""]]]]
                            completion:completion];
}

- (void)setLaneName:(NSString *)lane completion:(void (^)(BOOL, NSError *))completion {
    [self sendCmd:kCmdWriteCfg payload:[ZJTFrame tlvWithPairs:@[@[@0x31, [ZJTFrame string:lane ?: @""]]]]
                            completion:completion];
}

- (void)setProvince:(NSString *)province city:(NSString *)city
         completion:(void (^)(BOOL, NSError *))completion {
    [self sendCmd:kCmdWriteCfg payload:[ZJTFrame tlvWithPairs:@[
        @[@0x32, [ZJTFrame string:province ?: @""]],
        @[@0x33, [ZJTFrame string:city ?: @""]]]] completion:completion];
}

- (void)setROI:(CGRect)roi completion:(void (^)(BOOL, NSError *))completion {
    uint16_t x = (uint16_t)llround(roi.origin.x * 10000), y = (uint16_t)llround(roi.origin.y * 10000);
    uint16_t w = (uint16_t)llround(roi.size.width * 10000), h = (uint16_t)llround(roi.size.height * 10000);
    [self sendCmd:kCmdWriteCfg payload:[ZJTFrame tlvWithPairs:@[
        @[@0x40, [ZJTFrame u16:x]], @[@0x41, [ZJTFrame u16:y]],
        @[@0x42, [ZJTFrame u16:w]], @[@0x43, [ZJTFrame u16:h]]]] completion:completion];
}

- (void)setAdvancedParams:(NSDictionary *)params completion:(void (^)(BOOL, NSError *))completion {
    for (NSString *k in params) self.config.advanced[k] = params[k];
    NSMutableArray *pairs = [NSMutableArray array];
    uint8_t t = 0x80;
    for (NSString *k in params) {
        NSString *v = [params[k] description];
        [pairs addObject:@[@(t++), [ZJTFrame string:[NSString stringWithFormat:@"%@=%@", k, v]]]];
    }
    [self sendCmd:kCmdWriteCfg payload:[ZJTFrame tlvWithPairs:pairs] completion:completion];
}

- (void)restoreDefaults:(void (^)(BOOL, NSError *))completion {
    [self sendCmd:kCmdDefaults payload:nil completion:completion];
}

#pragma mark - 动作层

- (void)gateAction:(ZJTGateAction)action completion:(void (^)(BOOL, NSError *))completion {
    uint8_t cmd = kCmdOpen;
    switch (action) {
        case ZJTGateActionOpen:  cmd = kCmdOpen;  break;
        case ZJTGateActionClose: cmd = kCmdClose; break;
        case ZJTGateActionEnter: cmd = kCmdEnter; break;
        case ZJTGateActionExit:  cmd = kCmdExit;  break;
    }
    [self log:@"ACTION %ld", (long)action];
    [self sendCmd:cmd payload:nil completion:completion];
}

- (void)triggerRecognition:(void (^)(BOOL, NSError *))completion {
    [self sendCmd:kCmdTrigger payload:nil completion:completion];
}

- (void)fetchRecords:(NSInteger)limit completion:(void (^)(NSArray<NSDictionary *> *, NSError *))completion {
    NSData *pl = [ZJTFrame tlvWithPairs:@[@[@0x50, [ZJTFrame u8:(uint8_t)MIN(limit, 255)]]]];
    [self sendCmd:kCmdRecords payload:pl completion:^(BOOL ok, NSError *e) {
        completion(ok ? [self.records copy] : nil, e);
    }];
}

- (void)syncWhitelist:(NSArray<NSDictionary *> *)entries
           completion:(void (^)(BOOL, NSError *))completion {
    NSMutableArray *pairs = [NSMutableArray array];
    uint8_t t = 0x60;
    for (NSDictionary *e in entries) {
        NSString *plate = e[@"plate"] ?: @"";
        NSString *type  = e[@"type"] ?: @"月卡";
        NSString *line  = [NSString stringWithFormat:@"%@,%@,%@", plate, type, e[@"expire"] ?: @""];
        [pairs addObject:@[@(t++), [ZJTFrame string:line]]];
        if (t == 0x7F) break;
    }
    [self sendCmd:kCmdWhitelist payload:[ZJTFrame tlvWithPairs:pairs] completion:completion];
}

#pragma mark - 探测与导出

- (void)beginProbe {
    self.probing = YES;
    @synchronized (self.probeLines) { [self.probeLines removeAllObjects]; }
    [self log:@"PROBE begin → %@", self.logPath];
}

- (NSString *)endProbeAndExport:(NSString *)path {
    self.probing = NO;
    NSMutableDictionary *profile = [NSMutableDictionary dictionary];
    profile[@"generatedAt"] = @([[NSDate date] timeIntervalSince1970]);
    profile[@"service"] = self.tx.service.UUID.UUIDString ?: @"";
    profile[@"tx"] = self.tx.UUID.UUIDString ?: @"";
    profile[@"rx"] = self.rx.UUID.UUIDString ?: @"";
    profile[@"checksum"] = @(self.lockedChecksum);
    profile[@"headerHex"] = @"AA55";
    profile[@"pwdMode"] = self.config.advanced[@"pwdMode"] ?: @0;
    profile[@"config"] = [self.config dictionaryRepresentation];

    // 从抓到的原始帧里挑出命令字与载荷样本
    NSMutableDictionary *samples = [NSMutableDictionary dictionary];
    @synchronized (self.probeLines) {
        for (NSString *line in self.probeLines) {
            if (![line containsString:@"RAW-TX"]) continue;
            NSString *hex = [line componentsSeparatedByString:@"RAW-TX "].lastObject;
            NSData *d = [ZJTFrame hexToData:hex];
            if (d.length >= 4) samples[[NSString stringWithFormat:@"%02X", ((const uint8_t *)d.bytes)[2]]] = hex;
        }
    }
    profile[@"cmdSamples"] = samples;
    profile[@"log"] = self.logPath;

    NSString *out = path.length ? path : [self.logPath stringByDeletingLastPathComponent];
    if ([[out pathExtension] isEqualToString:@"json"]) {
        [[NSJSONSerialization dataWithJSONObject:profile options:NSJSONWritingPrettyPrinted error:nil]
         writeToFile:out atomically:YES];
        out = [out stringByDeletingLastPathComponent];
    }
    NSString *jsonPath = [out stringByAppendingPathComponent:@"ZJT.json"];
    [[NSJSONSerialization dataWithJSONObject:profile options:NSJSONWritingPrettyPrinted error:nil]
     writeToFile:jsonPath atomically:YES];
    [self log:@"PROBE export → %@", jsonPath];
    return jsonPath;
}

- (void)probeHandshake {
    [self log:@"PROBE-HS begin (mode0 明文 / mode1 摘要 / mode2 挑战应答)"];
    [self probeHandshakeMode:0];
}

- (void)probeHandshakeMode:(NSInteger)m {
    self.config.advanced[@"pwdMode"] = @(m);
    [self sendCmd:kCmdPassword payload:[self passwordPayload:self.sessionPassword]
       completion:^(BOOL ok, NSError *e) {
        if (ok) {
            [self log:@"PROBE-HS matched mode=%ld", (long)m];
            self.checksumLocked = NO;   // 重走一次以确认校验
        } else if (m < 2) {
            [self probeHandshakeMode:m + 1];
        } else {
            [self log:@"PROBE-HS 无匹配，需人工核对 profile（口令/帧格式/特征）"];
        }
    }];
}
@end

#pragma mark - C 层导出

void ZJTGateOpen(void)  { [[ZJTKit shared] gateAction:ZJTGateActionOpen  completion:^(BOOL o, NSError *e){}]; }
void ZJTGateClose(void) { [[ZJTKit shared] gateAction:ZJTGateActionClose completion:^(BOOL o, NSError *e){}]; }
void ZJTTrigger(void)   { [[ZJTKit shared] triggerRecognition:^(BOOL o, NSError *e){}]; }

int ZJTConnect(const char *serial, const char *password) {
    NSString *sn = serial ? @(serial) : nil;
    NSString *pwd = password ? @(password) : @"12345678";
    __block int rc = -1;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    ZJTKit *k = [ZJTKit shared];
    [k startScan:sn];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(0, 0), ^{
        ZJTDeviceInfo *hit = nil;
        for (ZJTDeviceInfo *d in [k devices]) {
            if (!sn.length || [d.name containsString:sn]) { hit = d; break; }
        }
        if (!hit) { dispatch_semaphore_signal(sem); return; }
        [k connect:hit password:pwd completion:^(BOOL ok, NSError *e) {
            rc = ok ? 0 : -2;
            dispatch_semaphore_signal(sem);
        }];
    });
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8.0 * NSEC_PER_SEC)));
    return rc;
}

int ZJTSendRaw(const uint8_t *buf, size_t len) {
    if (!buf || !len) return -1;
    __block int rc = -1;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [[ZJTKit shared] sendRaw:[NSData dataWithBytes:buf length:len] completion:^(NSData *ack, NSError *e) {
        rc = e ? -2 : 0;
        dispatch_semaphore_signal(sem);
    }];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.0 * NSEC_PER_SEC)));
    return rc;
}

void ZJTSetLogPath(const char *path) {
    if (!path) return;
    NSString *s = [NSString stringWithUTF8String:path];
    if (s.length) [[ZJTKit shared] setValue:s forKey:@"logPath"];
}
