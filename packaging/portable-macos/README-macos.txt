# ARTEX (macOS) — {{ARCH}}

## 目录

```
artex-arm64          主程序（Apple Silicon：M1/M2/M3/M4）        ← universal / arm64 包才有
artex-amd64          主程序（Intel Mac）                          ← universal / x86_64 包才有
start-artex.sh       推荐入口（自动选架构、导环境变量、应用默认配置）
start.sh             守护启动脚本（底层入口，由 start-artex.sh 调用）
install-deps.sh      一键装依赖：Homebrew 的 PG16/Python/nmap/JDK，
                     在包内 initdb，建 artex 库，建 Python venv
README-macos.txt     本文件
config.example.json  配置模板（install-deps.sh 会自动生成 config.json）
requirements.txt     Python 工具清单（impacket / netexec / pypykatz / sqlmap）
defaults.sql         部署者默认配置（破甲 4 套 / 拦截规则 8 条）
data/tools/          随包工具（当前架构的二进制）
  nuclei / httpx / katana / naabu / subfinder / dnsx
  ffuf / chisel / suo5 / ksubdomain / frpc / frps
  wordlists/         目录、子域、端口字典
skills/              技能库
redteam/             知识库（knowledge.db + pocs/）
  toolkit/           冰蝎 / 哥斯拉 / OneForAll / linpeas / dirsearch 字典
```

`data/tools/` 里的工具由 ARTEX 启动时自动登记（`[autobind] 已登记 N 个随包工具`），
agent 会直接用绝对路径调用，不需要你配 PATH。

## 首次使用

```bash
cd ARTEX-0.3.46-macOS

# 1. 补执行位（从压缩包解出来后必须做一次）
chmod +x artex-* *.sh

# 2. 装依赖并初始化数据库（需要 Homebrew 和联网，约 3-5 分钟）
./install-deps.sh

# 3. 启动
./start-artex.sh

# 4. 浏览器打开 http://127.0.0.1:8787
#    首次进入会引导设置管理员密码
#    然后到「系统 → API KEY 配置」填模型 Key
```

没装 Homebrew 的先装：

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
```

## 默认配置

`install-deps.sh` 只建库、写随机密码；破甲与拦截的默认值由 `start-artex.sh`
在面板就绪后应用一次（控制台会打印「已应用部署者默认配置」）。之后你在面板里
改的设置持久保存，重启不覆盖。

想恢复出厂默认：

```bash
PGPASSWORD=$(cat .pgpass.generated) psql -h 127.0.0.1 -U postgres -d artex \
  -c "delete from settings where key='defaults.deployment_state'"
```

然后重启。

## 停止

```bash
# 停 ARTEX
pkill -f 'ARTEX-0.3.46|./artex'

# 停 PostgreSQL
pg_ctl -D "$(pwd)/pgdata" stop
```

## 授权

首次启动如果提示「ARTEX 未授权」，说明包里没有 `license.dat`。

1. 把提示里的 **设备 ID**（16 位）和 **网卡标识**（12 位）发给分发者
2. 拿到 `license.dat` 后放到本目录（与 `start-artex.sh` 同级）
3. 重新 `./start-artex.sh`

授权绑定这台机器的设备指纹与网卡。换机器或换网卡要重新签发。

## 说明

- **PostgreSQL 数据目录在包内 `pgdata/`**，用 Homebrew 的 PG16 初始化。
  不要拷 Windows 版的 `pgdata` 过来，数据和平台绑定。
- **包里不带扫描器二进制**。`redteam/toolkit` 里在 Windows 包中是 Windows 版
  的 exe，macOS 跑不了，所以这个包里没有。需要的工具用 Homebrew 装
  （`nmap` 已由 `install-deps.sh` 装上），或按 `skills/redteam-kit-host-notes`
  的指引用本机可用的替代。
- **冰蝎/哥斯拉是 Java jar**，`install-deps.sh` 会装 openjdk。
- 一定要用 `./start-artex.sh` 启动，别直接跑 `./artex-*`——
  前者会导出知识库路径、加 venv 到 PATH、并拉起 PostgreSQL。
- 如果 macOS 提示「无法打开，因为无法验证开发者」：

  ```bash
  xattr -dr com.apple.quarantine .
  ```

  或者「系统设置 → 隐私与安全性 → 仍要打开」。

- **Intel 版（x86_64）在 Apple Silicon 上跑需要 Rosetta 2**：
  ```bash
  softwareupdate --install-rosetta --agree-to-license
  ```
  但 Apple Silicon 机器用 arm64 版更快，没必要走这条路。

忘记网页登录密码
  密码以 bcrypt 哈希存在数据库里，取不回明文。清掉重设：
    1. ./start-artex.sh 把服务跑起来（数据库要在线）
    2. ./reset-password.sh，按提示输入 y
    3. 重启 ./start-artex.sh
    4. 打开页面，会要求重新设置密码
