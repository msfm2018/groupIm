# groupIm Erlang 服务端

基于 Erlang/OTP、Cowboy、Mnesia 的局域网即时通讯服务端。

## 构建与运行

```bash
rebar3 compile
rebar3 eunit
rebar3 shell
```

生产启动应使用 OTP release/service manager 启动 `imdemo` 应用，不要直接单独启动 handler 或 Cowboy listener。

默认监听 HTTP 8080（可通过应用环境变量 `imdemo.http_port` 修改）。上传目录默认是启动工作目录下的 `uploads/`，可通过 `imdemo.upload_dir` 配置为稳定的绝对路径。Cowboy HTTP/WebSocket listener 与 OTP `pg` 进程由 `imdemo_sup` 监督；在线用户 ETS 表由 supervisor 持有，应用停止或 supervisor 重启时会随生命周期清理/重建。

路由：

- `POST /register`：注册。
- `POST /login`：登录并签发 Token。
- `POST /logout`：通过 Authorization Bearer 撤销当前 Token。
- `POST /upload`：通过 Authorization Bearer 上传文件。
- `GET /files/:name`：通过 Authorization Bearer 下载文件，并按消息引用及会话参与关系授权。
- `/ws`：WebSocket 连接；握手 URL 不携带 Token，连接后的首帧必须为 `{"type":"auth","token":"...","device_id":"..."}`。旧客户端可省略 device_id，服务端使用 `legacy_device` 兼容标识。

HTTP CORS 使用精确来源白名单。通过应用环境变量 `imdemo.cors_allowed_origins` 配置，例如 Erlang 配置项 `{cors_allowed_origins, [<<"http://192.168.1.20:3000">>]}`；默认空列表，不向任意浏览器来源开放跨域访问。来源必须包含协议、主机和端口（如有），不支持通配符或模糊匹配。无 Origin 的原生桌面/移动客户端请求不受 CORS 限制。所有 HTTP 请求（包括实际业务请求和 OPTIONS 预检）以及 WebSocket 握手均按相同白名单检查，拒绝携带未配置 Origin 的请求；无 Origin 的原生客户端仍可访问，但仍必须通过各接口自身的 Token 认证和资源授权。CORS/Origin 检查只控制浏览器来源，不代替 Token 认证、资源授权或 CSRF 防护。

Token 默认有效期为 7 天。服务端在每条入站业务消息和推送前重新验证 Token。私聊要求双向好友关系；私有群的发送、历史、成员管理和附件访问均在服务端校验成员身份及角色。

## 离线消息与 ACK

- 私聊：每台接收设备独立保存待投递记录；ACK 只清除当前设备的记录。旧账号级待投递记录会在设备首次注册时迁移。
- 私有群：消息事务内按成员设备 fan-out；设备独立 ACK；成员退出或被移除时清除其待投递记录。
- 公共群：每条消息只保存一份有序日志，不再为所有用户/设备写入 fan-out 投递行。每台设备维护连续 ACK 游标，乱序 ACK 写入独立缺口表；连续缺口补齐后推进游标。发送设备自动确认自己的消息。
- 投递采用至少一次语义；ACK 丢失或客户端重连时可能重复投递，客户端必须按稳定 message_id 去重。
- 旧版公共群 fan-out 投递记录和旧客户端不带 delivery_seq 的 ACK 均有兼容迁移/处理路径。

公共群历史分页和离线投递游标是两个独立机制。分页接口使用稳定游标；离线投递使用设备 ACK 序号。

## Mnesia 数据与升级

当前使用单节点 Mnesia disc_copies。启动时创建缺失表、安装二级索引，并执行有迁移标记的旧数据回填。迁移写入需保持幂等；升级前必须同时备份整个 Mnesia 数据目录和 `imdemo.upload_dir` 指向的上传文件目录（默认 `uploads/`）；附件引用记录在 Mnesia 中，附件二进制文件独立存放。两者必须成套备份和恢复，并在生产数据副本上完成 v1 到 v2 的升级演练。若更改服务工作目录，务必把 `imdemo.upload_dir` 固定为原上传目录的绝对路径，避免升级后出现附件引用存在但文件找不到。当前项目尚未提供完整的自动备份/恢复工具或经真实 v1 数据副本验证的发布迁移流程。

不要在运行中删除 Mnesia 数据目录，否则用户、好友和消息数据会丢失。

## 历史规模基准

百万级历史基准与常规 CI 分离，可在 GitHub Actions 的 **History scale benchmark** workflow 中手动运行，默认 1,000,000 条消息、8 个并发写入进程、每页 100 条。基准使用独立临时 Mnesia schema，结束后删除；严禁指向生产数据库目录。

该基准当前测量 direct-message 写入及历史分页，不代表公共群设备 ACK 日志的容量或持续写入 SLA。运行结果需结合目标硬件、磁盘和真实用户/设备规模评估。

## 传输安全

本项目按部署约束保留 HTTP + `ws://`，不会强制切换 HTTPS/WSS。HTTP/WS 是明文传输，Token 和消息内容可能被同一网络中的监听者窃听或篡改。应用层认证和权限检查不能替代传输加密；仅建议在可信局域网/私有网络使用，并通过 VPN、可信网络隔离或反向代理访问控制降低风险。

## TURN 临时凭据与 WebRTC

Pion TURN 与 Erlang 服务端必须使用同一个共享密钥。共享密钥只放在服务器环境变量中，不得写入仓库或 Flutter 构建参数：

- `GROUPIM_TURN_SECRET`：随机生成的高强度共享密钥，建议至少 32 字节。
- `GROUPIM_TURN_URL`：必填，例如 `turn:8.140.51.191:3478?transport=udp`。
- `GROUPIM_TURN_URL_TCP`：可选，例如 `turn:8.140.51.191:3478?transport=tcp`，仅当 Pion TURN 已启用 TCP 控制监听时配置。

Windows Server 示例（请替换为你自己生成的随机密钥）：

```powershell
[Environment]::SetEnvironmentVariable('GROUPIM_TURN_SECRET', '<随机共享密钥>', 'Machine')
[Environment]::SetEnvironmentVariable('GROUPIM_TURN_URL', 'turn:8.140.51.191:3478?transport=udp', 'Machine')
# 可选：Pion 已启用 TCP 监听时再设置
[Environment]::SetEnvironmentVariable('GROUPIM_TURN_URL_TCP', 'turn:8.140.51.191:3478?transport=tcp', 'Machine')
```

设置后重启 Erlang 服务，使进程读取新的环境变量。客户端通过已认证的 `/ws` 连接发送 `rtc_ice_config_request`；服务端按 Pion TURN REST 机制签发 1 小时有效的 `expiry:user_id` 用户名及 HMAC-SHA1 密码。请求频率按 WebSocket 会话限制。Pion 与 Erlang 的系统时间必须同步。

阿里云安全组和 Windows 防火墙必须同时开放 TURN 控制端口 UDP 3478、TCP 3478（启用 TCP 控制监听时），以及 Pion 实际配置的 relay 端口范围。若当前 Pion 配置使用 UDP relay 端口范围 `49160-50159`，则需开放该范围的 UDP 入站/出站；不要只开放 3478，否则客户端可能拿到 relay candidate 却无法传输媒体。

本项目仍按部署要求使用 HTTP + `ws://`。TURN 凭据虽有时效，但通过明文 WebSocket 传输仍可能被同网络监听者窃取；仅应在可信网络或 VPN 内使用。
