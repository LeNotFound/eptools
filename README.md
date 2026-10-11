# eptools

轻量、可靠的校园网（ePortal / Dr.COM）自动化认证、下线与全天候后台守护脚本工具集。

适用于 Linux 服务器、软路由、树莓派（Raspberry Pi）以及台式机等各种无人值守环境。

---

## 特性亮点

- **有线 / 无线双模自适应**：
  - 自动识别当前默认路由网卡（`eth0`, `enp0s31f6`, `wlan0` 等），免除手动填网卡的烦恼。
  - 针对校园网有线/无线网关策略差异，提供智能容灾回退机制（当 `login_method` 发生 `Radius认证超时` 时，自动在有线模式 `0` 与无线模式 `1` 之间重试）。
- **全自动保活守护进程 (`campus_watchdog.sh`)**：
  - 分层网络故障排查与自愈机制：链路层异常优先自愈，认证层掉线先软重连（Soft Reconnect），再硬重连（Hard Reconnect，带静默冷却期避开网关限流）。
  - 针对树莓派等博通无线芯片提供驱动重载级自愈。
- **开机自启 (`systemd`)**：
  - 配套 `campus-auth.service`，开机秒连、守护进程崩溃秒重启。
- **安全防泄露**：
  - 内置 `.gitignore`，防止包含账号密码的 `eportal.conf` 和日志误上传。

---

## 目录结构

```text
.
├── eportal.conf.example       # 配置文件模板
├── eportal_login.sh           # 校园网快速登录脚本
├── eportal_logout.sh          # 校园网快速下线脚本
├── campus_watchdog.sh         # 全天候自动化网络保活守护脚本
├── campus-auth.service        # systemd 服务配置模板
└── README.md
```

---

## 快速使用

### 1. 配置账号与密码

从示例文件复制一份正式配置文件并配置权限：

```bash
cp eportal.conf.example eportal.conf
chmod 600 eportal.conf
```

编辑 `eportal.conf`，填入你的账号与密码：

```bash
# 必填: 认证网关基础地址
EPORTAL_BASE_URL="http://172.16.3.200:801"

# 必填: 账号与密码
EPORTAL_USER_ACCOUNT="你的学号/账号"
EPORTAL_USER_PASSWORD="你的密码"

# 可选: 网卡名称 (留空则自动检测默认路由网卡)
EPORTAL_NET_IFACE=""

# 可选: 认证方式 (有线网络推荐 0，无线网络推荐 1)
EPORTAL_LOGIN_METHOD="0"
```

> **提示**：如果密码含有 `$`, `"`, `` ` ``, `\`，需按 Bash 规则进行转义（如 `pa$$word` 填写为 `pa\$\$word`）。

### 2. 手动测试登录与下线

```bash
chmod +x *.sh

# 登录
./eportal_login.sh

# 下线
./eportal_logout.sh
```

---

## 配置全天候后台守护（systemd）

将 `campus_watchdog.sh` 注册为系统服务，实现服务器开机自启与掉线自动重连：

1. 复制服务模板到系统目录：
   ```bash
   sudo cp campus-auth.service /etc/systemd/system/
   ```

2. 根据实际脚本所在目录修改配置文件中的路径与用户（例如用户为 `hydro`，目录为 `/home/hydro/eptools`）：
   ```ini
   [Service]
   User=hydro
   WorkingDirectory=/home/hydro/eptools
   ExecStart=/bin/bash /home/hydro/eptools/campus_watchdog.sh
   ```

3. 重新加载并启动服务：
   ```bash
   sudo systemctl daemon-reload
   sudo systemctl enable --now campus-auth.service
   ```

4. 查看服务状态与日志：
   ```bash
   sudo systemctl status campus-auth.service
   tail -f watchdog.log
   ```

---

## License

MIT
