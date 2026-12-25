-module(ws_handler).
-behaviour(cowboy_websocket).

-export([
    init/2,
    websocket_init/1,
    websocket_handle/2,
    websocket_info/2,
    terminate/3
]).

-define(GROUP_ID, <<"__group__">>).
-define(MAX_CHAT_MESSAGE_BYTES, 65536).

%% ============================================================
%% WebSocket 握手：Token 通过首帧认证，不放入 URL
%% ============================================================

init(Req0, _State) ->
    case http_cors:allowed(Req0) of
        true ->
            {cowboy_websocket, Req0, #{authenticated => false},
             #{idle_timeout => 60000, max_frame_size => 1024 * 1024}};
        false ->
            Req = cowboy_req:reply(403, #{<<"content-type">> => <<"text/plain">>},
                                   <<"Forbidden">>, Req0),
            {ok, Req, undefined}
    end.

websocket_init(State) ->
    {ok, State}.

%% 未认证连接只接受首帧 auth。
websocket_handle({text, Msg}, #{authenticated := false} = State) ->
    try
        Data = jsx:decode(Msg, [return_maps]),
        case Data of
            #{<<"type">> := <<"auth">>, <<"token">> := Token} = Auth
                    when is_binary(Token), byte_size(Token) > 0 ->
                DeviceId = maps:get(<<"device_id">>, Auth, <<"legacy_device">>),
                case is_binary(DeviceId) andalso byte_size(DeviceId) >= 8
                     andalso byte_size(DeviceId) =< 128 of
                    true -> authenticate_connection(Token, DeviceId, State);
                    false -> send_error(<<"设备 ID 格式无效">>, State)
                end;
            _ ->
                send_error(<<"请先完成身份认证">>, State)
        end
    catch
        _:_ -> send_error(<<"认证消息格式错误">>, State)
    end;

%% 每条业务消息都重新验证 Token，确保过期/注销的连接失效。
websocket_handle({text, Msg}, #{authenticated := true, token := Token} = State) ->
    case chat_db:authenticate(Token) of
        {ok, _UserId} ->
            try
                Data = jsx:decode(Msg, [return_maps]),
                handle_msg(Data, State)
            catch
                Class:Reason ->
                    io:format("[WS] 消息处理异常: ~p:~p~n", [Class, Reason]),
                    send_error(<<"消息处理失败">>, State)
            end;
        _ -> {stop, State}
    end;

websocket_handle({binary, _Bin}, #{authenticated := false} = State) ->
    send_error(<<"请先完成身份认证">>, State);
websocket_handle({binary, Bin}, #{authenticated := true, token := Token} = State) ->
    case chat_db:authenticate(Token) of
        {ok, _} ->
            io:format("[WS] 收到二进制消息: ~p bytes~n", [byte_size(Bin)]),
            {ok, State};
        _ -> {stop, State}
    end;
websocket_handle(_Frame, State) ->
    {ok, State}.

authenticate_connection(Token, DeviceId, State) ->
    case chat_db:authenticate(Token) of
        {ok, UserId} ->
            case chat_db:get_user(UserId) of
                {ok, User} ->
                    Nickname = maps:get(nickname, User, UserId),
                    case chat_db:register_device(UserId, DeviceId) of
                        ok -> ok;
                        _ -> throw(device_registration_failed)
                    end,
                    AuthState = State#{
                        authenticated => true,
                        token => Token,
                        user_id => UserId,
                        device_id => DeviceId,
                        nickname => Nickname
                    },
                    chat_registry:register(UserId, Nickname),
                    io:format("[WS] 用户上线: ~s (~s)~n", [UserId, Nickname]),
                    Welcome = #{
                        <<"type">> => <<"welcome">>,
                        <<"msg">> => <<"认证成功"/utf8>>,
                        <<"user_id">> => UserId,
                        <<"nickname">> => Nickname
                    },
                    self() ! {deliver_pending, UserId},
                    self() ! {deliver_group_pending, UserId, DeviceId},
                    {reply, {text, jsx:encode(Welcome)}, AuthState};
                _ -> send_error(<<"用户不存在">>, State)
            end;
        _ -> send_error(<<"Token 无效或已过期">>, State)
    end.

%% ============================================================
%% 心跳
%% ============================================================

handle_msg(
    #{<<"type">> := <<"ping">>},
    State
) ->
    send_json(#{
        <<"type">> => <<"pong">>,
        <<"ts">> => erlang:system_time(millisecond)
    }, State);

%% ============================================================
%% 公共群聊和私人单聊
%% ============================================================

handle_msg(
    #{<<"type">> := <<"message_ack">>, <<"message_id">> := EncodedId} = Data,
    State
) when is_binary(EncodedId) ->
    UserId = maps:get(user_id, State),
    try
        MessageId = base64:decode(EncodedId),
        DeviceId = maps:get(device_id, State, <<"legacy_device">>),
        AckResult = case {maps:get(<<"room">>, Data, <<"direct">>),
                          maps:get(<<"delivery_seq">>, Data, undefined)} of
            {<<"direct">>, _} -> chat_db:ack_delivery(UserId, DeviceId, MessageId);
            {<<"group">>, Seq} when is_integer(Seq) ->
                chat_db:ack_public_group_delivery(UserId, DeviceId, Seq, MessageId);
            {<<"group">>, _} ->
                case chat_db:ack_public_group_delivery_by_id(UserId, DeviceId, MessageId) of
                    {error, not_found} ->
                        chat_db:ack_group_delivery(UserId, DeviceId, MessageId);
                    Result -> Result
                end;
            {<<"private_group">>, _} ->
                chat_db:ack_group_delivery(UserId, DeviceId, MessageId);
            _ -> {error, invalid_room}
        end,
        case AckResult of
            ok ->
                send_json(#{<<"type">> => <<"message_acked">>,
                            <<"message_id">> => EncodedId,
                            <<"room">> => maps:get(<<"room">>, Data, <<"direct">>)}, State);
            _ -> send_error(<<"消息确认失败">>, State)
        end
    catch
        _:_ -> send_error(<<"消息 ID 格式无效">>, State)
    end;

handle_msg(
    #{
        <<"type">> := <<"chat">>,
        <<"message">> := Content
    } = Data,
    State
) when is_binary(Content), byte_size(Content) > 0,
       byte_size(Content) =< ?MAX_CHAT_MESSAGE_BYTES ->

    case maps:get(<<"to">>, Data, null) of
        null ->
            %% 没有指定接收者：公共群聊
            send_group_message(Content, State);

        <<"grp_", _/binary>> = GroupId ->
            send_private_group_message(GroupId, Content, State);

        ToId when is_binary(ToId), byte_size(ToId) > 0 ->
            %% 指定接收者：私人单聊
            send_direct_message(ToId, Content, State);

        _ ->
            send_error(<<"接收对象格式错误">>, State)
    end;

handle_msg(
    #{<<"type">> := <<"chat">>, <<"message">> := Content},
    State
) when is_binary(Content), byte_size(Content) > ?MAX_CHAT_MESSAGE_BYTES ->
    send_error(<<"消息内容不能超过 64 KiB">>, State);

%% ============================================================
%% 查询聊天记录
%% ============================================================

handle_msg(
    #{<<"type">> := <<"history">>} = Data,
    State
) ->
    case maps:get(<<"room">>, Data, undefined) of
        <<"group">> ->
            send_history(?GROUP_ID, <<"group">>, Data, State);

        <<"private_group">> ->
            GroupId = maps:get(<<"group_id">>, Data, <<>>),
            send_private_group_history(GroupId, Data, State);

        _ ->
            FriendId = maps:get(<<"friend_id">>, Data, undefined),

            case FriendId of
                Friend when is_binary(Friend), byte_size(Friend) > 0 ->
                    MyId = maps:get(user_id, State),
                    case chat_db:are_friends(MyId, Friend) of
                        true ->
                            send_history(Friend, <<"direct">>, Data, State);
                        false ->
                            send_error(<<"无权查看该会话记录">>, State)
                    end;

                _ ->
                    send_error(<<"聊天对象不能为空">>, State)
            end
    end;

%% ============================================================
%% 好友申请 / 接受 / 拒绝
%% ============================================================

handle_msg(
    #{<<"type">> := <<"friend_search">>, <<"query">> := Query,
      <<"request_id">> := RequestId}, State
) when is_binary(Query), byte_size(Query) > 0, byte_size(Query) =< 128,
       is_binary(RequestId) ->
    MyId = maps:get(user_id, State),
    Result = case chat_db:get_user(Query) of
        {ok, User} ->
            Friends = chat_db:get_friends(MyId),
            Incoming = chat_db:pending_friend_requests(MyId),
            IsFriend = lists:any(fun(F) -> maps:get(user_id, F) =:= Query end, Friends),
            IsIncoming = lists:any(fun(F) -> maps:get(user_id, F) =:= Query end, Incoming),
            Relation = if Query =:= MyId -> <<"self">>;
                          IsFriend -> <<"friend">>;
                          IsIncoming -> <<"incoming">>;
                          true -> <<"none">> end,
            #{<<"user">> => User#{relation => Relation}};
        _ -> #{<<"msg">> => <<"未找到该用户">>}
    end,
    send_json(Result#{<<"type">> => <<"friend_search_result">>,
                      <<"request_id">> => RequestId}, State);

handle_msg(
    #{<<"type">> := <<"friend_request">>, <<"friend_id">> := FriendId},
    State
) when is_binary(FriendId), byte_size(FriendId) > 0 ->
    MyId = maps:get(user_id, State),
    case chat_db:request_friend(MyId, FriendId) of
        ok ->
            _ = chat_registry:send_to(FriendId, #{
                <<"type">> => <<"friend_request_received">>,
                <<"user_id">> => MyId
            }),
            send_json(#{<<"type">> => <<"friend_request_sent">>,
                        <<"friend_id">> => FriendId}, State);
        {error, already_friends} -> send_error(<<"你们已经是好友">>, State);
        {error, request_exists} -> send_error(<<"好友申请已发送">>, State);
        {error, incoming_request_exists} -> send_error(<<"对方已向你发送申请，请在好友申请中处理">>, State);
        {error, friend_not_found} -> send_error(<<"用户不存在">>, State);
        {error, _} -> send_error(<<"好友申请发送失败">>, State)
    end;

handle_msg(
    #{<<"type">> := <<"friend_requests">>},
    State
) ->
    Requests = [
        #{<<"user_id">> => maps:get(user_id, R),
          <<"nickname">> => maps:get(nickname, R),
          <<"created_at">> => maps:get(created_at, R)}
        || R <- chat_db:pending_friend_requests(maps:get(user_id, State))
    ],
    send_json(#{<<"type">> => <<"friend_requests">>,
                <<"requests">> => Requests}, State);

handle_msg(
    #{<<"type">> := <<"friend_accept">>, <<"friend_id">> := FromId},
    State
) when is_binary(FromId), byte_size(FromId) > 0 ->
    MyId = maps:get(user_id, State),
    case chat_db:accept_friend_request(MyId, FromId) of
        ok ->
            %% Notify every active session of the requester, then push the
            %% authoritative friend list so the contact appears immediately.
            _ = chat_registry:send_to(FromId, #{
                <<"type">> => <<"friend_added">>,
                <<"user_id">> => MyId
            }),
            _ = chat_registry:send_to(FromId, friend_list_payload(FromId)),
            send_json(#{<<"type">> => <<"friend_added">>,
                        <<"user_id">> => FromId}, State);
        _ -> send_error(<<"好友申请不存在或已处理">>, State)
    end;

handle_msg(
    #{<<"type">> := <<"friend_reject">>, <<"friend_id">> := FromId},
    State
) when is_binary(FromId), byte_size(FromId) > 0 ->
    MyId = maps:get(user_id, State),
    case chat_db:reject_friend_request(MyId, FromId) of
        ok -> send_json(#{<<"type">> => <<"friend_rejected">>,
                          <<"user_id">> => FromId}, State);
        _ -> send_error(<<"好友申请不存在或已处理">>, State)
    end;

%% ============================================================
%% Private group lifecycle and role management
%% ============================================================

handle_msg(#{<<"type">> := <<"group_create">>, <<"name">> := Name}, State)
        when is_binary(Name) ->
    UserId = maps:get(user_id, State),
    case chat_db:create_group(UserId, Name) of
        {ok, GroupId} ->
            send_json(#{<<"type">> => <<"group_created">>,
                        <<"group_id">> => GroupId, <<"name">> => Name}, State);
        {error, user_not_found} -> send_error(<<"用户不存在">>, State);
        _ -> send_error(<<"群名称无效或创建失败">>, State)
    end;

handle_msg(#{<<"type">> := <<"group_list">>}, State) ->
    Groups = [
        #{<<"group_id">> => maps:get(group_id, G),
          <<"name">> => maps:get(name, G),
          <<"owner_id">> => maps:get(owner_id, G)}
        || G <- chat_db:list_groups(maps:get(user_id, State))
    ],
    send_json(#{<<"type">> => <<"group_list">>, <<"groups">> => Groups}, State);

handle_msg(#{<<"type">> := <<"group_invite_list">>}, State) ->
    Invites = [
        #{<<"group_id">> => maps:get(group_id, I),
          <<"name">> => maps:get(name, I),
          <<"from_id">> => maps:get(from_id, I)}
        || I <- chat_db:pending_group_invites(maps:get(user_id, State))
    ],
    send_json(#{<<"type">> => <<"group_invite_list">>,
                <<"invites">> => Invites}, State);

handle_msg(#{<<"type">> := <<"group_invite">>,
             <<"group_id">> := GroupId, <<"user_id">> := TargetId}, State)
        when is_binary(GroupId), is_binary(TargetId) ->
    ActorId = maps:get(user_id, State),
    case chat_db:invite_group_member(ActorId, GroupId, TargetId) of
        ok ->
            _ = chat_registry:send_to(TargetId, #{
                <<"type">> => <<"group_invited">>,
                <<"group_id">> => GroupId
            }),
            send_json(#{<<"type">> => <<"group_invited">>,
                        <<"group_id">> => GroupId,
                        <<"user_id">> => TargetId}, State);
        {error, not_friend} -> send_error(<<"只能邀请好友加入群聊">>, State);
        {error, not_group_member} -> send_error(<<"你不是该群成员">>, State);
        {error, already_member} -> send_error(<<"对方已经是群成员">>, State);
        {error, user_not_found} -> send_error(<<"用户不存在">>, State);
        _ -> send_error(<<"邀请失败">>, State)
    end;

handle_msg(#{<<"type">> := <<"group_invite_accept">>,
             <<"group_id">> := GroupId}, State)
        when is_binary(GroupId) ->
    case chat_db:accept_group_invite(maps:get(user_id, State), GroupId) of
        ok ->
            send_json(#{<<"type">> => <<"group_joined">>,
                        <<"group_id">> => GroupId}, State);
        _ -> send_error(<<"群邀请不存在或已处理">>, State)
    end;

handle_msg(#{<<"type">> := <<"group_members">>,
             <<"group_id">> := GroupId}, State)
        when is_binary(GroupId) ->
    case chat_db:group_members(GroupId, maps:get(user_id, State)) of
        {ok, Members} ->
            Rows = [begin
                MemberId = maps:get(user_id, M),
                Profile = case chat_db:get_user(MemberId) of
                    {ok, P} -> P;
                    _ -> #{}
                end,
                #{<<"user_id">> => MemberId,
                  <<"nickname">> => maps:get(nickname, Profile, maps:get(nickname, M)),
                  <<"avatar_url">> => maps:get(avatar_url, Profile, <<>>),
                  <<"gender">> => maps:get(gender, Profile, <<>>),
                  <<"region">> => maps:get(region, Profile, <<>>),
                  <<"signature">> => maps:get(signature, Profile, <<>>),
                  <<"role">> => atom_to_binary(maps:get(role, M), utf8)}
            end || M <- Members],
            send_json(#{<<"type">> => <<"group_members">>,
                        <<"group_id">> => GroupId, <<"members">> => Rows}, State);
        _ -> send_error(<<"无权查看群成员">>, State)
    end;

handle_msg(#{<<"type">> := <<"group_leave">>,
             <<"group_id">> := GroupId}, State)
        when is_binary(GroupId) ->
    case chat_db:leave_group(maps:get(user_id, State), GroupId) of
        ok -> send_json(#{<<"type">> => <<"group_left">>,
                          <<"group_id">> => GroupId}, State);
        {error, owner_must_transfer_ownership} ->
            send_error(<<"群主需先转让群主身份或解散仅剩自己的群">>, State);
        _ -> send_error(<<"你不是该群成员">>, State)
    end;

handle_msg(#{<<"type">> := <<"group_kick">>,
             <<"group_id">> := GroupId, <<"user_id">> := TargetId}, State)
        when is_binary(GroupId), is_binary(TargetId) ->
    case chat_db:remove_group_member(maps:get(user_id, State), GroupId, TargetId) of
        ok ->
            _ = chat_registry:send_to(TargetId, #{
                <<"type">> => <<"group_removed">>, <<"group_id">> => GroupId
            }),
            send_json(#{<<"type">> => <<"group_member_removed">>,
                        <<"group_id">> => GroupId,
                        <<"user_id">> => TargetId}, State);
        {error, permission_denied} -> send_error(<<"无权移除此成员">>, State);
        {error, cannot_remove_owner} -> send_error(<<"不能移除群主">>, State);
        _ -> send_error(<<"成员移除失败">>, State)
    end;

handle_msg(#{<<"type">> := <<"group_transfer_owner">>,
             <<"group_id">> := GroupId, <<"user_id">> := TargetId}, State)
        when is_binary(GroupId), is_binary(TargetId) ->
    case chat_db:transfer_group_ownership(
            maps:get(user_id, State), GroupId, TargetId) of
        ok ->
            _ = chat_registry:send_to(TargetId, #{
                <<"type">> => <<"group_owner_transferred">>,
                <<"group_id">> => GroupId,
                <<"user_id">> => TargetId
            }),
            send_json(#{<<"type">> => <<"group_owner_transferred">>,
                        <<"group_id">> => GroupId,
                        <<"user_id">> => TargetId}, State);
        {error, target_not_member} -> send_error(<<"新群主必须是现有群成员">>, State);
        _ -> send_error(<<"只有当前群主可以转让群主身份">>, State)
    end;

handle_msg(#{<<"type">> := <<"group_set_role">>,
             <<"group_id">> := GroupId, <<"user_id">> := TargetId,
             <<"role">> := RoleBin}, State)
        when is_binary(GroupId), is_binary(TargetId),
             (RoleBin =:= <<"admin">> orelse RoleBin =:= <<"member">>) ->
    Role = case RoleBin of <<"admin">> -> admin; _ -> member end,
    case chat_db:set_group_role(maps:get(user_id, State),
                                GroupId, TargetId, Role) of
        ok ->
            _ = chat_registry:send_to(TargetId, #{
                <<"type">> => <<"group_role_changed">>,
                <<"group_id">> => GroupId, <<"role">> => RoleBin
            }),
            send_json(#{<<"type">> => <<"group_role_updated">>,
                        <<"group_id">> => GroupId,
                        <<"user_id">> => TargetId,
                        <<"role">> => RoleBin}, State);
        _ -> send_error(<<"只有群主可以调整成员角色">>, State)
    end;

%% ============================================================
%% 获取在线用户列表（所有已登录用户，可直接私聊）
%% ============================================================

handle_msg(
    #{<<"type">> := <<"online_list">>},
    State
) ->
    MyId = maps:get(user_id, State),

    %% Only expose online users who are already authorized contacts.
    FriendIds = [
        maps:get(user_id, Friend)
        || Friend <- chat_db:get_friends(MyId)
    ],
    Users = [
        #{
            <<"user_id">> => Uid,
            <<"nickname">> => Nick,
            <<"online">> => true
        }
        || {Uid, Nick} <- chat_registry:online_users(),
           Uid =/= MyId,
           lists:member(Uid, FriendIds)
    ],

    send_json(#{
        <<"type">> => <<"online_list">>,
        <<"users">> => Users
    }, State);

%% 公共群聊成员：仅返回当前在线的其他用户，不改变好友列表可见性。
handle_msg(#{<<"type">> := <<"public_group_members">>}, State) ->
    MyId = maps:get(user_id, State),
    Users = [
        begin
            Profile = case chat_db:get_user(Uid) of {ok, P} -> P; _ -> #{} end,
            #{<<"user_id">> => Uid,
              <<"nickname">> => maps:get(nickname, Profile, Nick),
              <<"avatar_url">> => maps:get(avatar_url, Profile, <<>>),
              <<"gender">> => maps:get(gender, Profile, <<>>),
              <<"region">> => maps:get(region, Profile, <<>>),
              <<"signature">> => maps:get(signature, Profile, <<>>),
              <<"online">> => true}
        end
        || {Uid, Nick} <- chat_registry:online_users(), Uid =/= MyId
    ],
    send_json(#{<<"type">> => <<"public_group_members">>,
                <<"users">> => Users}, State);

%% 公共群资料：所有已认证用户均可修改。
handle_msg(#{<<"type">> := <<"public_group_info_get">>}, State) ->
    {Name, Announcement} = chat_db:public_group_info(),
    send_json(#{<<"type">> => <<"public_group_info">>,
                <<"name">> => Name, <<"announcement">> => Announcement}, State);

handle_msg(#{<<"type">> := <<"public_group_info_update">>,
             <<"name">> := Name, <<"announcement">> := Announcement}, State)
  when is_binary(Name), byte_size(Name) > 0, byte_size(Name) =< 256,
       is_binary(Announcement), byte_size(Announcement) =< 4096 ->
    case chat_db:update_public_group_info(Name, Announcement) of
        {atomic, ok} ->
            Payload = #{<<"type">> => <<"public_group_info">>,
                        <<"name">> => Name, <<"announcement">> => Announcement},
            chat_registry:broadcast(Payload),
            send_json(Payload, State);
        _ -> send_json(#{<<"type">> => <<"error">>,
                         <<"message">> => <<"保存群资料失败">>}, State)
    end;

%% 个人资料只允许当前已认证用户读取/更新自己的完整资料。
handle_msg(#{<<"type">> := <<"profile_get">>}, State) ->
    UserId = maps:get(user_id, State),
    case chat_db:get_profile(UserId) of
        {ok, Profile} -> send_json(profile_payload(Profile, <<"profile">>), State);
        _ -> send_error(<<"读取个人资料失败">>, State)
    end;

handle_msg(#{<<"type">> := <<"profile_update">>} = Data, State) ->
    UserId = maps:get(user_id, State),
    Profile = #{
        nickname => maps:get(<<"nickname">>, Data, undefined),
        avatar_url => maps:get(<<"avatar_url">>, Data, undefined),
        gender => maps:get(<<"gender">>, Data, undefined),
        region => maps:get(<<"region">>, Data, undefined),
        phone => maps:get(<<"phone">>, Data, undefined),
        signature => maps:get(<<"signature">>, Data, undefined)
    },
    case chat_db:update_profile(UserId, Profile) of
        {ok, Updated} ->
            chat_registry:set_nickname(UserId, maps:get(nickname, Updated)),
            Public = maps:without([phone], Updated),
            Payload = profile_payload(Public, <<"profile_updated">>),
            %% Only public profile fields are broadcast; phone remains private.
            chat_registry:broadcast(Payload),
            _ = chat_registry:send_to(UserId, profile_payload(Updated, <<"profile_updated">>)),
            send_json(profile_payload(Updated, <<"profile_updated">>), State);
        {error, invalid_profile} -> send_error(<<"个人资料格式无效或超出长度限制">>, State);
        _ -> send_error(<<"保存个人资料失败">>, State)
    end;

%% 返回当前用户的完整好友通讯录（包括离线好友）。
%% 在线状态由 chat_registry 实时补充；非好友不会出现在此列表。
handle_msg(
    #{<<"type">> := <<"friend_list">>},
    State
) ->
    MyId = maps:get(user_id, State),
    send_json(friend_list_payload(MyId), State);

%% ============================================================
%% Authenticated, short-lived TURN credentials for WebRTC.
%% The shared secret remains on the Erlang server and is never sent
%% to Flutter. Pion expects username = expiry:userid and
%% password = base64(HMAC-SHA1(shared_secret, username)).
%% ============================================================

handle_msg(#{<<"type">> := <<"rtc_ice_config_request">>,
             <<"request_id">> := RequestId}, State)
        when is_binary(RequestId), byte_size(RequestId) >= 8,
             byte_size(RequestId) =< 128 ->
    io:format("[TURN] ICE 配置请求已收到 user_id=~p request_id=~p~n",
              [maps:get(user_id, State, undefined), RequestId]),
    issue_turn_ice_config(RequestId, State);

%% ============================================================
%% One-to-one WebRTC call signaling. Sender identity always comes
%% from the authenticated WebSocket state, never from client JSON.
%% ============================================================

handle_msg(
    #{<<"type">> := <<"call_invite">>,
      <<"callee_id">> := CalleeId,
      <<"call_id">> := CallId,
      <<"media">> := Media},
    State
) when is_binary(CalleeId), is_binary(CallId),
       (Media =:= <<"audio">> orelse Media =:= <<"video">>) ->
    CallerId = maps:get(user_id, State),
    case chat_db:are_friends(CallerId, CalleeId) of
        false ->
            send_error(<<"只能呼叫已添加的好友">>, State);
        true ->
            case call_registry:invite(CallerId, self(), CalleeId, CallId, Media) of
                ok ->
                    send_json(#{<<"type">> => <<"call_invite_sent">>,
                                <<"call_id">> => CallId,
                                <<"callee_id">> => CalleeId}, State);
                {error, offline} ->
                    send_json(#{<<"type">> => <<"call_failed">>, <<"msg">> => <<"好友当前不在线">>}, State);
                {error, busy_or_invalid} ->
                    send_json(#{<<"type">> => <<"call_failed">>, <<"msg">> => <<"对方或你正在通话，或呼叫参数无效">>}, State);
                _ ->
                    send_json(#{<<"type">> => <<"call_failed">>, <<"msg">> => <<"发起呼叫失败">>}, State)
            end
    end;

handle_msg(#{<<"type">> := <<"call_accept">>,
             <<"call_id">> := CallId}, State) when is_binary(CallId) ->
    UserId = maps:get(user_id, State),
    case call_registry:accept(UserId, self(), CallId) of
        {ok, CallerId} ->
            send_json(#{<<"type">> => <<"call_accept_ok">>,
                        <<"call_id">> => CallId,
                        <<"peer_id">> => CallerId}, State);
        _ ->
            send_json(#{<<"type">> => <<"call_failed">>, <<"msg">> => <<"来电已失效或无权接听">>}, State)
    end;

handle_msg(#{<<"type">> := <<"call_reject">>,
             <<"call_id">> := CallId}, State) when is_binary(CallId) ->
    UserId = maps:get(user_id, State),
    case call_registry:reject(UserId, self(), CallId) of
        {ok, _CallerId} ->
            send_json(#{<<"type">> => <<"call_reject_ok">>,
                        <<"call_id">> => CallId}, State);
        _ ->
            send_json(#{<<"type">> => <<"call_failed">>, <<"msg">> => <<"来电已失效或无权拒绝">>}, State)
    end;

handle_msg(#{<<"type">> := <<"call_signal">>,
             <<"call_id">> := CallId,
             <<"signal_type">> := SignalType,
             <<"payload">> := Payload}, State)
        when is_binary(CallId), is_binary(SignalType), is_map(Payload) ->
    UserId = maps:get(user_id, State),
    case call_registry:relay(UserId, self(), CallId, SignalType, Payload) of
        ok ->
            send_json(#{<<"type">> => <<"call_signal_sent">>,
                        <<"call_id">> => CallId,
                        <<"signal_type">> => SignalType}, State);
        _ ->
            send_json(#{<<"type">> => <<"call_failed">>, <<"msg">> => <<"通话信令无效或无权转发">>}, State)
    end;

handle_msg(#{<<"type">> := <<"call_hangup">>,
             <<"call_id">> := CallId}, State) when is_binary(CallId) ->
    UserId = maps:get(user_id, State),
    case call_registry:hangup(UserId, self(), CallId) of
        {ok, _PeerId} ->
            send_json(#{<<"type">> => <<"call_hangup_ok">>,
                        <<"call_id">> => CallId}, State);
        _ ->
            send_json(#{<<"type">> => <<"call_failed">>, <<"msg">> => <<"通话已结束或无权挂断">>}, State)
    end;

%% ============================================================
%% 未知消息
%% ============================================================

handle_msg(Other, State) ->
    io:format("[WS] 未知消息: ~p~n", [Other]),
    send_error(<<"不支持的消息类型">>, State).

%% ============================================================
%% 发送公共群聊消息
%% ============================================================

send_group_message(Content, State) ->
    UserId = maps:get(user_id, State),

    DeviceId = maps:get(device_id, State, <<"legacy_device">>),
    case chat_db:save_group_message(UserId, DeviceId, ?GROUP_ID, Content) of
        {ok, Timestamp, MessageId, DeliverySeq} ->

            Payload = #{
                <<"type">> => <<"chat">>,
                <<"room">> => <<"group">>,
                <<"message_id">> => MessageId,
                <<"delivery_seq">> => DeliverySeq,
                <<"from">> => UserId,
                <<"to">> => ?GROUP_ID,
                <<"message">> => Content,
                <<"timestamp">> => Timestamp
            },

            %% 广播给所有其他在线用户
            chat_registry:broadcast(Payload),

            %% 给发送者确认
            send_json(#{
                <<"type">> => <<"chat_sent">>,
                <<"room">> => <<"group">>,
                <<"message_id">> => MessageId,
                <<"timestamp">> => Timestamp
            }, State);

        {error, Reason} ->
            io:format("[WS] 群聊保存失败: ~p~n", [Reason]),
            send_error(<<"群聊消息保存失败">>, State)
    end.

%% ============================================================
%% Send and read private group messages
%% ============================================================

send_private_group_message(GroupId, Content, State) ->
    UserId = maps:get(user_id, State),
    case chat_db:is_group_member(UserId, GroupId) of
        false -> send_error(<<"你不是该群成员，无权发送消息">>, State);
        true ->
            DeviceId = maps:get(device_id, State, <<"legacy_device">>),
            case chat_db:save_group_message(UserId, DeviceId, GroupId, Content) of
                {ok, Timestamp, MessageId} ->
                    Payload = #{<<"type">> => <<"chat">>,
                                <<"room">> => <<"private_group">>,
                                <<"group_id">> => GroupId,
                                <<"message_id">> => MessageId,
                                <<"from">> => UserId, <<"to">> => GroupId,
                                <<"message">> => Content,
                                <<"timestamp">> => Timestamp},
                    case chat_db:group_members(GroupId, UserId) of
                        {ok, Members} ->
                            lists:foreach(
                                fun(M) ->
                                    MemberId = maps:get(user_id, M),
                                    chat_registry:send_to_except(MemberId, self(), Payload)
                                end, Members),
                            send_json(#{<<"type">> => <<"chat_sent">>,
                                        <<"room">> => <<"private_group">>,
                                        <<"group_id">> => GroupId,
                                        <<"message_id">> => MessageId,
                                        <<"timestamp">> => Timestamp}, State);
                        _ -> send_error(<<"群成员列表读取失败">>, State)
                    end;
                _ -> send_error(<<"群聊消息保存失败">>, State)
            end
    end.

send_private_group_history(GroupId, Data, State)
        when is_binary(GroupId), byte_size(GroupId) > 0 ->
    UserId = maps:get(user_id, State),
    case parse_history_cursor(Data) of
        {ok, BeforeTs, BeforeId} ->
            case chat_db:group_history_page(UserId, GroupId, 100, BeforeTs, BeforeId) of
                {ok, Page} ->
                    send_history_page(Page, <<"private_group">>,
                                      #{<<"group_id">> => GroupId}, State);
                _ -> send_error(<<"无权查看该群聊天记录">>, State)
            end;
        error -> send_error(<<"历史记录游标无效">>, State)
    end;
send_private_group_history(_, _Data, State) ->
    send_error(<<"群组 ID 无效">>, State).

%% ============================================================
%% 发送私人单聊消息
%% ============================================================

send_direct_message(ToId, Content, State) ->
    UserId = maps:get(user_id, State),

    case ToId =:= UserId of
        true ->
            send_error(<<"不能给自己发送私人消息">>, State);

        false ->
            case chat_db:are_friends(UserId, ToId) of
                true ->
                    save_and_send_direct(ToId, Content, State);
                false ->
                    send_error(<<"只能向已建立好友关系的用户发送私聊消息">>, State)
            end
    end.

save_and_send_direct(ToId, Content, State) ->
    UserId = maps:get(user_id, State),

    case chat_db:save_direct_message(UserId, ToId, Content) of
        {ok, Timestamp, MessageId} ->

            Payload = #{
                <<"type">> => <<"chat">>,
                <<"room">> => <<"direct">>,
                <<"message_id">> => MessageId,
                <<"from">> => UserId,
                <<"to">> => ToId,
                <<"message">> => Content,
                <<"timestamp">> => Timestamp
            },

            IsOnline = chat_registry:send_to(ToId, Payload),

            case IsOnline of
                true ->
                    send_json(#{
                        <<"type">> => <<"chat_sent">>,
                        <<"to">> => ToId,
                        <<"message_id">> => MessageId,
                        <<"timestamp">> => Timestamp
                    }, State);
                false ->
                    send_json(#{
                        <<"type">> => <<"chat_queued">>,
                        <<"to">> => ToId,
                        <<"message_id">> => MessageId,
                        <<"timestamp">> => Timestamp
                    }, State)
            end;

        {error, Reason} ->
            io:format("[WS] 单聊保存失败: ~p~n", [Reason]),
            send_error(<<"消息保存失败">>, State)
    end.

%% ============================================================
%% 查询聊天历史
%% ============================================================

send_history(PeerId, Room, Data, State) ->
    UserId = maps:get(user_id, State),
    case parse_history_cursor(Data) of
        {ok, BeforeTs, BeforeId} ->
            case chat_db:history_page(UserId, PeerId, 100, BeforeTs, BeforeId) of
                {ok, Page} -> send_history_page(Page, Room, #{<<"friend_id">> => PeerId}, State);
                _ -> send_error(<<"历史记录读取失败">>, State)
            end;
        error -> send_error(<<"历史记录游标无效">>, State)
    end.

parse_history_cursor(Data) ->
    case maps:get(<<"cursor">>, Data, undefined) of
        undefined -> {ok, undefined, undefined};
        null -> {ok, undefined, undefined};
        #{<<"timestamp">> := Ts, <<"message_id">> := Encoded}
                when is_integer(Ts), is_binary(Encoded) ->
            try
                Id = base64:decode(Encoded),
                case byte_size(Id) of
                    16 -> {ok, Ts, Id};
                    _ -> error
                end
            catch _:_ -> error end;
        _ -> error
    end.

send_history_page(Page, Room, Extra, State) ->
    Messages = [
        #{<<"message_id">> => maps:get(message_id, M),
          <<"from">> => maps:get(from_id, M),
          <<"to">> => maps:get(to_id, M),
          <<"message">> => maps:get(message, M),
          <<"timestamp">> => maps:get(timestamp, M)}
        || M <- maps:get(messages, Page)
    ],
    Base = #{<<"type">> => <<"history">>,
             <<"room">> => Room,
             <<"messages">> => Messages,
             <<"has_more">> => maps:get(has_more, Page),
             <<"next_cursor">> => maps:get(next_cursor, Page)},
    send_json(maps:merge(Base, Extra), State).

profile_payload(Profile, Type) ->
    #{
        <<"type">> => Type,
        <<"user_id">> => maps:get(user_id, Profile),
        <<"nickname">> => maps:get(nickname, Profile, <<>>),
        <<"avatar_url">> => maps:get(avatar_url, Profile, <<>>),
        <<"gender">> => maps:get(gender, Profile, <<>>),
        <<"region">> => maps:get(region, Profile, <<>>),
        <<"phone">> => maps:get(phone, Profile, <<>>),
        <<"signature">> => maps:get(signature, Profile, <<>>)
    }.

%% Build the authoritative contact list for both request/accept
%% notifications and explicit client refreshes.
friend_list_payload(UserId) ->
    Online = maps:from_list(chat_registry:online_users()),
    Friends = [
        begin
            FriendId = maps:get(user_id, Friend),
            #{
                <<"user_id">> => FriendId,
                <<"nickname">> => maps:get(nickname, Friend, FriendId),
                <<"avatar_url">> => maps:get(avatar_url, Friend, <<>>),
                <<"gender">> => maps:get(gender, Friend, <<>>),
                <<"region">> => maps:get(region, Friend, <<>>),
                <<"signature">> => maps:get(signature, Friend, <<>>),
                <<"online">> => maps:is_key(FriendId, Online)
            }
        end
        || Friend <- chat_db:get_friends(UserId)
    ],
    #{<<"type">> => <<"friend_list">>, <<"friends">> => Friends}.

%% ============================================================
%% JSON 回复
%% ============================================================

send_json(Data, State) ->
    {reply, {text, jsx:encode(Data)}, State}.

issue_turn_ice_config(RequestId, State) ->
    Now = erlang:monotonic_time(millisecond),
    io:format("[TURN] 开始签发 ICE 配置 request_id=~p~n", [RequestId]),
    LastIssued = maps:get(turn_config_last_issued_at, State, undefined),
    case LastIssued of
        Last when is_integer(Last), Now - Last < 3000 ->
            send_turn_error(RequestId, <<"TURN 配置请求过于频繁，请稍后重试">>, State);
        _ ->
            case {os:getenv("GROUPIM_TURN_SECRET"),
                  os:getenv("GROUPIM_TURN_URL")} of
                {Secret, TurnUrl}
                        when is_list(Secret), Secret =/= [],
                             is_list(TurnUrl), TurnUrl =/= [] ->
                    UserId = maps:get(user_id, State),
                    ExpiresAt = erlang:system_time(second) + 3600,
                    ExpiryBin = integer_to_binary(ExpiresAt),
                    Username = <<ExpiryBin/binary, ":", UserId/binary>>,
                    SecretBin = unicode:characters_to_binary(Secret),
                    Mac = crypto:mac(hmac, sha, SecretBin, Username),
                    Password = base64:encode(Mac),
                    IceServers = [
                        #{<<"urls">> => unicode:characters_to_binary(TurnUrl),
                          <<"username">> => Username,
                          <<"credential">> => Password}
                        | optional_turn_tcp_server(Username, Password)
                    ],
                    io:format("[TURN] ICE 配置签发成功 user_id=~p request_id=~p server_count=~p ttl_seconds=3600~n",
                              [UserId, RequestId, length(IceServers)]),
                    Reply = #{
                        <<"type">> => <<"rtc_ice_config">>,
                        <<"request_id">> => RequestId,
                        <<"ice_servers">> => IceServers,
                        <<"expires_at">> => ExpiresAt
                    },
                    send_json(Reply, State#{
                        turn_config_last_issued_at => Now
                    });
                _ ->
                    io:format("[TURN] 配置缺失：GROUPIM_TURN_SECRET 或 GROUPIM_TURN_URL 未设置 request_id=~p~n",
                              [RequestId]),
                    send_turn_error(RequestId,
                        <<"TURN 服务未配置，请检查服务器环境变量 GROUPIM_TURN_SECRET 和 GROUPIM_TURN_URL">>,
                        State#{turn_config_last_issued_at => Now})
            end
    end.

optional_turn_tcp_server(Username, Password) ->
    case os:getenv("GROUPIM_TURN_URL_TCP") of
        TcpUrl when is_list(TcpUrl), TcpUrl =/= [] ->
            [#{<<"urls">> => unicode:characters_to_binary(TcpUrl),
               <<"username">> => Username,
               <<"credential">> => Password}];
        _ ->
            []
    end.

send_turn_error(RequestId, Message, State) ->
    send_json(#{<<"type">> => <<"error">>,
                <<"request_id">> => RequestId,
                <<"msg">> => Message}, State).

send_error(Message, State) ->
    send_json(#{
        <<"type">> => <<"error">>,
        <<"msg">> => Message
    }, State).

%% ============================================================
%% 接收其他 WebSocket 进程发来的消息
%% ============================================================

websocket_info({deliver_pending, UserId},
               #{authenticated := true, user_id := UserId, token := Token} = State) ->
    case chat_db:authenticate(Token) of
        {ok, UserId} ->
            DeviceId = maps:get(device_id, State, <<"legacy_device">>),
            case chat_db:pending_deliveries(UserId, DeviceId, 500, undefined, undefined) of
                {ok, Messages} -> pending_delivery_reply(Messages, UserId, DeviceId, State);
                {error, _} -> {ok, State}
            end;
        _ -> {stop, State}
    end;
websocket_info({deliver_pending_after, UserId, DeviceId, AfterTs, AfterId},
               #{authenticated := true, user_id := UserId, token := Token} = State) ->
    case chat_db:authenticate(Token) of
        {ok, UserId} ->
            case chat_db:pending_deliveries(UserId, DeviceId, 500, AfterTs, AfterId) of
                {ok, Messages} -> pending_delivery_reply(Messages, UserId, DeviceId, State);
                {error, _} -> {ok, State}
            end;
        _ -> {stop, State}
    end;
websocket_info({deliver_pending_batch, [Message | Rest], UserId, DeviceId},
               #{authenticated := true, user_id := UserId, token := Token} = State) ->
    case chat_db:authenticate(Token) of
        {ok, UserId} -> pending_delivery_reply([Message | Rest], UserId, DeviceId, State);
        _ -> {stop, State}
    end;
websocket_info({deliver_group_pending, UserId, DeviceId},
               #{authenticated := true, user_id := UserId, token := Token} = State) ->
    case chat_db:authenticate(Token) of
        {ok, UserId} ->
            case chat_db:pending_group_deliveries(
                    UserId, DeviceId, 500, undefined, undefined) of
                {ok, Messages} ->
                    pending_group_delivery_reply(Messages, UserId, DeviceId, State);
                {error, _} -> {ok, State}
            end;
        _ -> {stop, State}
    end;
websocket_info({deliver_group_pending_after, UserId, DeviceId, AfterTs, AfterId},
               #{authenticated := true, user_id := UserId, token := Token} = State) ->
    case chat_db:authenticate(Token) of
        {ok, UserId} ->
            case chat_db:pending_group_deliveries(
                    UserId, DeviceId, 500, AfterTs, AfterId) of
                {ok, Messages} ->
                    pending_group_delivery_reply(Messages, UserId, DeviceId, State);
                {error, _} -> {ok, State}
            end;
        _ -> {stop, State}
    end;
websocket_info({deliver_group_pending_batch, [Message | Rest], UserId, DeviceId},
               #{authenticated := true, user_id := UserId, token := Token} = State) ->
    case chat_db:authenticate(Token) of
        {ok, UserId} ->
            pending_group_delivery_reply([Message | Rest], UserId, DeviceId, State);
        _ -> {stop, State}
    end;
websocket_info({deliver_public_group_pending, UserId, DeviceId, AfterSeq},
               #{authenticated := true, user_id := UserId, token := Token} = State) ->
    case chat_db:authenticate(Token) of
        {ok, UserId} ->
            case chat_db:pending_public_group_deliveries(
                    UserId, DeviceId, 500, AfterSeq) of
                {ok, Messages} ->
                    public_group_delivery_reply(Messages, UserId, DeviceId, State);
                {error, _} -> {ok, State}
            end;
        _ -> {stop, State}
    end;
websocket_info({deliver_public_group_batch, [Message | Rest], UserId, DeviceId},
               #{authenticated := true, user_id := UserId, token := Token} = State) ->
    case chat_db:authenticate(Token) of
        {ok, UserId} ->
            public_group_delivery_reply([Message | Rest], UserId, DeviceId, State);
        _ -> {stop, State}
    end;
websocket_info({ws_send, Data}, #{authenticated := true, token := Token} = State) ->
    case chat_db:authenticate(Token) of
        {ok, _UserId} -> {reply, {text, jsx:encode(Data)}, State};
        _ -> {stop, State}
    end;

websocket_info(_Info, State) ->
    {ok, State}.

pending_delivery_reply([], _UserId, _DeviceId, State) ->
    {ok, State};
pending_delivery_reply([Message | Rest], UserId, DeviceId, State) ->
    case Rest of
        [] ->
            MessageId = base64:decode(maps:get(message_id, Message)),
            self() ! {deliver_pending_after, UserId, DeviceId,
                      maps:get(timestamp, Message), MessageId};
        _ ->
            self() ! {deliver_pending_batch, Rest, UserId, DeviceId}
    end,
    Payload = #{
        <<"type">> => <<"chat">>,
        <<"room">> => <<"direct">>,
        <<"message_id">> => maps:get(message_id, Message),
        <<"from">> => maps:get(from_id, Message),
        <<"to">> => maps:get(to_id, Message),
        <<"message">> => maps:get(message, Message),
        <<"timestamp">> => maps:get(timestamp, Message)
    },
    {reply, {text, jsx:encode(Payload)}, State}.

pending_group_delivery_reply([], UserId, DeviceId, State) ->
    self() ! {deliver_public_group_pending, UserId, DeviceId, undefined},
    {ok, State};
pending_group_delivery_reply([Message | Rest], UserId, DeviceId, State) ->
    case Rest of
        [] ->
            MessageId = base64:decode(maps:get(message_id, Message)),
            self() ! {deliver_group_pending_after, UserId, DeviceId,
                      maps:get(timestamp, Message), MessageId};
        _ ->
            self() ! {deliver_group_pending_batch, Rest, UserId, DeviceId}
    end,
    Room = maps:get(room, Message),
    GroupId = maps:get(group_id, Message),
    BasePayload = #{
        <<"type">> => <<"chat">>,
        <<"room">> => Room,
        <<"message_id">> => maps:get(message_id, Message),
        <<"from">> => maps:get(from_id, Message),
        <<"to">> => GroupId,
        <<"message">> => maps:get(message, Message),
        <<"timestamp">> => maps:get(timestamp, Message)
    },
    Payload = case Room of
        <<"private_group">> -> BasePayload#{<<"group_id">> => GroupId};
        _ -> BasePayload
    end,
    {reply, {text, jsx:encode(Payload)}, State}.

public_group_delivery_reply([], _UserId, _DeviceId, State) ->
    {ok, State};
public_group_delivery_reply([Message | Rest], UserId, DeviceId, State) ->
    Seq = maps:get(delivery_seq, Message),
    case Rest of
        [] ->
            self() ! {deliver_public_group_pending, UserId, DeviceId, Seq};
        _ ->
            self() ! {deliver_public_group_batch, Rest, UserId, DeviceId}
    end,
    Payload = #{
        <<"type">> => <<"chat">>,
        <<"room">> => <<"group">>,
        <<"message_id">> => maps:get(message_id, Message),
        <<"delivery_seq">> => Seq,
        <<"from">> => maps:get(from_id, Message),
        <<"to">> => <<"__group__">>,
        <<"message">> => maps:get(message, Message),
        <<"timestamp">> => maps:get(timestamp, Message)
    },
    {reply, {text, jsx:encode(Payload)}, State}.

%% ============================================================
%% 连接断开
%% ============================================================

terminate(Reason, _Req, State) ->
    case State of
        #{authenticated := true, user_id := UserId} ->
            %% Call state is bound to the exact WebSocket session, so closing
            %% one device cannot leave a dangling peer connection.
            _ = call_registry:session_disconnected(UserId, self()),
            chat_registry:unregister(UserId),
            io:format(
                "[WS] 用户下线: ~s, Reason=~p~n",
                [UserId, Reason]
            );

        _ ->
            ok
    end,

    ok.