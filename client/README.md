# groupIm Flutter 客户端

Flutter 局域网即时通讯客户端。技术栈：Flutter、RxFlare、RxWS。

## 运行

```bash
flutter pub get
flutter run \
  --dart-define=GROUPIM_HTTP_BASE=http://127.0.0.1:8080 \
  --dart-define=GROUPIM_WS_BASE=ws://127.0.0.1:8080/ws
```

- 本机服务端使用默认地址即可。
- Android 模拟器通常使用 `10.0.2.2:8080`。
- 局域网真机请将地址替换为服务端电脑的局域网 IP。

客户端登录后建立 WebSocket 连接，并通过首帧 `auth` 消息认证；Token 不放入 WebSocket 或上传 URL。上传、注销和图片/视频/语音/文件下载通过 `Authorization: Bearer` 请求头携带 Token。

本项目当前按部署要求使用 HTTP + `ws://`。流量未加密，只应在可信局域网/私有网络中使用。

## TURN / WebRTC

TURN 地址和临时账号由已认证的 WebSocket 在每次通话前按需获取。客户端不保存 TURN 共享密钥，也不再通过 `--dart-define` 固定用户名或密码。

强制走 TURN 的诊断构建（正常生产构建不要开启）：

```bash
flutter run --dart-define=GROUPIM_FORCE_TURN=true
```

正常模式使用 `iceTransportPolicy=all`，优先尝试直连，无法直连时自动回退 TURN。强制模式使用 `relay`，用于确认日志中出现 `typ relay` 候选并验证中继链路。
