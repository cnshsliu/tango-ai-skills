# GridFlow 部署故障排查

| 症状 | 处理 |
|---|---|
| 镜像下载超时 | 确认节点网络可联网；重试部署 |
| 节点探测 reachable=false | 确认操作电脑可免密 SSH 到该节点：`ssh -o BatchMode=yes <host> true` |
| 节点 sudo 需密码 | 配置 NOPASSWD，或使用有免密 sudo 的账号 |
| GPU 容器无法启动 | 确认节点 NVIDIA 驱动正常（`nvidia-smi` 可用） |
| 监控无数据 | 确认节点采集服务已启动、主节点可访问节点 IP |
| 任务一直等待资源 | 集群无满足卡数的空闲机器；释放资源或扩容 |
| 其他部署问题 | 联系交付方技术支持 |

## 验证命令速查
```bash
# 节点 GPU
ssh <node> nvidia-smi --query-gpu=index,name,memory.total --format=csv,noheader
# 主节点 Web
curl -s -o /dev/null -w "%{http_code}\n" http://<master>:18765/docs
# 登录 Web 查看节点与 GPU 卡台账、监控指标
```