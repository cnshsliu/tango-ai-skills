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

- 操作电脑可**免密 SSH** 到每台候选节点；**节点文件中的用户必须可免密 sudo（或为 root）**。安装时自动检查，不通过则停止并通知用户。
- 节点为 **Ubuntu**（22.04/24.04）、x86_64、已装 **NVIDIA 驱动**（`nvidia-smi` 可用）、有 docker 或可安装。
- 操作电脑与节点均可**联网下载**（docker 镜像走 daocloud 源、PyPI、apt）。
- 已持有 GridFlow 安装包 `gridflow-<版本>.tgz`（向交付方索取）。

## 部署流程（严格按序，确认前不得部署）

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
收集每节点 JSON：reachable / hostname / ip / os / ubuntu_version / arch / gpus(型号+显存) / gpu_count / docker / sudo_mode(root/nopasswd/password/none) / disk_free_gb / nvidia_toolkit。
**过滤**：reachable=false、非 Ubuntu、gpu_count=0 的节点标记为不可用并说明原因。

**sudo 门禁（强制）**：节点文件中的用户**必须可免密 sudo（或为 root）**。按 `sudo_mode` 自动检查：
- 全部节点为 `root`/`nopasswd` → 通过，继续。
- 任一节点为 `password` 或 `none` → **停止部署**，明确列出这些节点并通知用户：「这些节点的用户无法免密 sudo，不能继续，请先授予免密 sudo」。
  - `password` 节点：可提示用户用 `setup_sudo.sh` 配置免密（需该节点 sudo 密码，经 stdin 传入不落日志）：
    ```bash
    printf '%s\n' '<sudo密码>' | bash <skill>/scripts/setup_sudo.sh <ssh_host>
    ```
  - `none` 节点：须管理员/root 授予 sudo，无法自动提权。
  - 用户修复后重新探测，**全部通过才继续**。

### 步骤 5 · 汇总机器清单 → 用户确认（关键闸门）
把探测结果整理成表格呈现给用户：

| 节点 | IP | Ubuntu | GPU | 卡数 | docker | sudo | 可用 |
|---|---|---|---|---|---|---|---|

明确询问用户：
1. 确认参与部署的节点（可剔除）；
2. 指定哪台作**主节点**（默认文件第一行）；
3. 确认 admin 初始密码（默认 `GridFlow@2026`，建议用户改）。

**必须得到用户明确确认后才进入步骤 6。未确认绝不部署。**

### 步骤 6 · 部署主节点
```bash
bash <skill>/scripts/deploy_master.sh <master_ssh> <pkg.tgz> 18765 13306 '<admin_pw>'
```
完成：GPU 运行时 + 镜像加载 + MySQL 容器 + 建表 + .env + 主节点容器 + admin 账号。
脚本末尾输出 `MASTER_DONE … image=/tmp/gridflow-app.tar`。

### 步骤 7 · 逐台部署被管机 Agent（含主节点自身）
镜像已随包分发，各节点直接从包内 `gridflow-app.tar` 加载，无需节点间传镜像。对每台确认节点：
```bash
bash <skill>/scripts/deploy_agent.sh <node_ssh> <pkg.tgz> <master_ip> <node_ip> 18765
```
`<master_ip>`/`<node_ip>` 用步骤 4 探测到的真实 IP。完成：镜像加载 + snmpd + Agent 容器。

### 步骤 8 · 验证整集群
```bash
curl -s http://<master_ip>:18765/api/auth/captcha -o /dev/null -w "web=%{http_code}\n"   # 应为 200
```
浏览器打开 `http://<master_ip>:18765/`，用 admin 登录，应看到所有节点已纳管、各 GPU 卡入台账、监控开始采集。
向用户汇报：访问地址 `http://<master_ip>:18765/`、admin 账号、节点数、GPU 总卡数。

### 断点续装（多机部署中断 / 部分失败后）
部署脚本幂等（重建容器、保留数据卷），可对未装好的节点**从头重装**，已装好的跳过。
1. 逐台检查安装状态：
   ```bash
   bash <skill>/scripts/check_node.sh <ssh_host> master   # 主节点
   bash <skill>/scripts/check_node.sh <ssh_host> agent    # 被管机
   ```
   输出 JSON 含 `ok:true/false` 及各组件状态（agent/master/mysql/snmpd/web）。
2. 汇总状态表，找出 `ok:false` 的节点。
3. 主节点未装好 → 先重跑 `deploy_master.sh`；被管机未装好 → 重跑 `deploy_agent.sh`（从头重装该节点）。
4. `ok:true` 的节点跳过，避免重复部署。
5. 重装后再次 `check_node.sh` 确认全部 `ok:true`。

## 失败处理
- 单节点失败不阻塞其余节点；记录失败节点与原因，最后汇总。
- 常见问题见 `references/troubleshooting.md`（网络/SSH/GPU 驱动/采集服务等）。
- 重跑幂等：脚本会 `docker rm -f` 旧容器再建；MySQL 数据在 volume 中保留。

## 卸载
各节点：`docker rm -f gridflow-agent gridflow-master gridflow-mysql`；`docker volume rm gridflow-mysql-data`；
`sudo systemctl stop snmpd`（可选恢复 `/etc/snmp/snmpd.conf.bak.gf`）；`rm -rf ~/gridflow`。