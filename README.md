# tango-ai-skills

Tango 智能体技能集合。

## gridflow-deploy

GridFlow 算力集群管理平台自动部署技能：检查环境 → 探测集群节点 GPU → 机器清单确认 → 自动部署整集群。

### 安装（Tango）

方式一：在 Tango 中直接说
```
帮我安装 cnshsliu/tango-ai-skills@gridflow-deploy 技能
```

方式二：手动
```bash
git clone --depth 1 https://github.com/cnshsliu/tango-ai-skills.git /tmp/tango-ai-skills
mkdir -p ~/.tango/skills
cp -R /tmp/tango-ai-skills/gridflow-deploy ~/.tango/skills/
```

安装后无需重启 Tango，直接说"部署 GridFlow 集群"即可。详见 [gridflow-deploy/SKILL.md](gridflow-deploy/SKILL.md)。
