# ARTEX 0.4.8 研究与互操作性资料

> 本仓库用于**安全研究与互操作性分析**，公开存档 ARTEX 0.4.8 的发行包、AGPL 源码树，以及一份对启动授权校验做的**可复现补丁**。
> 所有内容按上游 **AGPL-3.0** 再分发。**修改处已在 [MODIFICATIONS.md](MODIFICATIONS.md) 中逐条列明**（AGPL §5 要求）。

---

## 这是什么

[ARTEX](https://github.com/Autumn-27/artex) 是一个「LLM 驱动的自主渗透测试系统」控制台，官方发行 Linux / Windows 成品包，并在启动时校验 **Ed25519 签名的授权码**（绑定设备指纹与网卡）。

本仓库做三件事：

1. **存档上游 AGPL 源码树** —— `ARTEX-private` 分支（`VERSION` = 0.4.3），即厂商自行移除授权闸后的构建源码，用来对照授权实现与业务逻辑。
2. **分析授权机制** —— 给出校验链、数据结构布局与可复现的分析方法（见下文「授权机制」）。
3. **提供可复现补丁** —— `patch_artex.py`，对一个函数的最少字节改写，使授权校验恒通过；并把该补丁应用到 0.4.8 Linux 发行包后一并提供（见 Release）。

---

## 仓库内容

| 路径 | 说明 |
|---|---|
| `./` | 上游 AGPL 源码树（`ARTEX-private`，1695 个文件）。已剔除压缩包内自带的 `.git`（其中仅 2 个初始提交，无敏感历史） |
| `patch_artex.py` | 可复现补丁器：校验构建哈希与函数序言，命中才改写；支持 `--check` 只验不改 |
| `MODIFICATIONS.md` | AGPL §5 要求的修改声明（改了什么、何时、为什么） |
| `SHA256SUMS.txt` | Release 三个附件的校验和 |
| `README-upstream.md` | 上游原始 README（保留以维持署名与文档完整性） |

Release 附件（不放进 git 历史，因单文件超过 git 托管限制）：

| 附件 | 说明 |
|---|---|
| `ARTEX-0.4.8-v2-linux-x64.tar.gz` | Linux x64 发行包。**已换入打过授权补丁的 `artex`**，并抹除包内明文数据库口令 |
| `ARTEX-private.zip` | 上游 AGPL 源码压缩包（原始形态） |
| `ARTEX菠菜专武（带武器库）.7z` | Windows 成品 + 武装库。**无 `config.json`/`license.dat`/`jwt.key`**（首启才生成），但内含厂商自用的 Behinder 示例库 `data.db`，其中有 2 个历史 IP，见「已知残留」 |

---

## 授权机制（分析结论）

发行包内授权校验的形态：

```
ARTEX-<base32(payload)>-<base64url(signature)>
payload = client|expiry(YYYYMMDD)|machine|mac
signature = Ed25519(priv, payload)      # 公钥 //go:embed pub.key 编进二进制
```

- **非对称**：包内只有公钥，因此无法自行签发授权码（这是作者从旧版 HMAC 升级到 Ed25519 的目的）。
- 校验入口为一个函数：`github.com/Autumn-27/artex/server.(*Manager).LicenseState`
  - 返回 0x78 字节结构体，`+0x00` 为 `Active`（bool）
  - `requireLicense` / `licenseActive` / `licenseStatus` 三个下游全部消费它
  - 反篡改（`IntegrityViolated`）、反调试、`hostileToolScan` 与 Ed25519 验签**都写在它内部**
- 二进制为 Go 1.27.0 静态 ELF，已 strip，但 pclntab 完整（32865 个函数可恢复）。
  注：GoReSym 3.4.1 无法解析 Go 1.27（[issue #90](https://github.com/mandiant/GoReSym/issues/90)），需自行解析 pclntab。

### 补丁原理

把 `LicenseState` 入口替换成直筒存根 —— **清零 0x78 字节结果区 → `Active=1` → `ret`**，共 83 字节：

```
31 c0                          xor eax,eax
48 89 44 24 08 ... 48 89 44 24 78   15 × mov [rsp+off],rax   (清 0x78 结果区)
c6 44 24 08 01                 mov byte [rsp+8],1        (Active = true)
c3                             ret
```

- 刻意**不使用跳板指令**（无 jmp/call），避开 `looksLikeTrampoline` 检测。
- 结果区基址恒为入口 `8(%rsp)`（ABI0），receiver 位于 `0x80(%rsp)`，正好在覆盖范围之外。
- 其余 32864 个函数一字节未动。

用法：

```bash
python patch_artex.py <原版 artex> <输出 artex>      # 打补丁
python patch_artex.py <原版 artex> <输出> --check    # 只校验不改写
```

---

## 已知残留（未清理项）

- **Windows 包内的 `data.db`**：`redteam/toolkit/Behinder_v4.1/data.db` 是 Behinder 的示例库，
  `Host` / `hostEntity` 表含厂商自用测试机的 2 个 IP（`119.3.22.174`、`10.211.55.9`）。
  该库 `shellentity` 表为 0 行，不含任何走马密码或凭据。
  因 7z 为 solid 归档，删除单个文件需整体重压缩，故保留原样并在此声明。
- **发行包 `config.json` 已脱敏**：原值为厂商默认的本地 PostgreSQL 口令，已替换为
  `CHANGE_ME_STRONG_PASSWORD`。**部署前必须改成你自己的强口令**。

---

## 免责与使用边界

- 本仓库内容按 **AGPL-3.0** 提供，不附带任何担保。
- 发行包内的二进制厂商声明为「proprietary / 禁止逆向」，而其**源码分发声明为 AGPL-3.0**。
  本仓库以上游源码随附的 AGPL-3.0 为再分发依据，并完整保留许可证与修改声明。
  *该二许可证冲突属上游自身问题，本仓库不对其法律状态作判断。*
- **打补丁后的二进制仅用于学习与互操作性研究**。请勿用于未经授权的商业用途；
  在你所在司法辖区内的合规性由使用者自行负责。
- ARTEX 是渗透测试平台，其武装库包含现实攻击工具。**仅在你有明确授权的目标上使用**。

---

## 上游署名

- 上游项目：[`github.com/Autumn-27/artex`](https://github.com/Autumn-27/artex)
- 本仓库源码树来源：`ARTEX-private` 快照（`VERSION` 0.4.3），压缩包内初始提交注明
  取自 `wdq1314070-bit/ARTEX-private@33198d30`
- 许可证：GNU Affero General Public License v3.0（见 [LICENSE](LICENSE)）
- 前端 `web/LICENSE`：MIT（Copyright © 2024 Mohammed Arham Khan）
