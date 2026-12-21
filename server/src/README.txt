Erlang + Cowboy + Mnesia 即时通讯服务端（groupIm v2.0 升级分支）

一、主要模块
  chat_db.erl        Mnesia 数据层、消息日志和离线投递
  chat_registry.erl 在线连接注册表
  login_handler.erl HTTP 登录
  register_handler.erl HTTP 注册
  ws_handler.erl     WebSocket 首帧认证及消息处理
  imdemo_sup.erl     Supervisor
  imdemo_app.erl     OTP Application

二、连接与认证协议

HTTP POST /login
  使用账号密码登录，返回 Token。

WebSocket 连接：
  /ws

Token 不放在 URL、查询参数或日志易泄露的位置。连接建立后，客户端发送首帧：
{
  "type": "auth",
  "token": "<login token>",
  "device_id": "<stable device id>"
}

认证成功后服务端返回 welcome。后续业务消息均要求连接 Token 仍有效。

三、消息协议

单聊：
{
  "type": "chat",
  "to": "alice",
  "message": "你好"
}

公共群聊：
{
  "type": "chat",
  "message": "大家好"
}

私有群聊：
{
  "type": "chat",
  "to": "grp_<group id>",
  "message": "群内消息"
}

消息确认：
{
  "type": "message_ack",
  "room": "group",
  "message_id": "<base64 message id>",
  "delivery_seq": 123
}

公共群消息 ACK 必须带 delivery_seq。私聊和私有群消息仍使用 message_id 与 room 确认。

四、消息存储与离线投递

- 私聊：按用户和设备保存待投递记录，设备 ACK 相互独立。
- 私有群：验证成员身份后，为成员设备保存待投递记录；成员退出或被移除时清理其未确认投递。
- 公共群：消息只写入一份有序公共消息日志；每台设备维护独立连续 ACK 游标，乱序 ACK 记录在独立缺口表中，避免游标越过尚未确认的消息。
- 设备首次注册时建立消息起点。新设备不会收到其注册前的公共群历史消息；已有账户的首次设备接入会按升级切换点保留切换后的离线消息。
- 历史记录通过游标分页读取。公共群历史和离线投递是不同机制：历史查询不会代替 ACK。

五、部署与传输安全

当前部署约束保留 HTTP 和 WebSocket（WS），不会由本升级强制切换到 HTTPS/WSS。

应用层仍需执行 Token 认证、每条业务消息的 Token 有效性检查、会话成员权限校验及设备级 ACK。需要明确：HTTP/WS 是明文传输，Token 和消息内容在传输链路上存在被窃听或篡改的风险。应通过可信内网、VPN、反向代理访问控制等部署措施降低风险；若未来部署环境要求链路加密，再由部署方规划 HTTPS/WSS。

六、数据与运行注意事项

- 当前使用单节点 Mnesia disc_copies。
- 第一次启动会创建 Mnesia schema 和表，数据保存在 Erlang 节点的 Mnesia 数据目录中。
- 不要在运行中删除 Mnesia 数据目录，否则用户、好友和消息数据会丢失。
- 表结构变化必须通过幂等 schema migration 处理，不能只修改代码中的 attributes。
- 默认不创建演示账号；演示数据需要显式开启 seed_demo_data。
- 密码使用 PBKDF2-HMAC-SHA256 派生哈希，Token 有有效期并支持注销。
