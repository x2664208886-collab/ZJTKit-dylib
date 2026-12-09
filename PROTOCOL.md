# 协议标定手册（P1 → P2 的桥）

本文件解决一件事：**抓到的十六进制帧，怎么变成能反复调用的 API 参数。**

---

## 1. 已经确定的物理层事实（来自截图，可直接用）

| 项 | 值 | 依据 |
|---|---|---|
| RS485 路数 | 2 | S2/S4 双 tab，"第一路/第二路 485" |
| 波特率 | 19200 | S2/S3/S4 一致 |
| 数据位 | 8 | 同上 |
| 停止位 | 1（S2） / 1.5（S3 冲突） | 以 1 为准，见分析报告 5.1 |
| 校验位 | 无 | 同上 |
| 屏显协议族 | KF，4 行，滚动 30，音量 80 | S2/S4 |
| 协议版本号 | 22 | S5 |
| 设备 IP | 192.168.0.10 | S5 |

这七个值足以在**没有 profile** 的情况下完成第一次连接尝试：`19200 8N1` 是所有 485 设备里最常见的组合。

---

## 2. BLE 层：三个未知量

| 未知量 | 抓法 | 判据 |
|---|---|---|
| Service UUID | hook `discoverServices` 回包 | 通常 1 个主服务 + 1 个 OTA 服务 |
| TX（可写） | 抓 `writeValue:forCharacteristic:` 的 characteristic.UUID | 出现频率最高的那个 |
| RX（通知） | 抓 `didUpdateValueForCharacteristic:` | 与 TX 成对出现，多为同一服务下相邻 handle |

Tweak 已经把所有 `DISCOVER/NOTIFY/TX/RX` 打进 `trace.log`，扫一眼即可确定。若出现多个可写特征，取"每次操作都会用到"的那个（开闸、改参数都走它）。

---

## 3. 帧结构：两种假设，用长度分布判定

### 假设 A —— 带长度字节（本 kit 默认）

```
AA 55 | CMD | LEN | PAYLOAD(LEN) | CHK(1~2)
```

判据：同一 CMD 的帧，第 4 字节等于总长度 − 4 或 − 5。

### 假设 B —— 定长字段表

```
AA 55 | CMD | 固定 N 字节字段 | CHK
```

判据：不同 CMD 的帧长度相同（如全部 20 字节），且第 4 字节不随载荷变化。

**判定脚本**（把 trace.log 里的 TX 行喂进去）：

```bash
grep 'TX ' ZJTKit/trace.log | awk '{print $NF}' | tr -d ' ' | \
  awk '{print length($0)/2" bytes  "$0}' | sort | uniq -c | sort -rn
```

- 长度集中在 2~3 个值 → 假设 B；
- 长度连续分布 → 假设 A。

若为假设 B，把 `ZJTFrame` 的 `tlvWithPairs:` 换成定长编码器，并在 profile 里给出 `fieldMap`（字段偏移 → 含义）。

---

## 4. 校验：不用猜，代码已内置判定

`ZJTFrame +detectChecksumForFrame:` 用 4 种算法回算，命中即返回：

| 返回 | 含义 |
|---|---|
| `Sum8` | 全帧累加和取低 8 位 |
| `Xor8` | 全帧异或 |
| `CRC16Modbus` | 尾两字节小端 |
| `CRC16CCITT` | 尾两字节大端 |
| `None` | 4 种都不中 → 可能是"固定尾字节/序列号"，把尾部 2 字节当常量写入 profile |

运行时还有一层兜底：`sendCmd:` 在未锁定算法时按 `none→sum8→xor8→crc16m→crc16c` 顺序连发 5 帧，哪个收到 ACK 就锁哪个（`LOCK checksum=` 日志行）。

---

## 5. 密码握手：三种形态的识别特征

| 形态 | trace.log 里的样子 | 处理 |
|---|---|---|
| 明文透传 | TX 帧里能直接看到 `31 32 33 34 35 36 38 37`（`12345687` 的 ASCII） | `pwdMode=0` |
| 摘要 | TX 载荷 16/20/32 字节，且**改一次密码载荷就变** | `pwdMode=1`，试 MD5/SHA1/SHA256 |
| 挑战应答 | 连接后先有一条 RX（8/16 字节），随后 TX 载荷随该 RX 变化 | `pwdMode=2`，`ZJTKit` 已缓存 nonce |

**判定技巧**：连续两次用同一个密码连接，比较 TX 载荷。
- 两次完全一样 → 明文或"密码+固定盐"的摘要；
- 两次不同 → 挑战应答（nonce 在变），此时必须实现 nonce 算法，纯回放无效。

---

## 6. 命令字映射表（抓到后填这里）

| 动作 | profile key | 抓取时机 |
|---|---|---|
| 手动开闸 | `cmd.open` | 点 S5「手动开闸」 |
| 手动关闸 | `cmd.close` | 点「手动关闸」 |
| 手动入场 | `cmd.enter` | 点「手动入场」 |
| 手动出场 | `cmd.exit` | 点「手动出场」 |
| 触发识别 | `cmd.trigger` | 点「触发识别」 |
| 读配置 | `cmd.readCfg` | 进「体验调试」页时 |
| 写串口 | `cmd.serial` | S2 点保存 |
| 写屏显 | `cmd.display` | S3 点保存 |
| 改密码 | `cmd.password` | S8 点保存 |
| 识别记录 | `cmd.records` | 点「识别记录」 |
| 白名单 | `cmd.whitelist` | 点「白名单(月卡)」 |
| 恢复默认 | `cmd.defaults` | 点「默认设置」 |

填法：

```objc
[ZJTFrame setCommandMap:@{ @"open": @0x21, @"close": @0x22, @"password": @0x31 }];
[ZJTFrame setHeaderHex:@"AA55"];
```

---

## 7. profile JSON 结构

```json
{
  "service": "FFF0",
  "tx": "FFF2",
  "rx": "FFF1",
  "checksum": 3,
  "headerHex": "AA55",
  "pwdMode": 0,
  "cmdSamples": {
    "01": "AA 55 01 00 01",
    "14": "AA 55 14 08 31 32 33 34 35 36 38 37 2C"
  },
  "config": { "baudRate": 19200, "dataBits": 8, "stopBits": 1, "rs485Port": 1 }
}
```

`cmdSamples` 是**回放兜底**：即使命令字语义没搞清，直接把 `01` 那串原样发出去也能开闸。

---

## 8. 最小可行联调顺序

1. `zjtool scan --filter COPCMD` → 看到设备，说明广播名可匹配；
2. 注入版打开原 App → 点一次「连接」→ 看 `trace.log` 有没有 `TX/RX`；
3. 有 TX 无 RX → 通知没订阅上（`NOTIFY` 行缺失），检查 RX 特征选择；
4. 有 TX 有 RX 但乱码 → 帧头不是 `AA55`，从 trace 里取第一帧前两字节替换；
5. `zjtool send --hex "<原样回放开闸帧>"` 返回 OK → P2 打通；
6. `zjtool probe --seconds 30` 生成 profile → 之后不再需要原 App。

---

## 9. 失败模式对照

| 现象 | 最可能原因 | 处置 |
|---|---|---|
| 扫描不到设备 | 广播名带 `@` 前缀，过滤词写错 | `--filter QY` 或不过滤 |
| 连接后立刻断开 | 未做密码握手，设备超时踢线 | 先发密码帧 |
| 所有 5 种校验都无 ACK | 特征选错 / 帧头错 | 换 TX 特征，改 headerHex |
| 开闸返回 OK 但不抬杆 | 开闸需带"业务参数"（车牌/方向） | 抓一次真实抬杆帧对比载荷 |
| 屏不显示 | 停止位 1.5 或端口选错 | 回落 `19200 8 1 none port 1` |
