# groupIm

一个基于 Flutter + Erlang/OTP + Cowboy + Mnesia 的局域网即时通讯项目。客户端使用 RxFlare 管理响应式状态、RxWS 承载 WebSocket 通信，支持文字、图片、视频、文件和语音消息。

## 项目结构

- `client/`：Flutter 客户端。
  - `lib/core/`：运行配置。
  - `lib/models/`：聊天消息模型。
  - `lib/controllers/`：RxFlare 聊天状态控制器。
  - `lib/services/`：HTTP 认证服务与 WebRTC 点对点音视频媒体服务。
  - `lib/screens/`：聊天界面和媒体组件。
- `server/`：Erlang/OTP + Cowboy 服务端。
- `docs/V2.0_UPGRADE_PLAN.md`：v2.0 全面升级任务、风险和验收进度。
- `docs/WEBSOCKET_PROTOCOL.md`：WebSocket 认证、好友、公共群聊和私有群组协议。

## 本地运行

### 1. 启动服务端

安装 Erlang/OTP 及 rebar3 后：

```bash
cd server
rebar3 compile
rebar3 shell
```

服务端默认监听 HTTP 8080，WebSocket 路径为 `/ws`。

### 2. 启动 Flutter 客户端

```bash
cd client
flutter pub get
flutter run \
  --dart-define=GROUPIM_HTTP_BASE=http://127.0.0.1:8080 \
  --dart-define=GROUPIM_WS_BASE=ws://127.0.0.1:8080/ws
```

在 Android 模拟器中，通常将主机地址改为 `10.0.2.2`；在局域网真机上，改为服务端电脑的局域网 IP。

## 通信与认证

- HTTP：`POST /register`、`POST /login`、`POST /logout`、`POST /upload`。
- WebSocket：`ws://<host>:8080/ws`。握手 URL 不携带 Token；连接后第一帧必须发送 `{"type":"auth","token":"..."}`，认证成功后才能发送业务消息。
- 上传、注销和文件下载均使用 `Authorization: Bearer <token>` 请求头。
- 单文件上传上限为 100 MiB；文件下载要求 Token，并在每次请求时按消息关系/群成员权限校验。HTTP 集成测试覆盖 multipart 上传、文件签名拒绝、下载授权和 Range/HEAD。
- 每账号附件总额度默认 1 GiB，同时最多上传 3 个文件；未被消息引用的文件默认保留 24 小时后自动清理，中断上传预留超过 1 小时会回收。可通过 `upload_user_quota_bytes`、`upload_user_max_concurrent`、`upload_reservation_ttl_ms`、`upload_orphan_ttl_ms`、`upload_cleanup_interval_ms` 调整。
- 全服务器附件总额度默认 10 GiB，按 Mnesia 事务与每用户额度一起预留；全局额度耗尽返回 HTTP 507。启动时会将旧消息引用且磁盘文件仍存在的附件幂等回填到全局已用容量，避免升级后绕过全局额度；旧附件使用兼容所有权标记，仍逐次按原消息关系/群成员权限授权。旧附件尚未回填到各账号的 1 GiB 用户额度。可通过 `global_upload_quota_bytes` 调整。
- HTTP 集成测试还验证了真实上传达到用户额度后返回 413 并清理文件、未引用附件清理后释放额度，以及模拟进程中断后的残留文件/预留恢复。
- 登录 Token 默认有效期为 7 天；注销会撤销当前 Token。
- 登录失败防爆破默认按 IP + 账号组合每分钟最多 5 次失败、按来源 IP 每分钟最多 30 次失败；成功登录不消耗失败额度，超限返回 HTTP 429 和 `Retry-After`，不会按账号全局封锁。失败状态默认最多 150,000 个 IP/账号组合、50,000 个 IP；注册 IP 状态最多 5,000 个，超出登录状态容量后仍使用有界溢出桶。可通过 `login_rate_limit_window_ms`、`login_rate_limit_pair_max`、`login_rate_limit_ip_max`、`login_rate_limit_pair_max_keys`、`login_rate_limit_ip_max_keys` 调整。登录使用有界 FIFO 认证队列，默认最多 64 个并发 PBKDF2 验证、100,000 个排队请求；队列满返回 HTTP 503/Retry-After，可通过 `login_auth_max_concurrent`、`login_auth_queue_max` 调整。PBKDF2 在 Mnesia 事务外执行。此配置是容量起点，不代表已通过 10 万用户洪峰验收；测试脚本和门禁见 `docs/V2.0_LOGIN_BURST_CAPACITY.md`。
- 注册默认按来源 IP 每分钟最多 5 次；上传默认按 IP + 账号组合每分钟最多 10 次，并按来源 IP 每分钟最多 60 次。超限均返回 HTTP 429 和 `Retry-After`；上传限流参数为 `upload_rate_limit_window_ms`、`upload_rate_limit_pair_max`、`upload_rate_limit_ip_max`，注册限流参数为 `registration_rate_limit_window_ms`、`registration_rate_limit_ip_max`。
- 私聊仅允许已建立双向好友关系的双方访问；好友申请支持发送、查看、接受和拒绝。
- `公共群聊` 是所有已认证用户可见的公共聊天室；私有群组独立支持群主/管理员/普通成员、邀请接受、移出成员、角色调整和群主转让。私有群聊历史、消息和附件均校验成员身份。

## 一对一语音与视频通话

- 好友会话顶部提供语音通话和视频通话入口；来电可接听或拒绝，通话中可静音、关闭摄像头、切换摄像头和挂断。
- 音视频媒体由 Flutter WebRTC 在通话双方之间协商和传输；Erlang 服务端只负责经过身份认证的呼叫控制、SDP/ICE 信令转发和好友权限校验，不转发音视频媒体流。
- 信令类型包括 `call_invite`、`call_accept`、`call_reject`、`call_signal`、`call_hangup`。呼叫只允许已建立好友关系的双方进行，服务端使用认证连接中的用户 ID，不接受客户端伪造发送者身份；呼叫超时、忙线、离线、拒绝和会话断开均有清理逻辑。
- 默认使用 STUN 尝试建立直连。复杂 NAT、企业防火墙或跨运营商网络通常需要 TURN 中继。可通过 `GROUPIM_TURN_URL`、`GROUPIM_TURN_USERNAME`、`GROUPIM_TURN_CREDENTIAL` 提供 TURN 参数；生产环境应使用短时有效凭证，不要把长期 TURN 密码提交到仓库或长期嵌入客户端。
- Android、iOS 和 macOS 已声明麦克风/摄像头权限说明。Windows 仍需允许系统隐私设置中的麦克风和摄像头访问。
- Flutter Web 的浏览器麦克风/摄像头 API 通常要求安全上下文：生产环境远程访问网页时需要 HTTPS；localhost 开发地址例外。可以继续使用 HTTP/WS 作为服务端信令协议，但远程 Web 页面不能因此绕过浏览器对媒体采集的安全限制。

## 重要安全说明

本项目按部署要求保留 HTTP + `ws://`，不强制切换 HTTPS/WSS。**HTTP 和 WebSocket 内容均为明文传输**；应用层 Token 认证、权限检查和文件授权不能替代传输加密。只建议在可信的局域网/私有网络中使用，不要在不可信公共网络中传输敏感信息。

## 测试

GitHub Actions 会执行 Flutter analyze/widget tests，以及 Erlang 编译和 EUnit。升级计划中的未完成项目和最新验证状态请查看 [v2.0 升级计划](docs/V2.0_UPGRADE_PLAN.md)。
 windows $env:CL = "/wd4819"
