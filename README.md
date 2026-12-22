# groupIm  $env:CL = "/wd4819"

一个基于 Flutter + Erlang/OTP + Cowboy + Mnesia 的即时通讯项目。客户端使用 RxFlare 管理响应式状态、RxWS 承载 WebSocket 通信，支持文字、图片、视频、文件、语音消息及一对一 WebRTC 音视频通话。

## 项目结构

- `client/`：Flutter 客户端。
  - `lib/core/`：运行配置。
  - `lib/models/`：聊天消息模型。
  - `lib/controllers/`：RxFlare 聊天状态控制器。
  - `lib/services/`：HTTP 认证服务与 WebRTC 媒体服务。
  - `lib/screens/`：聊天界面和媒体组件。
- `server/`：Erlang/OTP + Cowboy 服务端。
- `docs/V2.0_UPGRADE_PLAN.md`：v2.0 全面升级任务、风险和验收进度。
- `docs/WEBSOCKET_PROTOCOL.md`：WebSocket 认证、好友、公共群聊和私有群组协议。

## 服务器地址

客户端默认连接：

- HTTP：`http://8.140.51.191:8080`
- WebSocket：`ws://8.140.51.191:8080/ws`

如需连接本机或其他服务器，可通过 `GROUPIM_HTTP_BASE`、`GROUPIM_WS_BASE` 覆盖默认地址。服务端安全组和 Windows/Linux 防火墙必须允许 TCP 8080 入站。

## 本地运行

### 1. 启动服务端

安装 Erlang/OTP 及 rebar3 后：

```bash
cd server
rebar3 compile
rebar3 shell
```

服务端默认监听 HTTP 8080，WebSocket 路径为 `/ws`。部署到公网时，确认监听地址不是仅限于 `127.0.0.1`，并确认公网 TCP 8080 已放行。

### 2. 启动 Flutter 客户端

默认使用上面的公网服务器地址：

```bash
cd client
flutter pub get
flutter run
```

如需本机开发服务端：

```bash
flutter run \
  --dart-define=GROUPIM_HTTP_BASE=http://127.0.0.1:8080 \
  --dart-define=GROUPIM_WS_BASE=ws://127.0.0.1:8080/ws
```

Android 模拟器访问开发电脑时，通常使用 `10.0.2.2`；Android 真机和 PC 客户端默认连接公网服务器 `8.140.51.191:8080`。

## 通信与认证

- HTTP：`POST /register`、`POST /login`、`POST /logout`、`POST /upload`。
- WebSocket：`ws://<host>:8080/ws`。握手 URL 不携带 Token；连接后第一帧必须发送认证消息，认证成功后才能发送业务消息。
- 上传、注销和文件下载均使用 `Authorization: Bearer <token>` 请求头。
- 单文件上传上限为 100 MiB；文件下载要求 Token，并在每次请求时按消息关系/群成员权限校验。
- 每账号附件总额度默认 1 GiB，同时最多上传 3 个文件；未被消息引用的文件默认保留 24 小时后自动清理，中断上传预留超过 1 小时会回收。
- 全服务器附件总额度默认 10 GiB，按 Mnesia 事务与每用户额度一起预留；全局额度耗尽返回 HTTP 507。
- 登录 Token 默认有效期为 7 天；注销会撤销当前 Token。
- 登录失败防爆破、注册限流、上传限流和有界认证队列参数可通过服务端配置调整。10 万用户洪峰仍须按 `docs/V2.0_LOGIN_BURST_CAPACITY.md` 完成真实压测后才能视为验收通过。
- 私聊仅允许已建立双向好友关系的双方访问；好友申请支持发送、查看、接受和拒绝。
- 公共群聊是所有已认证用户可见的公共聊天室；私有群组支持群主/管理员/普通成员、邀请接受、移出成员、角色调整和群主转让。

## 一对一语音与视频通话

- 好友会话提供语音和视频通话入口；来电可接听或拒绝，通话中可静音、关闭摄像头、切换摄像头和挂断。
- 音视频媒体由 Flutter WebRTC 在通话双方之间协商和传输；Erlang 服务端只负责经过身份认证的呼叫控制、SDP/ICE 信令转发和好友权限校验，不转发音视频媒体流。
- 默认使用 STUN 尝试建立直连。复杂 NAT、企业防火墙或跨运营商网络通常需要 TURN 中继。可通过 `GROUPIM_TURN_URL`、`GROUPIM_TURN_USERNAME`、`GROUPIM_TURN_CREDENTIAL` 提供 TURN 参数；生产环境应使用短时有效凭证，不要把长期 TURN 密码提交到仓库或长期嵌入客户端。
- Windows 端需要在 Windows 隐私设置中允许桌面应用访问摄像头和麦克风；同时确保摄像头未被其他程序独占。
- Flutter Web 的浏览器媒体采集通常要求安全上下文：生产环境远程访问网页时需要 HTTPS；localhost 开发地址例外。原生 PC/Android 客户端仍按项目部署约定使用 HTTP/WS 信令地址。

## 重要安全说明

本项目按部署要求保留 HTTP + `ws://`，不强制切换 HTTPS/WSS。**HTTP 和 WebSocket 内容均为明文传输**；应用层 Token 认证、权限检查和文件授权不能替代传输加密。公网使用明文传输存在被窃听和篡改的风险，不建议在不可信网络中传输敏感信息。

## 测试

GitHub Actions 会执行 Flutter analyze/widget tests，以及 Erlang 编译和 EUnit。升级计划中的未完成项目和最新验证状态请查看 [v2.0 升级计划](docs/V2.0_UPGRADE_PLAN.md)。
