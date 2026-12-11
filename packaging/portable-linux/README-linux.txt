ARTEX (Linux amd64)

目录
  artex               主程序（linux/amd64，已内嵌前端）
  start.sh            守护启动脚本（底层入口）
  start-artex.sh      推荐入口：导出 KB/工具路径与 venv 后再启动
  install-deps.sh     一键装系统包、初始化 PostgreSQL、装 Python 工具、生成 config.json
  config.example.json 配置模板
  requirements.txt    Python 工具清单
  skills/             技能库
  redteam/            知识库（knowledge.db + pocs/ + skills/ + toolkit/）

首次使用
  1. chmod +x *.sh artex
  2. ./install-deps.sh     # 需要 root/sudo 与联网
  3. ./start-artex.sh
  4. 打开 http://127.0.0.1:8787 ，首次进 /setup 设密码

默认配置
  install-deps.sh 只建库、写密码；破甲与拦截的默认值由 start-artex.sh
  在面板就绪后应用一次（控制台会打印「已应用部署者默认配置（破甲开关全开 /
  预设 4 套 / 拦截规则 8 条）」）。之后你在面板里改的设置持久保存，重启不覆盖。
  想恢复出厂默认：delete from settings where key='defaults.deployment_state' 后重启。

说明
  - config.json 由安装脚本生成，数据库密码写在 .pgpass.generated（0600）
  - knowledge_dir 指向本包 redteam，绝对路径
  - toolkit 内是 Linux 版侦察/扫描/隧道工具；冰蝎、哥斯拉为 jar，需 JDK（脚本会装）
  - 一定要用 start-artex.sh 或 start.sh 启动，别直接跑 ./artex
  - 若从 Windows 复制过来，注意执行 chmod +x；解压工具可能丢失可执行位

忘记网页登录密码
  密码以 bcrypt 哈希存在数据库里，取不回明文。清掉重设：
    1. ./start-artex.sh 把服务跑起来（数据库要在线）
    2. ./reset-password.sh，按提示输入 y
    3. 重启 ./start-artex.sh
    4. 打开页面，会要求重新设置密码


公网服务器安全加固
────────────────────────────────────────────────────────
如果这台机器有公网 IP，装完请务必跑一次：

    sudo bash harden-server.sh --yes

它会做三件事：
  · SSH 只允许密钥登录（密码登录关闭；没有公钥时会自动跳过，不会锁死）
  · 封掉 ARTEX 内部用的代理端口（1080/9050/19446 等，这些不该对公网开）
  · 收紧 config.json 权限到 600，并装一个清理 /tmp 的定时任务

为什么要跑：
  实测一台公网 VPS 跑了两个月，SSH 累积 6.4 万次暴力破解尝试，还出现过
  陌生 IP 的 root 会话。渗透测试期间 ARTEX 会起几十个靶场/OOB 服务，
  它们默认绑 0.0.0.0 且无鉴权，属于"知道地址就能用"的状态。

跑之前先准备好公钥：
    ssh-keygen -t ed25519                  # 在你自己的电脑上生成
    # 把 ~/.ssh/id_ed25519.pub 内容追加到服务器的 ~/.ssh/authorized_keys

回滚：脚本结束时会打印回滚命令，所有改动都有备份。
