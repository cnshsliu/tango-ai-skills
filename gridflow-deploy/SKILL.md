---
name: gridflow-deploy
description: 自动部署 GridFlow 算力集群管理平台到一组 Ubuntu GPU 服务器。先询问安装包(tgz)位置，检查操作电脑环境与网络下载能力，探测集群各节点的 Ubuntu 版本与 GPU，汇总机器清单交用户确认，确认后自动完成主节点 + 全部被管机 Agent + SNMP 监控的整集群部署。触发词：部署 GridFlow、安装算力集群、deploy gridflow cluster、装集群。
---

# GridFlow 集群自动部署

把 GridFlow 算力集群管理平台一键部署到一组同一内网的 Ubuntu GPU 物理机：
一台作**主节点**（MySQL + Web/API + 调度），所有机器（含主节点）作**被管机**（Agent + SNMP 监控）。

> 脚本在本 skill 的 `scripts/` 目录。所有脚本从**操作电脑**（运行 Tango 的机器）执行，通过 SSH 操作集群节点。
> 部署模型：主节点按各被管机真实 IP 采集指标；容器化部署，ssh 登出不中断。

## 前提（务必先核对）

- 操作电脑可**免密 SSH** 到每台候选节点；节点用户需有 **sudo**（免密最佳；需密码者技能用**一次密码自动批量配置免密**；完全无 sudo 须管理员授予）。
- 节点为 **Ubuntu**（22.04/24.04）、x86_64、有 NVIDIA GPU。**驱动与 docker 无需预装**——技能从操作电脑离线包自动安装（驱动装完自动重启节点）。
- **操作电脑可联网**（下载镜像与 apt 包准备离线包，需有 docker）；**节点同内网、可不联网**——所有包由操作电脑下载后复制到节点离线安装，节点不自行下载。
- 已持有 GridFlow 安装包 `gridflow-<版本>.tgz`（向交付方索取）。

## 部署流程（严格按序，确认前不得部署）

> **每步必检**：每一步完成后必须检查确认结果（脚本成功标记或完备性检查 `ok:true`），**通过才进入下一步**；失败则停止、报告原因、修复后重试该步，绝不带错推进。

| 步骤 | 完成判据（通过才继续） |
|---|---|
| 1 安装包 | 文件存在 + SHA256 一致 + 含 gridflow-app.tar/snmp/deploy |
| 2 环境 | `check_env.sh` 输出 `RESULT=READY` |
| 3 节点文件 | `parse_nodes.sh` exit 0（无非法行） |
| 4 探测+sudo | 各节点 reachable；sudo 处理后重探全部 root/nopasswd（none 节点除外） |
| 5 用户确认 | 用户明确确认节点/主节点/密码 |
| 6 离线包 | `prepare_artifacts.sh` 输出 `PREPARE_OK` |
| 7 驱动 | 每节点 `install_driver.sh` 输出 `DRIVER_OK`/`DRIVER_SKIP` |
| 8 主节点 | `deploy_master.sh` 输出 `MASTER_VERIFIED ok:true` |
| 9 被管机 | 每节点 `deploy_agent.sh` 输出 `AGENT_VERIFIED ok:true` |
| 10 整集群 | `check_node.sh` 全部 `ok:true` |


### 步骤 1 · 询问并校验安装包
向用户询问安装包路径。校验：
```bash
ls -la <pkg.tgz>
shasum -a 256 <pkg.tgz>     # 如有 .sha256 文件则比对
tar -tzf <pkg.tgz> | head   # 确认含 gridflow-app.tar / snmp/ / deploy/
```
记录版本号（包内 VERSION）。**安装包路径必须由用户提供，不要臆测。**

### 步骤 2 · 检查操作电脑环境与网络
```bash
bash <skill>/scripts/check_env.sh
```
必须 `RESULT=READY`。重点确认**网络下载能力**（PyPI / daocloud / GitHub / npm 可达）。
任一 FAIL（尤其网络）→ 停止，提示用户先解决，不要继续。

### 步骤 3 · 获取集群节点清单文件
请用户准备一个节点清单文件（参考 skill 内 `nodes.txt.example`），**一行一个 `user@IP`**；空行忽略，首个非空字符为 `#` 的行为注释行（`#` 前可有空格）亦忽略。
**除注释行与空行外的第一行（首个合法节点）即主节点**，其余为被管机。
向用户询问该文件的**完整路径**，然后校验格式：
```bash
bash <skill>/scripts/parse_nodes.sh <nodes_file>
```
- stdout 输出合法节点（保持文件顺序，**第一个为主节点**）；stderr 报告非法行与统计。
- 若 exit 1（有非法行或无合法节点），把错误行反馈用户修正后重试；全部合法才继续。
- 不要自行假设节点；以文件为准。

### 步骤 4 · 探测各节点（OS / Ubuntu / GPU）
对每个节点：
```bash
bash <skill>/scripts/probe_node.sh <ssh_host>
```
收集每节点 JSON：reachable / hostname / ip / os / ubuntu_version / arch / **kernel** / gpus(型号+显存) / gpu_count / docker / sudo_mode / disk_free_gb / nvidia_toolkit。**记录各节点 kernel 版本**（去重）供步骤 6 下载匹配 headers。
**过滤**：reachable=false、非 Ubuntu、gpu_count=0 的节点标记为不可用并说明原因。

**sudo 自动配置（尽量减少人工）**：部署需免密 sudo（或 root）。按 `sudo_mode` 自动处理，**用户只需提供一次 sudo 密码**：
- `root`/`nopasswd`：已就绪，跳过。
- `password`（有 sudo 但需密码）：**向用户索取一次 sudo 密码**（各节点相同即可），批量自动配置免密：
  ```bash
  printf '%s\n' '<sudo密码>' | bash <skill>/scripts/setup_sudo_batch.sh <nodes_file>
  ```
  脚本逐台写 NOPASSWD（密码经 stdin，不落日志），已免密的自动跳过。配置后这些节点变为 nopasswd。
- `none`（完全无 sudo）：无法自动提权，**列出这些节点告知用户须管理员/root 授予 sudo**，其余节点可继续。
- 处理后重新探测；除 `none` 节点外全部 root/nopasswd 即可部署。`none` 节点剔除或待管理员处理后重跑。

### 步骤 5 · 汇总机器清单 → 用户确认（关键闸门）
把探测结果整理成表格呈现给用户：

| 节点 | IP | Ubuntu | GPU | 卡数 | docker | sudo | 可用 |
|---|---|---|---|---|---|---|---|

明确询问用户：
1. 确认参与部署的节点（可剔除）；
2. 指定哪台作**主节点**（默认文件第一行）；
3. 确认 admin 初始密码（默认 `GridFlow@2026`，建议用户改）。

**必须得到用户明确确认后才进入步骤 6。未确认绝不部署。**

### 步骤 6 · 准备离线安装包（仅在操作电脑下载）
**所有节点所需的包只在操作电脑下载一次**，之后复制到各节点离线安装（节点不联网）。把步骤 4 探测到的各节点**内核版本**（`uname -r`，去重）作为参数传入，以下载匹配的 linux-headers 供驱动编译：
```bash
bash <skill>/scripts/prepare_artifacts.sh ./gridflow-artifacts <内核1> <内核2> ...
```
产物：`mysql.tar` + `debs/docker`（docker.io）+ `debs/base`（snmpd/snmp/nvidia-container-toolkit）+ `debs/nvidia`（NVIDIA 驱动+dkms+headers+gcc/make）。应用镜像 `gridflow-app.tar` 已在安装包内。

### 步骤 7 · 离线安装 NVIDIA 驱动（无可用驱动的节点）
对每台节点（已有可用驱动者自动跳过）：
```bash
bash <skill>/scripts/install_driver.sh <node_ssh> ./gridflow-artifacts
```
节点无驱动时：复制驱动 deb → 离线 `dpkg -i` + dkms 编译内核模块 → **自动重启节点**。重启后操作机**先确认节点下线、再等待其重新上线**，确认恢复并验证 `nvidia-smi` 通过后才继续部署；超时未恢复则报 DRIVER_FAIL 停止。
输出 `DRIVER_OK`/`DRIVER_SKIP`/`DRIVER_FAIL`。FAIL 多因 headers 与节点内核不匹配，确认 prepare 传入了正确内核版本。

### 步骤 8 · 离线部署主节点
```bash
bash <skill>/scripts/deploy_master.sh <master_ssh> <pkg.tgz> ./gridflow-artifacts 18765 13306 '<admin_pw>'
```
操作电脑把镜像/deb 复制到主节点，节点离线 `docker load` + `dpkg -i`，完成 GPU 运行时 + MySQL + 建表 + 主节点 + admin。**装完自动清理节点上复制的安装包**。

### 步骤 9 · 离线逐台部署被管机 Agent（含主节点自身）
对每台确认节点（复用同一份离线包）：
```bash
bash <skill>/scripts/deploy_agent.sh <node_ssh> <pkg.tgz> ./gridflow-artifacts <master_ip> <node_ip> 18765
```
`<master_ip>`/`<node_ip>` 用步骤 4 探测到的真实 IP。节点离线装镜像/deb + snmpd + Agent，**装完自动清理节点复制包**。

### 步骤 10 · 验证整集群（完备性检查）
对主节点跑 `check_node.sh <master> master`、各被管机跑 `check_node.sh <node> agent`，应全部 `ok:true`。
```bash
curl -s http://<master_ip>:18765/api/auth/captcha -o /dev/null -w "web=%{http_code}\n"   # 应为 200
```
浏览器打开 `http://<master_ip>:18765/`，用 admin 登录，应看到所有节点已纳管、各 GPU 卡入台账、监控开始采集。
向用户汇报：访问地址 `http://<master_ip>:18765/`、admin 账号、节点数、GPU 总卡数。

### 安装完备性检查与断点续装（核心机制）
`check_node.sh` 是**安装完备性检查机制**：逐项核验节点是否真正装好（不止容器在跑），输出 `ok:true/false` 与缺失原因 `reasons`。
- **主节点**核验：MySQL 容器、主节点容器、Web 可达、应用镜像、数据库已初始化、admin 账号。
- **被管机**核验：docker、应用镜像、GPU 容器运行时、Agent 容器运行、snmpd、Agent 已注册到主节点。
```bash
bash <skill>/scripts/check_node.sh <ssh_host> master   # 主节点
bash <skill>/scripts/check_node.sh <ssh_host> agent    # 被管机
```

**重跑 skill 的行为（断点续装）**：用户修复问题后再次执行 skill 时，**先对全部节点跑完备性检查**，据此判断上一轮哪些已装好：
1. 对文件里每台节点跑 `check_node.sh`，汇总状态表（节点 / 角色 / ok / reasons）。
2. `ok:true` 的节点 = 上一轮已安装完备 → **跳过**，不重复部署。
3. `ok:false` 的节点 = 未装好 → 向用户**说明 reasons**（如「Agent 未注册」「数据库未初始化」「sudo 缺失」），并**从头重装该节点**：
   - 主节点不完备 → 重跑 `deploy_master.sh`；被管机不完备 → 重跑 `deploy_agent.sh`。
   - 部署脚本幂等（重建容器、保留数据卷），从头重装安全。
4. 若因 sudo 门禁被拦（如第 55/88 行无免密 sudo），先告知用户具体节点与原因，提示修复；用户修复后重跑，完备性检查会识别这些节点仍不完备并重装。
5. 重装后再次 `check_node.sh`，直到全部 `ok:true`。

> 例：100 台机器，第 55、88 台因无 sudo 失败。首轮告知用户这两台的原因并停止；用户授予免密 sudo 后重跑 skill，完备性检查发现这两台 `ok:false`（其余 98 台 `ok:true` 跳过），仅对这两台从头重装。

## 失败处理
- 单节点失败不阻塞其余节点；记录失败节点与原因，最后汇总。
- 常见问题见 `references/troubleshooting.md`（网络/SSH/GPU 驱动/采集服务等）。
- 重跑幂等：脚本会 `docker rm -f` 旧容器再建；MySQL 数据在 volume 中保留。

## 卸载
各节点：`docker rm -f gridflow-agent gridflow-master gridflow-mysql`；`docker volume rm gridflow-mysql-data`；
`sudo systemctl stop snmpd`（可选恢复 `/etc/snmp/snmpd.conf.bak.gf`）；`rm -rf ~/gridflow`。