# ZJTKit —— 本地端闸机控制 dylib 方案

> 目标：不依赖「智能调试宝」App 的 UI，把截图里全部功能做成一个可被任何宿主进程 `dlopen` 的动态库，并能直接下发开闸/关闸/入场/出场指令。
> 产物：`ZJTKit.dylib`（iOS 注入版 + macOS 桌面版两种编译产物，同一份源码）。

---

## 0. 为什么必须分三个阶段

截图给出了**功能面**，但没有给出**协议面**：GATT Service/Characteristic UUID、指令帧头、命令字、校验算法、密码握手算法，这几项在界面上是看不见的。任何声称"直接写死开闸帧"的方案都是猜的。

所以本方案的核心不是"猜协议"，而是**先自动取证、再回放、最后参数化**：

| 阶段 | 名称 | 做什么 | 产出 |
|---|---|---|---|
| P1 | 侦察 Probe | 把原 App 与设备之间**真实发生过的每一帧**抓下来落盘 | `profiles/ZJT.json`（UUID、帧模板、ACK 特征） |
| P2 | 回放 Replay | 按 profile 原样发帧，点"手动开闸"等效 | `ZJTGateOpen()` 一条命令开闸 |
| P3 | 参数化 Params | 把配置类指令的载荷字段映射成 API 参数 | 全部 8 个界面的功能等价 API |

P1 只要在原 App 上点一遍"手动开闸"，P2 就通了；P3 逐个字段替换即可。整套工具的**唯一必需前置条件**是在装有原 App 的设备上跑一次（真机，非模拟器）。

---

## 1. 功能映射：截图每一处 → dylib 导出

| # | 截图位置 | 原功能 | dylib API |
|---|---|---|---|
| 1 | S1 蓝牙调试 | 所属项目/设备类型/设备名称过滤 | `-setProject:deviceType:deviceName:` |
| 2 | S1 手动搜索 | 扫描并列出设备 | `-startScan:filter:` / `-stopScan` / `-devices` |
| 3 | S1 连接 | 配对+密码鉴权 | `-connect:password:completion:` |
| 4 | S6 列表 | 设备序列号/方向解析 | `+parseSN:` → `ZJTDeviceInfo` |
| 5 | S8 设置密码 | 改蓝牙连接密码 | `-changePassword:completion:` |
| 6 | S2/S4 串口 | 波特率/数据位/停止位/校验位 ×2 路 | `-setSerial:port:baud:data:stop:parity:` |
| 7 | S2/S4 屏显协议 | LED 类型/行数/滚动速度/音量/485 端口 | `-setDisplay:rows:speed:volume:port:` |
| 8 | S3 屏显设置 | 同上（第二路） | 同上，`port=2` |
| 9 | S5 车道名称 | 改名 | `-setLaneName:` |
| 10 | S5 IP 地址 | 读写 IP + 默认值 | `-setIP:` / `-restoreDefaults` |
| 11 | S5 屏显协议 22 / 波特率 | 协议号与波特率 | `-setProtocol:baud:` |
| 12 | S5 省份城市 | 默认归属 | `-setProvince:city:` |
| 13 | S5 识别区域 | ROI 圈选 | `-setROI:` |
| 14 | S5 识别记录 | 记录查询 | `-fetchRecords:completion:` |
| 15 | S5 触发识别 | 模拟触发 | `-triggerRecognition` |
| 16 | S5 白名单(月卡) | 名单同步 | `-syncWhitelist:completion:` |
| 17 | S5 手动开闸/关闸 | 闸机控制 | `-gateAction:` / C 导出 `ZJTGateOpen()` |
| 18 | S5 手动入场/出场 | 业务放行 | `-gateAction:ZJTGateActionEnter/Exit` |
| 19 | S5 默认设置 | 一键还原 | `-restoreDefaults` |
| 20 | S5 常用/高级参数 | 透传 KV | `-setAdvancedParams:` |

C 层导出（给别的程序 `dlsym` 用，无需 ObjC 运行时）：

```c
void ZJTGateOpen(void);
void ZJTGateClose(void);
void ZJTTrigger(void);
int  ZJTConnect(const char *sn, const char *pwd);   // 0=成功
int  ZJTSendRaw(const uint8_t *buf, size_t len);    // 直接注入任意帧
```

---

## 2. 目录结构

```
ZJTKit/
├── Makefile                     # Theos（iOS 越狱/注入）构建
├── Tweak.xm                     # Hook 层：抓 CBPeripheral 收发 + 类名枚举
├── ZJTKit.h                     # 公共 API 契约
├── Sources/
│   ├── ZJTConfig.m              # 配置模型 + 校验规则 + plist 持久化
│   ├── ZJTFrame.m               # 帧构造 + 4 种校验算法族 + 自动判定
│   ├── ZJTDeviceManager.m       # BLE 扫描/连接/握手/读写/探测落盘
│   └── ZJTCLI.m                 # macOS 命令行前端 zjtool
├── Layout/Library/MobileSubstrate/DynamicLibraries/ZJTKit.plist
├── profiles/                    # 运行时生成：ZJT.json、probe.log
└── scripts/build.sh             # macOS dylib + 注入 + 重签名
```

---

## 3. 三个必须现场标定的未知项

### 3.1 GATT UUID

`ZJTKit` 不写死 UUID，启动时三种来源依次取：

1. `profiles/ZJT.json` 里已标定的 `service` / `tx` / `rx`；
2. 连接后**自动枚举**全部 service 与 characteristic，规则：可写特征作 TX、可通知特征作 RX，优先 128 位自定义 UUID；
3. 兜底：按写入是否返回 error 逐个试。

### 3.2 密码握手

截图规则是"5~16 位字母数字"，设备端必然有校验。三种可能，用 `-probeHandshake` 判定：

| 形态 | 特征 | 处理 |
|---|---|---|
| 明文写入 | 密码字节直接出现在写帧尾部 | 直接复用 |
| 摘要校验 | 写帧固定长度 16/20/32 字节 | 试 MD5 / SHA1 / SHA256（含加盐变体），比对是否与密码相关 |
| 挑战应答 | 连接后设备先下发 nonce，App 回算 | 抓 nonce→response 对，用 2~3 组样本拟合算法；若为纯本地运算则可离线爆破 |

`12345687` 这种键盘序列说明**出厂默认值大概率就是 `12345678`/`888888`**，先试默认值，再谈爆破——8 位纯数字在 BLE 上在线爆破（~20 帧/s）不现实，只在"挑战应答且算法已知"时才做离线爆破。

### 3.3 帧校验

`ZJTFrame` 内置 4 族：`none / sum8 / xor8 / CRC16-MODBUS / CRC16-CCITT`。发送时按 `checkOrder` 依次尝试，收到 ACK 即锁定该算法并写回 profile。开闸帧只有十几字节，穷举代价可忽略。

---

## 4. 构建

### iOS（Theos，产出可注入 .dylib）

```bash
export THEOS=~/theos
cd ZJTKit
make package DEBUG=0            # → .theos/obj/ZJTKit.dylib
# 或只出 dylib：
make DEBUG=0
ls .theos/obj/arm64/ZJTKit.dylib
```

无 macOS 环境时用 Docker：

```bash
docker run -it --rm -v "$PWD":/work -w /work ghcr.io/theos/theos:latest make DEBUG=0
```

### macOS（桌面版，同一份源码直编）

```bash
cd ZJTKit
clang -dynamiclib -fobjc-arc -O2 \
  -framework Foundation -framework CoreBluetooth \
  -install_name @rpath/ZJTKit.dylib \
  Sources/ZJTConfig.m Sources/ZJTFrame.m Sources/ZJTDeviceManager.m \
  -o build/ZJTKit.dylib
clang -fobjc-arc -O2 -framework Foundation -framework CoreBluetooth \
  Sources/*.m -o build/zjtool
```

> macOS 版需要 `NSBluetoothAlwaysUsageDescription` 写在宿主 App 的 Info.plist 里，命令行工具需用有蓝牙权限的签名身份运行。

---

## 5. 注入与启用

### 5.1 注入现有 App（TrollFools / Sideloadly / 越狱）

```bash
# 1) 解包 IPA
unzip -o app.ipa -d work
# 2) 拷贝 dylib 到主二进制同级
cp ZJTKit.dylib work/Payload/Runner.app/
# 3) 加 load command
insert_dylib --inplace --strip-codesig --all-yes \
  @executable_path/ZJTKit.dylib work/Payload/Runner.app/Runner
# 4) 重签名（自签证书或 ad-hoc）
codesign -f -s - --deep work/Payload/Runner.app
# 5) 打包
zip -qr app-zjt.ipa work/Payload
```

TrollFools 直接拖 `ZJTKit.dylib` 到目标 App 即可，无需手动加 load command。

### 5.2 独立使用（不装原 App）

`ZJTKit.dylib` 自带 `CBCentralManager`，任何有蓝牙权限的宿主都能加载：

```objc
void *h = dlopen("/usr/lib/ZJTKit.dylib", RTLD_NOW);
void (*open)(void) = dlsym(h, "ZJTGateOpen");
open();
```

---

## 6. 使用流程（P1 → P2 → P3）

```bash
# ① 侦察：注入后打开原 App，手动依次点：连接 → 手动开闸 → 手动关闸 → 改参数 → 保存
#    每一帧自动落到 /var/mobile/Documents/ZJTKit/probe.log
# ② 生成 profile
zjtool probe --export profiles/ZJT.json
# ③ 回放开闸（不打开原 App，直接一条命令）
zjtool open --sn COPCMD-E10-LS26030038 --pwd 12345678
# ④ 全参数下发
zjtool apply --sn COPCMD-E10-LS26030038 \
  --baud 19200 --data 8 --stop 1 --parity none \
  --led KF --rows 4 --speed 30 --volume 80 --port 2 \
  --ip 192.168.0.10 --lane 出入口 --province 全国 --city 全省
# ⑤ 批量
zjtool scan --filter COPCMD-E10 | xargs -I{} zjtool open --sn {}
```

`probe.log` 每行格式：

```
[15:43:12.318] TX  <CBCharacteristic 0x… uuid=FFF2>  AA 55 01 03 00 00 12 34 5A
[15:43:12.402] RX  <CBCharacteristic 0x… uuid=FFF1>  AA 55 81 01 00 5B
```

---

## 7. 验证与回滚

**验证顺序**（每步都可单独回退，不改变设备状态）：

1. `zjtool scan` 能列出设备 → 证明 BLE 层通；
2. `zjtool probe --read` 能读到设备名/编号 → 证明握手通；
3. `zjtool send --hex <原样回放识别记录查询帧>` → 有回包即帧格式正确；
4. 再发开闸帧。**先做只读，再做写，最后做动作**。

**回滚**：

- 配置类改动前先 `zjtool dump --save backup/<sn>.json`，异常时 `zjtool restore backup/<sn>.json`；
- 参数写错导致屏不亮：`zjtool apply --baud 19200 --data 8 --stop 1 --parity none --port 1`（这是截图里的出厂组合）；
- 注入版异常：直接卸载重装原 App，dylib 随宿主进程消失，不写系统盘。

**安全边界**：`ZJTKit` 只在宿主进程内运行，不常驻、不注册开机项、不改系统分区；探测日志仅写 App 沙盒。

---

## 8. 已知限制

| 限制 | 说明 |
|---|---|
| 需要一次真机侦察 | 没有 profile 时只能靠 UUID 自动枚举 + 校验穷举，成功率取决于设备是否响应未知连接 |
| BLE 在线爆破不可行 | 8 位纯数字需 ~58 天@20fps，方案不走这条路，走默认口令 + 离线算法爆破 |
| 1.5 停止位 | 若设备固件实际只支持 1，下发 1.5 会导致屏无显示，`ZJTConfig` 里已加合法性告警 |
| iOS 后台 | 宿主进入后台 10s 后 BLE 写会被挂起，长任务需在前台或申请 `bluetooth-central` 后台模式 |

---

## 9. 滚动密码（rolling code）支持

设备若每次连接换一个新口令，固定回放就失效。`ZJTRolling` 负责判定它属于哪一族、能不能外推。

### 9.1 四种模型与处置

| 模型 | 判据 | 能否预测 |
|---|---|---|
| `Fixed` 固定码 | 所有样本相同 | 不需要，直接回放 |
| `LCG` 线性同余 | 二阶差分恒定 | **能**，三样本解出 a/c/m 后无限外推 |
| `Counter` 计数递增 | 一阶差分恒定 | 缺 secret 不能，需提密钥 |
| `TimeHash` 时间哈希 | 与时间窗相关、无固定差分 | 弱算法（无盐哈希）可完全搜索命中 |
| `Challenge` 挑战应答 | 同一时间窗出现多个不同码 | 必须先抓 nonce→response 对 |
| `KeeLoq` HCS301 | 非纯数字二进制跳码 | 命中内置弱密钥表即可任意生成 |

### 9.2 用法

```bash
# ① 直接从抓包日志里抽样本（TX 帧中的连续 ASCII 数字串）
zjtool roll --trace ZJTKit/trace.log

# ② 手工给样本（码@时刻）
zjtool roll --samples "12345687@15:43:12,23456719@15:44:02,34567831@15:45:07" --predict 5

# ③ 弱算法搜索：tokens × 时间窗 × 3 种哈希 × 6 种拼接 × 4 种截断
zjtool roll --trace trace.log --brute --tokens "COPCMD-E10-LS26030038,888888,A0622130" \
            --windows 1,30,60 --len 8 --predict 3

# ④ KeeLoq：自检 + 弱密钥匹配 + 口令派生密钥
zjtool keeloq --plain 0x12345678 --cipher 0x5D4C3A29 --pwd 12345678
```

### 9.3 判定优先级

1. **先看是不是 LCG**——小厂滚动码一半是 `x = (a*x + c) % 10^8`，三样本即解；
2. **再跑弱算法搜索**——无盐哈希（`md5(sn + 时间窗)` 取 6~8 位）能直接命中，命中后完全可预测；
3. **再看是否挑战应答**——同一时间窗出现多个码 = 依赖 nonce，纯回放与预测都无效，必须抓 nonce；
4. **最后才谈密钥提取**——真加密（HMAC-SHA1/TOTP、KeeLoq 全密钥）在密钥未知时不可预测，这是设计目的。此时路径是：`strings` 扫二进制常量 → Frida dump 运行时内存 → 用 `ZJTRolling` 的 `secret` 字段回填。

### 9.4 内置算法

- HOTP/TOTP 结构（HMAC 截断）通过 `digest:hash:trunc:length:` 覆盖 md5/sha1/sha256 × 4 种截断；
- KeeLoq 完整 528 轮实现（NLF `0x3A5C742E`），含加解密互逆自检；
- LCG 用扩展欧几里得求模逆解参数；
- 8 个出厂弱密钥候选 + ASCII 口令直接展开为 64-bit key（设备常把 8 字符口令当 key）。

---

## 10. 云端编译（不在本机装 Xcode 也能拿到 .dylib）

`.github/workflows/build.yml` 已配好：推上去就跑，两个 job 并行。

| Job | Runner | 产物 |
|---|---|---|
| `macos` | macos-14 | `ZJTKit.dylib`（可 dlopen）+ `zjtool` |
| `ios` | macos-14 + Theos + iPhoneOS16.5 SDK | `ZJTKit.dylib`（arm64/arm64e，可注入 IPA） |
| `release` | 打 tag 时 | 两种 dylib 自动挂到 GitHub Release |

### 10.1 三种触发方式

**A. 本地有 git/gh**
```bash
git init && git add -A && git commit -m "ZJTKit v1.1.0"
git remote add origin https://github.com/<you>/ZJTKit.git && git push -u origin main
gh release create v1.1.0 --title "ZJTKit v1.1.0" --notes-file CHANGELOG.md
```

**B. 只有 token（无 git）**
```powershell
$env:GH_TOKEN = "ghp_xxx"      # classic PAT，勾 repo + workflow
.\scripts\publish.ps1 -Owner <you> -Tag v1.1.0
```
脚本做完全套：建仓 → 上传 → 触发 Actions → 轮询 → 下载 artifact → 解出 dylib 到 `dist\`。

**C. 纯网页**
New repository → 上传本目录全部文件（`.github/` 必须带上）→ Actions 自动开跑 → 跑完在 Artifacts 里直接下 `ZJTKit-ios-dylib`。

### 10.2 CI 里做的自检

`./build/zjtool keeloq --plain 0x12345678` 会跑 KeeLoq 加解密互逆校验；`nm -gU` 打印 C 导出符号。任一失败即构建红。

### 10.3 拿不到产物时看哪里

- `ios` job 失败 → 多半是 Theos SDK 没下全，看 `git sparse-checkout` 那步日志；
- `macos` job 失败 → 看 `xcrun --sdk macosx --show-sdk-path` 是否为空（runner 镜像问题）；
- artifact 为空 → `if-no-files-found: error` 会直接报红，不会静默成功。


