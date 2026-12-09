# Changelog

## v1.1.0 (CI)
- ���� .github/workflows/build.yml��macOS �� Theos ˫ job �ƶ˱��룬tag �Զ��� Release
- ���� scripts/publish.ps1����ƾ PAT ��ɽ���/�ϴ�/����/�ش� dylib

## v1.1.0 �?滚动密码模块

### 新增
- `ZJTRolling`：滚动密码分�?/ 预测 / 密钥恢复
  - 六类模型自动判定：`Fixed` / `Counter` / `TimeHash` / `Challenge` / `LCG` / `KeeLoq`
  - LCG 参数求解（扩展欧几里得求模逆），三样本即可无限外推
  - 弱算法搜索：tokens × windows × 3 哈希 × 6 拼接模板 × 4 截断方式，命中即完全可预�?  - KeeLoq（HCS301）完�?528 轮加解密 + 出厂弱密钥候选表 + ASCII 口令派生 64-bit key
  - `ZJTRollingSample +fromTraceFile:` 从抓包日志自动抽取候选口令样�?- CLI：`zjtool roll`（analyze / brute / predict）、`zjtool keeloq`（自检 / 密钥匹配�?- 构建：Makefile �?build.sh 纳入 `Sources/ZJTRolling.m`

### 变更
- `README.md` 增补�?9 章「滚动密码支持」，含判定优先级与提密钥路径

## v1.0.0 �?首个版本

### 新增
- `ZJTKit` 核心：BLE 扫描 / 连接 / 密码握手 / 配置读写 / 闸机动作�?9 个功�?API + 5 �?C 导出
- `ZJTFrame`：帧构�?+ 4 族校验算�?+ 算法反推 + 候选帧自动判定
- `ZJTConfig`：配置模型、序列号命名解析、合法性校验（�?1.5 停止位告警）
- `Tweak.xm`：收发帧 hook、注入即用的开闸悬浮球、类名枚�?- `zjtool` CLI：scan / open / close / enter / exit / trigger / apply / send / probe / rec / dump / restore
- `scripts/build.sh`（macOS 直编 + Theos）、`scripts/inject.sh`（IPA 注入重签�?- `PROTOCOL.md`：协议标定手册（UUID / 帧结�?/ 校验 / 握手 / profile schema�?