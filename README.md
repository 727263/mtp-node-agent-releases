# MTP Node Agent Releases

本仓库**仅发布安装脚本与 Linux 二进制**，用于节点一键升级。

- 源码不公开
- 下载：右侧 Releases 中的 `mtp-agent-linux-amd64`
- 版本号见根目录 `VERSION`

安装示例（一键，自动设 Asia/Shanghai 时区并拉最新二进制）:

```bash
curl -fsSL https://raw.githubusercontent.com/727263/mtp-node-agent-releases/main/install.sh | bash
```

安装脚本会校验 Linux AMD64 静态程序的 SHA-256。仅下载并校验、不安装时可执行

```bash
curl -fsSL https://raw.githubusercontent.com/727263/mtp-node-agent-releases/main/install.sh | bash -s -- --verify
```

## 多机器人接入

同一节点可以连接多个机器人。每台机器人使用同一节点地址与各自的访问令牌，账号、密钥、配额和连接数按归属隔离。服务器网卡流量和主机信息共用。

1. 新装只生成机器人 1，默认端口为 `20000–30000`。在 `http://节点地址:9100/panel/` 登录，打开「机器人管理」。
2. 点击「添加机器人」，填写名称、起始和结束端口。新装的第二段建议用 `30001–40000`。端口包含两端，不能与其他机器人或管理端口重叠。
3. 保存并立即复制访问令牌。进入对应的机器人后台，选择 **MTP Agent**，填写相同节点地址和新令牌。重置令牌后旧令牌立即失效。
4. 机器人主动选择端口时，配置必须与本节点的专属范围一致。使用 socksbot v0.4.49 或更高版本时，可以在已有的 `xui` 下单独指定端口段。可点击「复制单节点配置」输入节点编号，复制生成的条目并合并到已有的 `xui.node_port_ranges` 下。以下示例使用节点 9。

```yaml
  node_port_ranges:
    9: [30001, 40000]
```

如果所有节点都使用同一范围，可以直接使用「复制端口配置」更新已有的 `xui.port_range_start` 和 `xui.port_range_end`。修改配置后重启机器人。按需放行云安全组，管理端口仅对管理员和所有机器人服务器的来源 IP 开放。请通过私网或受保护的 HTTPS 管理节点。

停用接口会保留已售账号和端口段。删除机器人前须先清空其账号。到期、超额和停用的账号仍占用原端口。删除账号后，端口和空缺编号可以复用。面板可按归属筛选全部账号，新建的手工账号仅管理员可见。主机器人保留节点升级及公共设置权限。

## 升级现有节点

升级前备份 `/opt/mtp-agent/config.yaml`、`data/accounts.json` 和旧程序。按原版本类型升级，服务重启时现有连接需要重连。旧配置中的 `api_token`、`port_min` 和 `port_max` 继续用于机器人 1，无归属字段的旧账号也归机器人 1，原端口、密钥和流量继续保留。

旧节点如果仍用 `20000–50000`，可给第二台机器人分配 `50001–60000`。调整范围不会批量修改已售账号。超出范围的旧账号可按原端口续费，其端口在删除或迁移之前不能分给其他机器人。新增和换端口都需在专属范围内。

升级后请同时保留配置文件和账号文件。旧版不能识别多机器人归属，多机器人投入使用后，请勿直接替换为旧程序。需要回退时先停服，使用同一时间点的备份并核对之后新增的订单。

或从 Release 资源下载（若已同步最新 install.sh）:

```bash
curl -fsSL https://github.com/727263/mtp-node-agent-releases/releases/latest/download/install.sh | bash
```

分步安装:

```bash
curl -fsSL -o install.sh https://raw.githubusercontent.com/727263/mtp-node-agent-releases/main/install.sh
curl -fsSL -o mtp-agent-linux-amd64 https://github.com/727263/mtp-node-agent-releases/releases/latest/download/mtp-agent-linux-amd64
chmod +x install.sh mtp-agent-linux-amd64
sudo bash install.sh
```

可选环境变量: `FAKETLS_DOMAIN`、`PUBLIC_IP`、`LISTEN`、`SKIP_TZ=1`（跳过时区）。
