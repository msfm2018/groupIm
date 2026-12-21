# groupIm Erlang 服务端

基于 Erlang/OTP、Cowboy、Mnesia 的即时通讯服务端。

## 构建与运行

```bash
rebar3 compile
rebar3 shell
```

默认监听 HTTP 8080，路由：

- `POST /register`：注册。
- `POST /login`：登录并签发 Token。
- `POST /logout`：使用 Authorization Bearer 请求头撤销当前 Token。
- `POST /upload`：使用 Authorization Bearer 请求头上传文件。
- `GET /files/:name`：使用 Authorization Bearer 请求头下载文件，服务端根据消息引用及会话参与关系授权。
- `/ws`：WebSocket 连接；连接后的首帧必须为 `{"type":"auth","token":"..."}`。

Token 默认 7 天过期；WebSocket 收到业务消息和推送消息时会重新验证 Token。新私聊消息与收件人的待投递记录在同一个 Mnesia 事务中写入；收件人重新通过 WebSocket 认证后，服务端会补发未确认消息。客户端使用稳定 message_id 去重，并发送 message_ack；只有收件人自己的 ACK 才能清除待投递记录。当前采用至少一次投递语义，ACK 丢失时可能重复投递。该队列目前是账号级而非设备级，公共群和私有群离线补发仍未实现。好友申请/接受/拒绝和私聊关系由服务端校验。私有群组 WebSocket 消息包括 `group_create`、`group_list`、`group_invite`、`group_invite_list`、`group_invite_accept`、`group_members`、`group_kick`、`group_set_role`、`group_transfer_owner`、`group_leave`；普通聊天消息的 `to` 为 `grp_...` 群组 ID 时按群成员身份校验。

## 测试

```bash
rebar3 eunit
```

## 历史分页规模测试

百万级压力测试与常规 CI 分离，避免每次提交都生成百万条磁盘记录。可在 GitHub Actions 的 **History scale benchmark** workflow 中手动运行，默认参数为 1,000,000 条消息、8 个并发写入进程、每页 100 条。

也可在已执行 `rebar3 compile` 的服务器目录中运行：

在升级分支上可用空提交显式触发 GitHub Actions：提交信息包含 `[run-scale-bench:smoke]` 时运行 10,000 条冒烟基准；包含 `[run-scale-bench]` 时运行默认 1,000,000 条规模基准。普通提交不会执行该压力任务。

```bash
erl -noshell -pa _build/default/lib/imdemo/ebin \
  -eval 'history_bench:run(1000000, 8, 100), halt().'
```

基准会创建独立的临时 Mnesia schema，统计真实 `chat_db:save_message/3` 并发写入吞吐，并测量最新页、中间游标页和约 99% 深度游标页。完成后删除临时 schema 和目录。**不要将此基准指向生产数据库目录。** GitHub Actions 会上传日志 artifact。测试运行结果未产生前，不应将其视为容量验收通过。

## 传输安全

本项目按部署约束保留 HTTP + `ws://`。传输内容明文可见，Token 也可能被同一网络中的监听者截获；应用层认证不能替代 TLS。请仅在可信局域网/私有网络中使用。
