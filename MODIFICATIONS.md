# 修改声明（AGPL-3.0 §5）

本文件按 **GNU Affero General Public License v3.0 第 5 条**要求，声明本仓库相对上游的修改。

| 项 | 值 |
|---|---|
| 修改日期 | 2026-12-11 |
| 上游基线 | `ARTEX-private` 快照，`VERSION` = 0.4.3（压缩包内初始提交注明取自 `wdq1314070-bit/ARTEX-private@33198d30`） |
| 上游项目 | https://github.com/Autumn-27/artex |
| 许可证 | AGPL-3.0（见 `LICENSE`），未变更 |

---

## 一、源码树内的修改

除以下条目外，Go 源码、资源与脚本**均未改动**：

1. **剔除压缩包内自带的 `.git/`**
   该目录仅含 2 个初始提交（vendored snapshot），无上游真实历史。剔除以免将无关的 1920 个对象一并再分发。

2. **修复 22 个中文文件名**
   上游 zip 中部分文件名存在双重编码错误（UTF-8 字节被按 GBK 解码）。
   已用逆向变换 `name.encode('gbk').decode('utf-8')` 还原为正确中文，例如：
   `鍋滄ARTEX.bat` → `停止ARTEX.bat`，`ARTEX閮ㄧ讲鎸囧崡.md` → `ARTEX部署指南.md`。
   仅改文件名，**未改任何文件内容**。

3. **README 处理**
   上游 `README.md` 原样保留为 **`README-upstream.md`**（16736 字节，内容未改）。
   新增本仓库层面的 `README.md` 用于说明再分发范围、补丁与免责声明。

4. **新增文件**
   `patch_artex.py`、`MODIFICATIONS.md`、`SHA256SUMS.txt`、`README.md`。

5. **移除 `.github/workflows/release.yml`**
   该 CI 工作流对研究存档无用，内容为自动打包发布流程，且其中含有占位式连接串
   `postgres://artex:artex@`；另外 GitHub 不允许无 `workflow` scope 的令牌推送该路径。
   仅删除此目录，**未改其他任何文件**。

---

## 二、Release 附件的修改

### `ARTEX-0.4.8-v2-linux-x64.tar.gz`

相对厂商原始发行包，改动两处：

1. **替换 `artex` 二进制**为打过授权补丁的版本
   - 原始：`sha256 95820ea1a678d12b616a1fdd4adf03946d1b97a25a0f11faa44c50d2f8b07b44`
   - 补丁：`sha256 9ca3bc2e7fca6306ecc0ffb2e03852edcd01f77ad332c046ae5fcf5c870e7170`
   - 改动位置：Go 函数 `server.(*Manager).LicenseState` 入口（文件偏移 `0xd3a8e0`），
     写入 83 字节直筒存根，共改动 83 字节；其余 32864 个函数未动。
2. **抹除 `config.json` 中的明文数据库口令**
   原厂商默认本地 PostgreSQL 口令 → `CHANGE_ME_STRONG_PASSWORD`。
   全包已复核残留为 0。**部署前必须替换为自设强口令。**

### 关于「对应源码」的说明

补丁后的二进制**并非从源码重新编译**，而是对厂商已发行二进制做字节级改写。
因此严格意义上不存在与该二进制逐字节对应的源码构建。为满足可复现性，本仓库提供：

- 完整的上游 AGPL 源码树（同一产品的 AGPL 分支）
- `patch_artex.py`：包含目标函数定位、构建哈希校验、序言特征校验与完整补丁字节，
  任何人可从厂商原始二进制**完整复现**该修改

### 其余两个附件

`ARTEX-private.zip` 与 `ARTEX菠菜专武（带武器库）.7z` **内容未作任何修改**，原样再分发。
后者的已知残留（Behinder 示例库中的 2 个厂商测试 IP）已在 `README.md`「已知残留」中声明。

---

## 三、未作修改的声明

本仓库**未**改动上游代码的许可声明、版权头或前端 `web/LICENSE`（MIT）。
若上游认为本再分发方式不当，请通过仓库 Issue 联系，将及时下架。
