-module(chat_db).

-define(TOKEN_TTL_MS, 604800000). %% 7 days

-export([
    start/0,
    public_group_info/0,
    update_public_group_info/2,
    login/2,
    register/3,
    authenticate/1,
    revoke_token/1,
    get_friends/1,
    get_user/1,
    get_profile/1,
    update_profile/2,
    add_friend/2,
    request_friend/2,
    accept_friend_request/2,
    reject_friend_request/2,
    pending_friend_requests/1,
    remove_friend/2,
    can_access_attachment/2,
    begin_upload/2,
    reserve_upload_bytes/3,
    release_upload/2,
    commit_upload/3,
    recover_upload_reservations/0,
    recover_stale_upload_reservations/1,
    claim_expired_uploads/1,
    finish_upload_cleanup/1,
    cancel_upload_cleanup/1,
    legacy_attachment_names/0,
    backfill_legacy_uploads/1,
    create_group/2,
    list_groups/1,
    invite_group_member/3,
    pending_group_invites/1,
    accept_group_invite/2,
    group_members/2,
    leave_group/2,
    remove_group_member/3,
    set_group_role/4,
    transfer_group_ownership/3,
    is_group_member/2,
    group_history/3,
    group_history_page/5,
    are_friends/2,
    save_message/3,
    save_direct_message/3,
    pending_deliveries/2,
    pending_deliveries/4,
    register_device/2,
    pending_deliveries/5,
    ack_delivery/2,
    ack_delivery/3,
    save_group_message/4,
    pending_group_deliveries/5,
    ack_group_delivery/3,
    pending_public_group_deliveries/4,
    ack_public_group_delivery/4,
    ack_public_group_delivery_by_id/3,
    history/3,
    history_page/5
]).

%% Mnesia 表：
%% users    用户信息
%% tokens   登录 Token
%% friends  双向好友关系
%% messages 聊天记录

start() ->
    application:ensure_all_started(crypto),
    create_schema(),
    case application:ensure_all_started(mnesia) of
        {ok, _} ->
            create_tables();
        {error, {mnesia, {already_started, mnesia}}} ->
            create_tables();
        {error, Reason} ->
            {error, {start_mnesia_failed, Reason}}
    end.

public_group_info() ->
    case mnesia:transaction(fun() -> mnesia:read(public_group_info, public, read) end) of
        {atomic, [{public_group_info, public, Name, Announcement}]} ->
            {Name, Announcement};
        _ -> {<<"公共群聊">>, <<>>}
    end.

update_public_group_info(Name, Announcement) ->
    mnesia:transaction(fun() ->
        mnesia:write({public_group_info, public, Name, Announcement})
    end).

create_schema() ->
    case mnesia:create_schema([node()]) of
        ok ->
            ok;
        {error, {_, {already_exists, _}}} ->
            ok;
        {error, {already_exists, _}} ->
            ok;
        {error, Reason} ->
            %% 已存在的 schema 在不同 OTP 版本中可能有不同错误包装。
            case io_lib:format("~p", [Reason]) of
                Text ->
                    case string:find(lists:flatten(Text), "already_exists") of
                        nomatch -> erlang:error({create_schema_failed, Reason});
                        _ -> ok
                    end
            end
    end.

create_tables() ->
    Tables = [
        {users, [id, username, password_hash, nickname]},
        {user_profiles, [id, avatar_url, gender, region, phone, signature, updated_at]},
        {tokens, [token, user_id, created_at]},
        {friends, [id, user_id, friend_id, created_at]},
        {friend_requests, [id, from_id, to_id, created_at]},
        {groups, [id, name, owner_id, created_at]},
        {public_group_info, [id, name, announcement]},
        {group_members, [id, group_id, user_id, role, joined_at]},
        {group_invites, [id, group_id, from_id, to_id, created_at]},
        {messages, [id, from_id, to_id, content, timestamp]},
        {message_attachments, [id, file_name, message_id]},
        {upload_usage, [id, used_bytes, reserved_bytes, active_uploads]},
        {upload_reservations, [id, user_id, reserved_bytes, created_at, status]},
        {uploaded_files, [id, owner_id, size, created_at, status]},
        {message_deliveries, [id, user_id, message_id, created_at]},
        {user_devices, [id, user_id, device_id, created_at, last_seen]},
        {message_deliveries_v2, [id, user_id, device_id, message_id, created_at]},
        {group_message_deliveries, [id, user_id, device_id, message_id, room, conversation_id, created_at]},
        {schema_migrations, [version, applied_at]}
    ],
    lists:foreach(fun create_table/1, Tables),
    create_message_timeline_table(),
    create_group_delivery_timeline_table(),
    create_public_group_tables(),
    case mnesia:wait_for_tables(
        [users, user_profiles, tokens, friends, friend_requests, groups, public_group_info, group_members,
         group_invites, messages, message_attachments, upload_usage,
         upload_reservations, uploaded_files, message_deliveries, user_devices,
         message_deliveries_v2, group_message_deliveries,
         schema_migrations, message_timeline, group_delivery_timeline,
         public_group_messages, public_group_devices, public_group_ack_gaps], 30000) of
        ok ->
            migrate_public_group_device_schema(),
            migrate_upload_reservation_schema(),
            ensure_indexes(),
            backfill_message_timeline(),
            backfill_message_attachments(),
            backfill_group_delivery_timeline(),
            ensure_public_group_cutover(),
            maybe_seed(),
            ok;
        {timeout, BadTables} ->
            {error, {mnesia_tables_timeout, BadTables}};
        {error, Reason} ->
            {error, {mnesia_tables_failed, Reason}}
    end.

migrate_upload_reservation_schema() ->
    case mnesia:table_info(upload_reservations, attributes) of
        [id, user_id, reserved_bytes, created_at] ->
            Transform = fun(
                {upload_reservations, FileName, UserId, ReservedBytes, CreatedAt}
            ) ->
                {upload_reservations, FileName, UserId, ReservedBytes,
                 CreatedAt, active}
            end,
            case mnesia:transform_table(
                    upload_reservations, Transform,
                    [id, user_id, reserved_bytes, created_at, status]) of
                {atomic, ok} -> ok;
                {aborted, Reason} ->
                    erlang:error({upload_reservation_schema_migration_failed, Reason})
            end;
        [id, user_id, reserved_bytes, created_at, status] ->
            ok;
        Attributes ->
            erlang:error({unexpected_upload_reservation_attributes, Attributes})
    end.

legacy_attachment_names() ->
    try
        Rows = mnesia:dirty_match_object(
            {message_attachments, '_', '_', '_'}),
        Names = lists:usort([
            FileName ||
                {message_attachments, _Key, FileName, _MessageId} <- Rows,
                valid_attachment_filename(FileName)
        ]),
        {ok, Names}
    catch
        Class:Reason -> {error, {Class, Reason}}
    end.

backfill_legacy_uploads(Items) when is_list(Items) ->
    case mnesia:transaction(fun() ->
        case mnesia:read(schema_migrations, legacy_upload_quota_v1, write) of
            [_] ->
                ok;
            [] ->
                lists:foreach(
                    fun({FileName, Size})
                            when is_binary(FileName), is_integer(Size), Size >= 0 ->
                        case mnesia:read(uploaded_files, FileName, write) of
                            [] ->
                                {GlobalUsed, GlobalReserved, GlobalActive} =
                                    read_upload_usage(global, write),
                                Now = erlang:system_time(millisecond),
                                mnesia:write({uploaded_files, FileName,
                                              <<"__legacy__">>, Size, Now, referenced}),
                                write_upload_usage(global, GlobalUsed + Size,
                                                   GlobalReserved, GlobalActive);
                            [_] ->
                                ok
                        end;
                       (Invalid) ->
                        mnesia:abort({invalid_legacy_upload_metadata, Invalid})
                    end,
                    Items),
                mnesia:write({schema_migrations, legacy_upload_quota_v1,
                              erlang:system_time(millisecond)}),
                ok
        end
    end) of
        {atomic, Result} -> Result;
        {aborted, Reason} -> {error, Reason}
    end;
backfill_legacy_uploads(_) ->
    {error, invalid_arguments}.

%% Ordered timeline keys make older-page reads proportional to page size,
%% rather than the total number of messages in a conversation.
create_message_timeline_table() ->
    case mnesia:create_table(message_timeline, [
        {attributes, [key, message_id]},
        {type, ordered_set},
        {disc_copies, [node()]}
    ]) of
        {atomic, ok} -> ok;
        {aborted, {already_exists, message_timeline}} -> ok;
        {aborted, Reason} ->
            erlang:error({create_table_failed, message_timeline, Reason})
    end.

%% Public group messages are stored once. Per-device ACK state tracks the
%% highest contiguous acknowledged sequence plus out-of-order ACK gaps.
create_public_group_tables() ->
    create_ordered_table(public_group_messages,
        [seq, message_id, from_id, content, timestamp]),
    create_table({public_group_devices,
        [id, user_id, device_id, acked_seq]}),
    create_ordered_table(public_group_ack_gaps,
        [key, user_id, device_id, seq]).

migrate_public_group_device_schema() ->
    case mnesia:table_info(public_group_devices, attributes) of
        [id, user_id, device_id, acked_seq, acked_gaps] ->
            {atomic, LegacyRows} = mnesia:transaction(fun() ->
                mnesia:foldl(fun(Row, Acc) -> [Row | Acc] end,
                             [], public_group_devices)
            end),
            lists:foreach(
                fun({public_group_devices, {UserId, DeviceId}, UserId,
                     DeviceId, _AckedSeq, Gaps}) ->
                    lists:foreach(
                        fun(Seq) ->
                            mnesia:dirty_write({
                                public_group_ack_gaps,
                                {UserId, DeviceId, Seq}, UserId, DeviceId, Seq
                            })
                        end, Gaps)
                end, LegacyRows),
            case mnesia:transform_table(
                    public_group_devices,
                    fun({public_group_devices, Key, UserId, DeviceId,
                         AckedSeq, _Gaps}) ->
                        {public_group_devices, Key, UserId, DeviceId, AckedSeq}
                    end,
                    [id, user_id, device_id, acked_seq]) of
                {atomic, ok} -> ok;
                {aborted, Reason} ->
                    erlang:error({public_group_device_migration_failed, Reason})
            end;
        [id, user_id, device_id, acked_seq] ->
            ok;
        Other ->
            erlang:error({unexpected_public_group_devices_schema, Other})
    end.

create_ordered_table(Name, Attributes) ->
    case mnesia:create_table(Name, [
        {attributes, Attributes},
        {type, ordered_set},
        {disc_copies, [node()]}
    ]) of
        {atomic, ok} -> ok;
        {aborted, {already_exists, Name}} -> ok;
        {aborted, Reason} -> erlang:error({create_table_failed, Name, Reason})
    end.

%% Ordered per-device index for bounded group-delivery pagination.
%% Key order is {UserId, DeviceId, CreatedAt, MessageId}.
create_group_delivery_timeline_table() ->
    case mnesia:create_table(group_delivery_timeline, [
        {attributes, [key, delivery_key]},
        {type, ordered_set},
        {disc_copies, [node()]}
    ]) of
        {atomic, ok} -> ok;
        {aborted, {already_exists, group_delivery_timeline}} -> ok;
        {aborted, Reason} ->
            erlang:error({create_table_failed, group_delivery_timeline, Reason})
    end.

group_delivery_timeline_key(
        {group_message_deliveries, _DeliveryKey, UserId, DeviceId,
         MessageId, _Room, _ConversationId, CreatedAt}) ->
    {UserId, DeviceId, CreatedAt, MessageId}.

write_group_delivery_timeline(Row) ->
    {group_message_deliveries, DeliveryKey, _UserId, _DeviceId,
     _MessageId, _Room, _ConversationId, _CreatedAt} = Row,
    mnesia:write({group_delivery_timeline,
                  group_delivery_timeline_key(Row), DeliveryKey}).

delete_group_delivery(Row) ->
    {group_message_deliveries, DeliveryKey, _UserId, _DeviceId,
     _MessageId, _Room, _ConversationId, _CreatedAt} = Row,
    mnesia:delete({group_message_deliveries, DeliveryKey}),
    mnesia:delete({group_delivery_timeline, group_delivery_timeline_key(Row)}).

%% One-time, restart-safe backfill for the ordered delivery index.
backfill_group_delivery_timeline() ->
    case mnesia:dirty_read(schema_migrations, group_delivery_timeline_v1) of
        [_] -> ok;
        [] ->
            backfill_group_delivery_rows(mnesia:dirty_first(group_message_deliveries)),
            mnesia:dirty_write({
                schema_migrations, group_delivery_timeline_v1,
                erlang:system_time(millisecond)
            }),
            ok
    end.

backfill_group_delivery_rows('$end_of_table') ->
    ok;
backfill_group_delivery_rows(Key) ->
    case mnesia:dirty_read(group_message_deliveries, Key) of
        [Row] ->
            mnesia:dirty_write({
                group_delivery_timeline, group_delivery_timeline_key(Row), Key
            });
        [] -> ok
    end,
    backfill_group_delivery_rows(mnesia:dirty_next(group_message_deliveries, Key)).

%% One-time, restart-safe migration for messages written before the timeline
%% table existed. Dirty writes are idempotent; the marker is written last.
backfill_message_timeline() ->
    case mnesia:dirty_read(schema_migrations, message_timeline_v1) of
        [_] -> ok;
        [] ->
            backfill_message_rows(mnesia:dirty_first(messages)),
            mnesia:dirty_write({
                schema_migrations, message_timeline_v1,
                erlang:system_time(millisecond)
            }),
            ok
    end.

backfill_message_rows('$end_of_table') ->
    ok;
backfill_message_rows(Id) ->
    case mnesia:dirty_read(messages, Id) of
        [{messages, Id, FromId, ToId, _Content, Timestamp}] ->
            Conversation = conversation_key(FromId, ToId),
            Key = {Conversation, Timestamp, Id},
            mnesia:dirty_write({message_timeline, Key, Id});
        [] ->
            ok
    end,
    backfill_message_rows(mnesia:dirty_next(messages, Id)).

%% Attachment references are indexed by their generated on-disk filename.
%% Only the four media message formats emitted by the Flutter client qualify.
extract_attachment_filename(Content) when is_binary(Content) ->
    Prefixes = [<<"[img]">>, <<"[video]">>, <<"[file]">>, <<"[voice]">>],
    IsMedia = lists:any(
        fun(Prefix) ->
            Size = byte_size(Prefix),
            byte_size(Content) >= Size andalso
                binary:part(Content, 0, Size) =:= Prefix
        end, Prefixes),
    case IsMedia of
        true ->
            case binary:match(Content, <<"/files/">>) of
                {Position, Length} ->
                    Start = Position + Length,
                    Tail = binary:part(Content, Start, byte_size(Content) - Start),
                    [FileName | _] = binary:split(Tail, <<"|">>),
                    case valid_attachment_filename(FileName) of
                        true -> {ok, FileName};
                        false -> none
                    end;
                nomatch ->
                    none
            end;
        false ->
            none
    end;
extract_attachment_filename(_) ->
    none.

valid_attachment_filename(FileName) when is_binary(FileName) ->
    re:run(FileName, <<"^[0-9a-f]{32}\\.[a-z0-9]{2,5}$">>,
           [{capture, none}]) =:= match;
valid_attachment_filename(_) ->
    false.

%% One-time, restart-safe migration for pre-index attachment references.
backfill_message_attachments() ->
    case mnesia:dirty_read(schema_migrations, message_attachments_v1) of
        [_] -> ok;
        [] ->
            backfill_message_attachment_rows(mnesia:dirty_first(messages)),
            mnesia:dirty_write({
                schema_migrations, message_attachments_v1,
                erlang:system_time(millisecond)
            }),
            ok
    end.

backfill_message_attachment_rows('$end_of_table') ->
    ok;
backfill_message_attachment_rows(Id) ->
    case mnesia:dirty_read(messages, Id) of
        [{messages, Id, _FromId, _ToId, Content, _Timestamp}] ->
            case extract_attachment_filename(Content) of
                {ok, FileName} ->
                    mnesia:dirty_write({
                        message_attachments, {FileName, Id}, FileName, Id
                    });
                none ->
                    ok
            end;
        [] ->
            ok
    end,
    backfill_message_attachment_rows(mnesia:dirty_next(messages, Id)).

conversation_key(_FromId, <<"__group__">>) ->
    {public_lobby};
conversation_key(_FromId, <<"grp_", _/binary>> = GroupId) ->
    {private_group, GroupId};
conversation_key(UserA, UserB) when UserA =< UserB ->
    {direct, UserA, UserB};
conversation_key(UserA, UserB) ->
    {direct, UserB, UserA}.

%% Add secondary indexes idempotently; Mnesia record positions include
%% the record tag at tuple element 1, so the first attribute is position 2.
ensure_indexes() ->
    lists:foreach(
        fun({Table, Attribute}) -> ensure_table_index(Table, Attribute) end,
        [
            {friends, user_id},
            {friend_requests, to_id},
            {group_members, user_id},
            {group_invites, to_id},
            {messages, from_id},
            {messages, to_id},
            {message_attachments, file_name},
            {upload_reservations, user_id},
            {uploaded_files, owner_id},
            {message_deliveries, user_id},
            {user_devices, user_id},
            {message_deliveries_v2, user_id},
            {message_deliveries_v2, device_id},
            {group_message_deliveries, user_id},
            {group_message_deliveries, device_id},
            {public_group_ack_gaps, user_id},
            {public_group_messages, message_id}
        ]
    ).

ensure_table_index(Table, Attribute) ->
    Attributes = mnesia:table_info(Table, attributes),
    Position = attribute_position(Attribute, Attributes, 2),
    case lists:member(Position, mnesia:table_info(Table, index)) of
        true -> ok;
        false ->
            case mnesia:add_table_index(Table, Position) of
                {atomic, ok} -> ok;
                {aborted, {already_exists, Table, Position}} -> ok;
                {aborted, Reason} ->
                    erlang:error({add_table_index_failed, Table, Attribute, Reason})
            end
    end.

attribute_position(Attribute, [Attribute | _], Position) ->
    Position;
attribute_position(Attribute, [_ | Rest], Position) ->
    attribute_position(Attribute, Rest, Position + 1);
attribute_position(Attribute, [], _Position) ->
    erlang:error({unknown_table_attribute, Attribute}).

create_table({Table, Attributes}) ->
    case mnesia:create_table(Table, [
        {attributes, Attributes},
        {disc_copies, [node()]}
    ]) of
        {atomic, ok} ->
            ok;
        {aborted, {already_exists, Table}} ->
            ok;
        {aborted, Reason} ->
            erlang:error({create_table_failed, Table, Reason})
    end.

%% Demo accounts are opt-in and must never be created by default.
maybe_seed() ->
    case application:get_env(imdemo, seed_demo_data, false) of
        true -> seed();
        _ -> ok
    end.

seed() ->
    ensure_user(<<"admin">>, <<"123456">>, <<"管理员">>),
    ensure_user(<<"alice">>, <<"123456">>, <<"Alice">>),
    ensure_user(<<"bob">>, <<"123456">>, <<"Bob">>),
    add_friend(<<"admin">>, <<"alice">>),
    add_friend(<<"admin">>, <<"bob">>),
    add_friend(<<"alice">>, <<"bob">>),
    ok.

ensure_user(UserId, Password, Nickname) ->
    _ = mnesia:transaction(fun() ->
        case mnesia:read(users, UserId, write) of
            [] ->
                mnesia:write({users, UserId, UserId,
                              password_hash(Password), Nickname});
            _ ->
                ok
        end
    end),
    ok.

%% PBKDF2-HMAC-SHA256 with a per-password random salt.
%% Legacy 32-byte SHA-256 hashes are verified once and upgraded on login.
password_hash(Password) ->
    Salt = crypto:strong_rand_bytes(16),
    Iterations = 210000,
    Derived = crypto:pbkdf2_hmac(sha256, Password, Salt, Iterations, 32),
    <<"pbkdf2_sha256$",
      (integer_to_binary(Iterations))/binary, "$",
      (base64:encode(Salt))/binary, "$",
      (base64:encode(Derived))/binary>>.

verify_password(Password, <<"pbkdf2_sha256$", Rest/binary>>) ->
    try
        [IterationsBin, Salt64, Expected64] = binary:split(Rest, <<"$">>, [global]),
        Iterations = binary_to_integer(IterationsBin),
        Salt = base64:decode(Salt64),
        Expected = base64:decode(Expected64),
        Iterations > 0 andalso Iterations =< 1000000 andalso
            secure_equal(
                crypto:pbkdf2_hmac(sha256, Password, Salt, Iterations, 32),
                Expected
            )
    catch
        _:_ -> false
    end;
verify_password(Password, LegacyHash)
        when is_binary(LegacyHash), byte_size(LegacyHash) =:= 32 ->
    secure_equal(crypto:hash(sha256, Password), LegacyHash);
verify_password(_, _) ->
    false.

is_legacy_password_hash(Hash) ->
    is_binary(Hash) andalso byte_size(Hash) =:= 32.

secure_equal(A, B) when byte_size(A) =:= byte_size(B) ->
    secure_equal(A, B, 0) =:= 0;
secure_equal(_, _) ->
    false.

secure_equal(<<>>, <<>>, Acc) ->
    Acc;
secure_equal(<<A, ARest/binary>>, <<B, BRest/binary>>, Acc) ->
    secure_equal(ARest, BRest, Acc bor (A bxor B)).

login(Username, Password)
        when is_binary(Username), is_binary(Password) ->
    login_attempt(Username, Password, 2);
login(_, _) ->
    {error, <<"用户名或密码格式错误"/utf8>>}.

%% PBKDF2 is intentionally performed outside the Mnesia transaction. Holding
%% a write lock on the user row during 210k hash iterations serializes logins
%% for the same account and increases contention for unrelated DB work.
login_attempt(Username, Password, Retries) ->
    case mnesia:dirty_read(users, Username) of
        [{users, UserId, _Name, StoredHash, _Nickname}] ->
            case verify_password(Password, StoredHash) of
                false ->
                    {error, <<"账号或密码错误"/utf8>>};
                true ->
                    NewHash = case is_legacy_password_hash(StoredHash) of
                        true -> password_hash(Password);
                        false -> StoredHash
                    end,
                    Token = base64:encode(crypto:strong_rand_bytes(32)),
                    Now = erlang:system_time(millisecond),
                    case mnesia:transaction(fun() ->
                        case mnesia:read(users, Username, write) of
                            [{users, UserId, _CurrentName, StoredHash, CurrentNickname}] ->
                                case NewHash =:= StoredHash of
                                    true -> ok;
                                    false ->
                                        mnesia:write({users, UserId, Username,
                                                      NewHash, CurrentNickname})
                                end,
                                mnesia:write({tokens, Token, UserId, Now}),
                                {ok, UserId, CurrentNickname, Token};
                            [{users, UserId, _CurrentName, _ChangedHash, _CurrentNickname}] ->
                                retry;
                            _ ->
                                {error, <<"账号或密码错误"/utf8>>}
                        end
                    end) of
                        {atomic, retry} when Retries > 0 ->
                            login_attempt(Username, Password, Retries - 1);
                        {atomic, retry} ->
                            {error, <<"账号状态已变化，请重试"/utf8>>};
                        {atomic, Result} ->
                            Result;
                        {aborted, Reason} ->
                            {error, unicode:characters_to_binary(
                                io_lib:format("数据库错误: ~p", [Reason]))}
                    end
            end;
        _ ->
            {error, <<"账号或密码错误"/utf8>>}
    end.

%% 注册新用户。用户名只允许 3-20 位英文字母、数字和下划线。
%% 密码至少 6 位；昵称为 1-30 个 UTF-8 字节以内的文本（此处按字节限制）。
register(Username, Password, Nickname)
        when is_binary(Username), is_binary(Password), is_binary(Nickname) ->
    ValidUsername = re:run(Username, <<"^[A-Za-z0-9_]{3,20}$">>,
                           [{capture, none}]) =:= match,
    ValidPassword = byte_size(Password) >= 6 andalso byte_size(Password) =< 64,
    ValidNickname = byte_size(Nickname) >= 1 andalso byte_size(Nickname) =< 90,
    case {ValidUsername, ValidPassword, ValidNickname} of
        {false, _, _} -> {error, <<"用户名需为 3-20 位字母、数字或下划线"/utf8>>};
        {_, false, _} -> {error, <<"密码长度需为 6-64 位"/utf8>>};
        {_, _, false} -> {error, <<"昵称不能为空且不能超过 30 个汉字左右"/utf8>>};
        {true, true, true} ->
            Hash = password_hash(Password),
            case mnesia:transaction(fun() ->
                case mnesia:read(users, Username, write) of
                    [] ->
                        mnesia:write({users, Username, Username, Hash, Nickname}),
                        LegacyKey = {Username, <<"legacy_device">>},
                        mnesia:write({public_group_devices, LegacyKey, Username,
                                      <<"legacy_device">>,
                                      current_public_group_sequence()}),
                        {ok, Username, Nickname};
                    _ ->
                        {error, <<"用户名已存在"/utf8>>}
                end
            end) of
                {atomic, Result} -> Result;
                {aborted, Reason} ->
                    {error, unicode:characters_to_binary(io_lib:format("注册失败: ~p", [Reason]))}
            end
    end;
register(_, _, _) ->
    {error, <<"注册参数格式错误"/utf8>>}.

authenticate(Token) when is_binary(Token), byte_size(Token) > 0 ->
    Now = erlang:system_time(millisecond),
    case mnesia:transaction(fun() ->
        case mnesia:read(tokens, Token, write) of
            [{tokens, Token, UserId, CreatedAt}]
                    when is_integer(CreatedAt),
                         Now >= CreatedAt,
                         Now - CreatedAt =< ?TOKEN_TTL_MS ->
                {ok, UserId};
            [{tokens, Token, _UserId, _CreatedAt}] ->
                mnesia:delete({tokens, Token}),
                {error, expired_token};
            [] ->
                {error, invalid_token}
        end
    end) of
        {atomic, Result} -> Result;
        {aborted, _} -> {error, database_error}
    end;
authenticate(_) ->
    {error, invalid_token}.

%% Revoke a session token. The operation is intentionally idempotent.
revoke_token(Token) when is_binary(Token), byte_size(Token) > 0 ->
    case mnesia:transaction(fun() ->
        mnesia:delete({tokens, Token}),
        ok
    end) of
        {atomic, ok} -> ok;
        {aborted, Reason} -> {error, Reason}
    end;
revoke_token(_) ->
    {error, invalid_token}.

get_user(UserId) ->
    case mnesia:transaction(fun() ->
        case mnesia:read(users, UserId, read) of
            [{users, Id, Username, _Hash, Nickname}] ->
                {ok, maps:merge(
                    #{user_id => Id, username => Username, nickname => Nickname},
                    profile_fields(mnesia:read(user_profiles, Id, read), false))};
            [] ->
                {error, not_found}
        end
    end) of
        {atomic, Result} -> Result;
        {aborted, Reason} -> {error, Reason}
    end.

get_profile(UserId) ->
    case get_user(UserId) of
        {ok, User} ->
            case mnesia:transaction(fun() ->
                profile_fields(mnesia:read(user_profiles, UserId, read), true)
            end) of
                {atomic, PrivateFields} -> {ok, maps:merge(User, PrivateFields)};
                {aborted, Reason} -> {error, Reason}
            end;
        Error -> Error
    end.

update_profile(UserId, Profile) when is_map(Profile) ->
    Nickname = maps:get(nickname, Profile, undefined),
    Avatar = maps:get(avatar_url, Profile, undefined),
    Gender = maps:get(gender, Profile, undefined),
    Region = maps:get(region, Profile, undefined),
    Phone = maps:get(phone, Profile, undefined),
    Signature = maps:get(signature, Profile, undefined),
    case valid_profile_fields(Nickname, Avatar, Gender, Region, Phone, Signature) of
        false -> {error, invalid_profile};
        true ->
            case mnesia:transaction(fun() ->
                case mnesia:read(users, UserId, write) of
                    [{users, Id, Username, Hash, OldNickname}] ->
                        NewNickname = case Nickname of
                            undefined -> OldNickname;
                            _ -> Nickname
                        end,
                        case validate_avatar_reference(Avatar, Id) of
                            ok -> ok;
                            {error, AvatarReason} -> mnesia:abort(AvatarReason)
                        end,
                        mnesia:write({users, Id, Username, Hash, NewNickname}),
                        Old = profile_fields(mnesia:read(user_profiles, Id, write), true),
                        Values = #{
                            avatar_url => choose_profile_value(Avatar, maps:get(avatar_url, Old)),
                            gender => choose_profile_value(Gender, maps:get(gender, Old)),
                            region => choose_profile_value(Region, maps:get(region, Old)),
                            phone => choose_profile_value(Phone, maps:get(phone, Old)),
                            signature => choose_profile_value(Signature, maps:get(signature, Old))
                        },
                        mnesia:write({user_profiles, Id,
                            maps:get(avatar_url, Values), maps:get(gender, Values),
                            maps:get(region, Values), maps:get(phone, Values),
                            maps:get(signature, Values), erlang:system_time(millisecond)}),
                        {ok, maps:merge(#{user_id => Id, username => Username,
                                          nickname => NewNickname}, Values)};
                    [] -> {error, not_found}
                end
            end) of
                {atomic, Result} -> Result;
                {aborted, Reason} -> {error, Reason}
            end
    end;
update_profile(_, _) ->
    {error, invalid_profile}.

choose_profile_value(undefined, Existing) -> Existing;
choose_profile_value(Value, _Existing) -> Value.

valid_profile_fields(Nickname, Avatar, Gender, Region, Phone, Signature) ->
    valid_optional_text(Nickname, 1, 64) andalso
    valid_optional_text(Avatar, 0, 2048) andalso
    valid_optional_text(Gender, 0, 16) andalso
    valid_optional_text(Region, 0, 128) andalso
    valid_optional_text(Phone, 0, 32) andalso
    valid_optional_text(Signature, 0, 240).

valid_optional_text(undefined, _Min, _Max) -> true;
valid_optional_text(Value, Min, Max) when is_binary(Value) ->
    byte_size(Value) >= Min andalso byte_size(Value) =< Max;
valid_optional_text(_, _, _) -> false.

%% Avatar URLs must refer to an image uploaded by this same account.
%% This prevents arbitrary external URLs and cross-account file references.
validate_avatar_reference(undefined, _UserId) -> ok;
validate_avatar_reference(<<>>, _UserId) -> ok;
validate_avatar_reference(Avatar, UserId) when is_binary(Avatar) ->
    Pattern = <<"^/files/([0-9a-f]{32}\\.(?:jpg|jpeg|png|gif|webp|bmp))$">>,
    case re:run(Avatar, Pattern, [{capture, [1], binary}]) of
        {match, [FileName]} ->
            case mnesia:read(uploaded_files, FileName, write) of
                [{uploaded_files, FileName, UserId, Size, CreatedAt, Status}]
                        when Status =:= unreferenced; Status =:= referenced ->
                    mnesia:write({uploaded_files, FileName, UserId, Size,
                                  CreatedAt, referenced}),
                    ok;
                _ -> {error, invalid_avatar_reference}
            end;
        nomatch -> {error, invalid_avatar_reference}
    end;
validate_avatar_reference(_, _) ->
    {error, invalid_avatar_reference}.

profile_fields([], _IncludePhone) ->
    #{avatar_url => <<>>, gender => <<>>, region => <<>>,
      phone => <<>>, signature => <<>>};
profile_fields([{user_profiles, _Id, Avatar, Gender, Region, Phone, Signature, _At}],
               true) ->
    #{avatar_url => Avatar, gender => Gender, region => Region,
      phone => Phone, signature => Signature};
profile_fields([{user_profiles, _Id, Avatar, Gender, Region, _Phone, Signature, _At}],
               false) ->
    #{avatar_url => Avatar, gender => Gender, region => Region,
      signature => Signature}.

get_friends(UserId) ->
    case mnesia:transaction(fun() ->
        FriendIds = [
            FriendId
            || {friends, _Id, _UserId, FriendId, _At}
               <- mnesia:index_read(friends, UserId, 3)
        ],
        [begin
            case mnesia:read(users, FriendId, read) of
                [{users, Id, _Username, _Hash, Nickname}] ->
                    maps:merge(#{user_id => Id, nickname => Nickname},
                        profile_fields(mnesia:read(user_profiles, Id, read), false));
                [] ->
                    #{user_id => FriendId, nickname => FriendId}
            end
        end || FriendId <- lists:usort(FriendIds)]
    end) of
        {atomic, Result} -> Result;
        {aborted, _} -> []
    end.

add_friend(UserId, FriendId)
        when is_binary(UserId), is_binary(FriendId), UserId =/= FriendId ->
    Now = erlang:system_time(millisecond),
    case mnesia:transaction(fun() ->
        case {
            mnesia:read(users, UserId, read),
            mnesia:read(users, FriendId, read)
        } of
            {[_], [_]} ->
                mnesia:write({friends, {UserId, FriendId}, UserId, FriendId, Now}),
                mnesia:write({friends, {FriendId, UserId}, FriendId, UserId, Now}),
                ok;
            {[], _} -> {error, user_not_found};
            {_, []} -> {error, friend_not_found}
        end
    end) of
        {atomic, Result} -> Result;
        {aborted, Reason} -> {error, Reason}
    end;
add_friend(_, _) ->
    {error, invalid_user_id}.

%% Send a friend request. The recipient must explicitly accept it.
request_friend(FromId, ToId)
        when is_binary(FromId), is_binary(ToId), FromId =/= ToId ->
    Now = erlang:system_time(millisecond),
    case mnesia:transaction(fun() ->
        case {mnesia:read(users, FromId, read), mnesia:read(users, ToId, read)} of
            {[], _} -> {error, user_not_found};
            {_, []} -> {error, friend_not_found};
            {[_], [_]} ->
                case mnesia:read(friends, {FromId, ToId}, read) of
                    [_ | _] -> {error, already_friends};
                    [] ->
                        case mnesia:read(friend_requests, {ToId, FromId}, write) of
                            [_ | _] -> {error, incoming_request_exists};
                            [] ->
                                case mnesia:read(friend_requests, {FromId, ToId}, write) of
                                    [_ | _] -> {error, request_exists};
                                    [] ->
                                        mnesia:write({friend_requests, {FromId, ToId},
                                                      FromId, ToId, Now}),
                                        ok
                                end
                        end
                end
        end
    end) of
        {atomic, Result} -> Result;
        {aborted, Reason} -> {error, Reason}
    end;
request_friend(_, _) ->
    {error, invalid_user_id}.

accept_friend_request(UserId, FromId)
        when is_binary(UserId), is_binary(FromId), UserId =/= FromId ->
    Now = erlang:system_time(millisecond),
    case mnesia:transaction(fun() ->
        case mnesia:read(friend_requests, {FromId, UserId}, write) of
            [_] ->
                mnesia:write({friends, {UserId, FromId}, UserId, FromId, Now}),
                mnesia:write({friends, {FromId, UserId}, FromId, UserId, Now}),
                mnesia:delete({friend_requests, {FromId, UserId}}),
                ok;
            [] -> {error, request_not_found}
        end
    end) of
        {atomic, Result} -> Result;
        {aborted, Reason} -> {error, Reason}
    end;
accept_friend_request(_, _) ->
    {error, invalid_user_id}.

reject_friend_request(UserId, FromId)
        when is_binary(UserId), is_binary(FromId), UserId =/= FromId ->
    case mnesia:transaction(fun() ->
        case mnesia:read(friend_requests, {FromId, UserId}, write) of
            [_] ->
                mnesia:delete({friend_requests, {FromId, UserId}}),
                ok;
            [] -> {error, request_not_found}
        end
    end) of
        {atomic, Result} -> Result;
        {aborted, Reason} -> {error, Reason}
    end;
reject_friend_request(_, _) ->
    {error, invalid_user_id}.

pending_friend_requests(UserId) when is_binary(UserId) ->
    case mnesia:transaction(fun() ->
        Requesters = [
            {FromId, CreatedAt}
            || {friend_requests, _Id, FromId, _ToId, CreatedAt}
               <- mnesia:index_read(friend_requests, UserId, 4)
        ],
        [
            begin
                Nickname = case mnesia:read(users, FromId, read) of
                    [{users, _Id, _Username, _Hash, Name}] -> Name;
                    [] -> FromId
                end,
                #{user_id => FromId, nickname => Nickname, created_at => CreatedAt}
            end
            || {FromId, CreatedAt} <- lists:sort(Requesters)
        ]
    end) of
        {atomic, Result} -> Result;
        {aborted, _Reason} -> []
    end;
pending_friend_requests(_) ->
    [].

remove_friend(UserId, FriendId)
        when is_binary(UserId), is_binary(FriendId), UserId =/= FriendId ->
    case mnesia:transaction(fun() ->
        mnesia:delete({friends, {UserId, FriendId}}),
        mnesia:delete({friends, {FriendId, UserId}}),
        ok
    end) of
        {atomic, ok} -> ok;
        {aborted, Reason} -> {error, Reason}
    end;
remove_friend(_, _) ->
    {error, invalid_user_id}.

%% ============================================================
%% Private groups: owner/admin/member authorization
%% ============================================================

create_group(OwnerId, Name)
        when is_binary(OwnerId), is_binary(Name),
             byte_size(Name) > 0, byte_size(Name) =< 120 ->
    GroupId = <<"grp_", (hex(crypto:strong_rand_bytes(16)))/binary>>,
    Now = erlang:system_time(millisecond),
    case mnesia:transaction(fun() ->
        case mnesia:read(users, OwnerId, read) of
            [] -> {error, user_not_found};
            [_] ->
                mnesia:write({groups, GroupId, Name, OwnerId, Now}),
                mnesia:write({group_members, {GroupId, OwnerId},
                              GroupId, OwnerId, owner, Now}),
                {ok, GroupId}
        end
    end) of
        {atomic, Result} -> Result;
        {aborted, Reason} -> {error, Reason}
    end;
create_group(_, _) ->
    {error, invalid_group_name}.

list_groups(UserId) when is_binary(UserId) ->
    case mnesia:transaction(fun() ->
        GroupIds = [
            GroupId
            || {group_members, _Id, GroupId, _MemberId, _Role, _At}
               <- mnesia:index_read(group_members, UserId, 4)
        ],
        [begin
            case mnesia:read(groups, GroupId, read) of
                [{groups, Id, Name, OwnerId, CreatedAt}] ->
                    #{group_id => Id, name => Name, owner_id => OwnerId,
                      created_at => CreatedAt};
                [] -> undefined
            end
        end || GroupId <- lists:usort(GroupIds)]
    end) of
        {atomic, Rows} -> [R || R <- Rows, R =/= undefined];
        {aborted, _} -> []
    end;
list_groups(_) -> [].

invite_group_member(ActorId, GroupId, TargetId)
        when is_binary(ActorId), is_binary(GroupId), is_binary(TargetId),
             ActorId =/= TargetId ->
    Now = erlang:system_time(millisecond),
    case mnesia:transaction(fun() ->
        case {mnesia:read(groups, GroupId, read),
              mnesia:read(users, TargetId, read),
              mnesia:read(group_members, {GroupId, ActorId}, read),
              mnesia:read(group_members, {GroupId, TargetId}, read)} of
            {[], _, _, _} -> {error, group_not_found};
            {_, [], _, _} -> {error, user_not_found};
            {_, _, [], _} -> {error, not_group_member};
            {_, _, [_], [_]} -> {error, already_member};
            {_, _, [_], []} ->
                case mnesia:read(friends, {ActorId, TargetId}, read) of
                    [] -> {error, not_friend};
                    [_] ->
                        mnesia:write({group_members, {GroupId, TargetId},
                                      GroupId, TargetId, member, Now}),
                        ok
                end
        end
    end) of
        {atomic, Result} -> Result;
        {aborted, Reason} -> {error, Reason}
    end;
invite_group_member(_, _, _) -> {error, invalid_arguments}.

pending_group_invites(UserId) when is_binary(UserId) ->
    case mnesia:transaction(fun() ->
        [
            begin
                Name = case mnesia:read(groups, GroupId, read) of
                    [{groups, _, GroupName, _, _}] -> GroupName;
                    [] -> <<>>
                end,
                #{group_id => GroupId, name => Name, from_id => FromId,
                  created_at => CreatedAt}
            end
            || {group_invites, _Id, GroupId, FromId, _ToId, CreatedAt}
               <- mnesia:index_read(group_invites, UserId, 5)
        ]
    end) of
        {atomic, Rows} -> lists:reverse(Rows);
        {aborted, _} -> []
    end;
pending_group_invites(_) -> [].

accept_group_invite(UserId, GroupId)
        when is_binary(UserId), is_binary(GroupId) ->
    Now = erlang:system_time(millisecond),
    case mnesia:transaction(fun() ->
        case {mnesia:read(group_invites, {GroupId, UserId}, write),
              mnesia:read(groups, GroupId, read)} of
            {[_], [{groups, GroupId, _Name, _Owner, _Created}]} ->
                mnesia:write({group_members, {GroupId, UserId},
                              GroupId, UserId, member, Now}),
                mnesia:delete({group_invites, {GroupId, UserId}}),
                ok;
            _ -> {error, invite_not_found}
        end
    end) of
        {atomic, Result} -> Result;
        {aborted, Reason} -> {error, Reason}
    end;
accept_group_invite(_, _) -> {error, invalid_arguments}.

group_members(GroupId, ActorId)
        when is_binary(GroupId), is_binary(ActorId) ->
    case mnesia:transaction(fun() ->
        case mnesia:read(group_members, {GroupId, ActorId}, read) of
            [] -> {error, permission_denied};
            [_] ->
                {ok, mnesia:foldl(
                    fun({group_members, _Id, Gid, UserId, Role, JoinedAt}, Acc)
                            when Gid =:= GroupId ->
                        Nickname = case mnesia:read(users, UserId, read) of
                            [{users, _, _, _, N}] -> N;
                            [] -> UserId
                        end,
                        [#{user_id => UserId, nickname => Nickname,
                           role => Role, joined_at => JoinedAt} | Acc];
                       (_, Acc) -> Acc
                    end, [], group_members)}
        end
    end) of
        {atomic, {ok, Rows}} -> {ok, lists:reverse(Rows)};
        {atomic, Error} -> Error;
        {aborted, Reason} -> {error, Reason}
    end;
group_members(_, _) -> {error, invalid_arguments}.

is_group_member(UserId, GroupId)
        when is_binary(UserId), is_binary(GroupId) ->
    case mnesia:transaction(fun() ->
        mnesia:read(group_members, {GroupId, UserId}, read) =/= []
    end) of
        {atomic, Result} -> Result;
        _ -> false
    end;
is_group_member(_, _) -> false.

delete_group_deliveries(UserId, GroupId) ->
    Rows = mnesia:index_read(group_message_deliveries, UserId, 3),
    lists:foreach(
        fun(Row = {group_message_deliveries, _Key, RowUserId, _Device, _MessageId,
                   <<"private_group">>, RowGroupId, _Created})
                when RowUserId =:= UserId, RowGroupId =:= GroupId ->
                delete_group_delivery(Row);
           (_) -> ok
        end, Rows),
    ok.

leave_group(UserId, GroupId)
        when is_binary(UserId), is_binary(GroupId) ->
    case mnesia:transaction(fun() ->
        case mnesia:read(group_members, {GroupId, UserId}, write) of
            [{group_members, _, _, _, owner, _}] ->
                Count = mnesia:foldl(
                    fun({group_members, _, Gid, _, _, _}, N)
                            when Gid =:= GroupId -> N + 1;
                       (_, N) -> N
                    end, 0, group_members),
                case Count of
                    1 ->
                        mnesia:delete({groups, GroupId}),
                                mnesia:delete({group_members, {GroupId, UserId}}),
                        ok;
                    _ -> {error, owner_must_transfer_ownership}
                end;
            [_] ->
                delete_group_deliveries(UserId, GroupId),
                mnesia:delete({group_members, {GroupId, UserId}}),
                ok;
            [] -> {error, not_group_member}
        end
    end) of
        {atomic, Result} -> Result;
        {aborted, Reason} -> {error, Reason}
    end;
leave_group(_, _) -> {error, invalid_arguments}.

remove_group_member(ActorId, GroupId, TargetId)
        when is_binary(ActorId), is_binary(GroupId), is_binary(TargetId) ->
    case mnesia:transaction(fun() ->
        case {mnesia:read(group_members, {GroupId, ActorId}, read),
              mnesia:read(group_members, {GroupId, TargetId}, write)} of
            {[], _} -> {error, not_group_member};
            {_, []} -> {error, target_not_member};
            {[{group_members, _, _, _, owner, _}], [{group_members, _, _, _, owner, _}]} ->
                {error, cannot_remove_owner};
            {[{group_members, _, _, _, owner, _}], _} ->
                delete_group_deliveries(TargetId, GroupId),
                mnesia:delete({group_members, {GroupId, TargetId}}), ok;
            {[{group_members, _, _, _, admin, _}],
             [{group_members, _, _, _, member, _}]} ->
                delete_group_deliveries(TargetId, GroupId),
                mnesia:delete({group_members, {GroupId, TargetId}}), ok;
            _ -> {error, permission_denied}
        end
    end) of
        {atomic, Result} -> Result;
        {aborted, Reason} -> {error, Reason}
    end;
remove_group_member(_, _, _) -> {error, invalid_arguments}.

transfer_group_ownership(OwnerId, GroupId, TargetId)
        when is_binary(OwnerId), is_binary(GroupId), is_binary(TargetId),
             OwnerId =/= TargetId ->
    case mnesia:transaction(fun() ->
        case {mnesia:read(group_members, {GroupId, OwnerId}, write),
              mnesia:read(group_members, {GroupId, TargetId}, write)} of
            {[{group_members, _, _, _, owner, OwnerJoinedAt}],
             [{group_members, _, _, _, TargetRole, TargetJoinedAt}]} ->
                mnesia:write({group_members, {GroupId, OwnerId},
                              GroupId, OwnerId, admin, OwnerJoinedAt}),
                mnesia:write({group_members, {GroupId, TargetId},
                              GroupId, TargetId, owner, TargetJoinedAt}),
                case mnesia:read(groups, GroupId, write) of
                    [{groups, GroupId, Name, _OldOwner, CreatedAt}] ->
                        mnesia:write({groups, GroupId, Name, TargetId, CreatedAt});
                    [] -> mnesia:abort(group_not_found)
                end,
                {ok, TargetRole};
            {[], _} -> {error, permission_denied};
            {_, []} -> {error, target_not_member};
            _ -> {error, permission_denied}
        end
    end) of
        {atomic, {ok, _}} -> ok;
        {atomic, Error} -> Error;
        {aborted, Reason} -> {error, Reason}
    end;
transfer_group_ownership(_, _, _) -> {error, invalid_arguments}.

set_group_role(ActorId, GroupId, TargetId, Role)
        when is_binary(ActorId), is_binary(GroupId), is_binary(TargetId),
             (Role =:= admin orelse Role =:= member) ->
    case mnesia:transaction(fun() ->
        case {mnesia:read(group_members, {GroupId, ActorId}, read),
              mnesia:read(group_members, {GroupId, TargetId}, write)} of
            {[{group_members, _, _, _, owner, _}],
             [{group_members, _, _, _, ExistingRole, JoinedAt}]}
                    when ExistingRole =/= owner ->
                mnesia:write({group_members, {GroupId, TargetId},
                              GroupId, TargetId, Role, JoinedAt}),
                ok;
            {[], _} -> {error, not_group_member};
            {_, []} -> {error, target_not_member};
            _ -> {error, permission_denied}
        end
    end) of
        {atomic, Result} -> Result;
        {aborted, Reason} -> {error, Reason}
    end;
set_group_role(_, _, _, _) -> {error, invalid_role}.

hex(Bin) ->
    << <<(hex_digit(N bsr 4)), (hex_digit(N band 15))>> || <<N>> <= Bin >>.
hex_digit(N) when N < 10 -> $0 + N;
hex_digit(N) -> $a + N - 10.

%% Attachment authorization now starts from an indexed filename lookup;
%% it no longer folds the complete messages table for every file request.
can_access_attachment(UserId, FileName)
        when is_binary(UserId), is_binary(FileName) ->
    case valid_attachment_filename(FileName) of
        false ->
            false;
        true ->
            case mnesia:transaction(fun() ->
                can_access_attachment_tx(UserId, FileName)
            end) of
                {atomic, Allowed} -> Allowed;
                {aborted, _Reason} -> false
            end
    end;
can_access_attachment(_, _) ->
    false.

can_access_attachment_tx(UserId, FileName) ->
    References = mnesia:index_read(message_attachments, FileName, 3),
    lists:any(
        fun({message_attachments, _Key, _Name, MessageId}) ->
            case mnesia:read(messages, MessageId, read) of
                [{messages, MessageId, FromId, ToId, Content, _Ts}] ->
                    extract_attachment_filename(Content) =:= {ok, FileName}
                        andalso attachment_access_allowed(UserId, FromId, ToId);
                [] ->
                    false
            end
        end, References).

%% Reserve per-user upload capacity transactionally before writing each chunk.
%% The reservation table also tracks active uploads across concurrent requests.
begin_upload(UserId, FileName)
        when is_binary(UserId), is_binary(FileName) ->
    MaxConcurrent = positive_upload_config(upload_user_max_concurrent, 3),
    case mnesia:transaction(fun() ->
        case mnesia:read(upload_reservations, FileName, write) of
            [] ->
                Usage = read_upload_usage(UserId, write),
                {Used, Reserved, Active} = Usage,
                case Active >= MaxConcurrent of
                    true -> {error, too_many_uploads};
                    false ->
                        Now = erlang:system_time(millisecond),
                        mnesia:write({upload_reservations, FileName, UserId, 0, Now, active}),
                        write_upload_usage(UserId, Used, Reserved, Active + 1),
                        ok
                end;
            [_] ->
                {error, reservation_exists}
        end
    end) of
        {atomic, Result} -> Result;
        {aborted, Reason} -> {error, Reason}
    end;
begin_upload(_, _) ->
    {error, invalid_arguments}.

reserve_upload_bytes(UserId, FileName, Bytes)
        when is_binary(UserId), is_binary(FileName),
             is_integer(Bytes), Bytes > 0 ->
    Quota = positive_upload_config(upload_user_quota_bytes, 1073741824),
    case mnesia:transaction(fun() ->
        case mnesia:read(upload_reservations, FileName, write) of
            [{upload_reservations, FileName, UserId, FileReserved, _CreatedAt, active}] ->
                {Used, Reserved, Active} = read_upload_usage(UserId, write),
                {GlobalUsed, GlobalReserved, GlobalActive} =
                    read_upload_usage(global, write),
                UserWithinQuota = Used + Reserved + Bytes =< Quota,
                GlobalQuota = positive_upload_config(
                    global_upload_quota_bytes, 10737418240),
                GlobalWithinQuota =
                    GlobalUsed + GlobalReserved + Bytes =< GlobalQuota,
                case {UserWithinQuota, GlobalWithinQuota} of
                    {true, true} ->
                        mnesia:write({upload_reservations, FileName, UserId,
                                      FileReserved + Bytes,
                                      erlang:system_time(millisecond), active}),
                        write_upload_usage(UserId, Used, Reserved + Bytes, Active),
                        write_upload_usage(global, GlobalUsed,
                                           GlobalReserved + Bytes, GlobalActive),
                        ok;
                    {false, _} ->
                        {error, quota_exceeded};
                    {true, false} ->
                        {error, global_quota_exceeded}
                end;
            [{upload_reservations, FileName, UserId, _FileReserved, _CreatedAt, deleting}] ->
                {error, reservation_not_active};
            _ ->
                {error, reservation_not_found}
        end
    end) of
        {atomic, Result} -> Result;
        {aborted, Reason} -> {error, Reason}
    end;
reserve_upload_bytes(_, _, _) ->
    {error, invalid_arguments}.

release_upload(UserId, FileName)
        when is_binary(UserId), is_binary(FileName) ->
    case mnesia:transaction(fun() ->
        case mnesia:read(upload_reservations, FileName, write) of
            [{upload_reservations, FileName, UserId, FileReserved, _CreatedAt, _Status}] ->
                {Used, Reserved, Active} = read_upload_usage(UserId, write),
                {GlobalUsed, GlobalReserved, GlobalActive} =
                    read_upload_usage(global, write),
                write_upload_usage(UserId, Used,
                    erlang:max(0, Reserved - FileReserved),
                    erlang:max(0, Active - 1)),
                write_upload_usage(global, GlobalUsed,
                    erlang:max(0, GlobalReserved - FileReserved), GlobalActive),
                mnesia:delete({upload_reservations, FileName}),
                ok;
            [] ->
                ok;
            _ ->
                {error, reservation_owner_mismatch}
        end
    end) of
        {atomic, Result} -> Result;
        {aborted, Reason} -> {error, Reason}
    end;
release_upload(_, _) ->
    {error, invalid_arguments}.

commit_upload(UserId, FileName, Size)
        when is_binary(UserId), is_binary(FileName),
             is_integer(Size), Size > 0 ->
    case mnesia:transaction(fun() ->
        case mnesia:read(upload_reservations, FileName, write) of
            [{upload_reservations, FileName, UserId, Size, _CreatedAt, active}] ->
                case mnesia:read(uploaded_files, FileName, write) of
                    [] ->
                        {Used, Reserved, Active} = read_upload_usage(UserId, write),
                        {GlobalUsed, GlobalReserved, GlobalActive} =
                            read_upload_usage(global, write),
                        Now = erlang:system_time(millisecond),
                        write_upload_usage(UserId, Used + Size,
                            erlang:max(0, Reserved - Size),
                            erlang:max(0, Active - 1)),
                        write_upload_usage(global, GlobalUsed + Size,
                            erlang:max(0, GlobalReserved - Size), GlobalActive),
                        mnesia:delete({upload_reservations, FileName}),
                        mnesia:write({uploaded_files, FileName, UserId,
                                      Size, Now, unreferenced}),
                        ok;
                    [_] ->
                        {error, file_already_committed}
                end;
            [{upload_reservations, FileName, UserId, _Reserved, _CreatedAt, _Status}] ->
                {error, reservation_size_mismatch};
            _ ->
                {error, reservation_not_found}
        end
    end) of
        {atomic, Result} -> Result;
        {aborted, Reason} -> {error, Reason}
    end;
commit_upload(_, _, _) ->
    {error, invalid_arguments}.

recover_upload_reservations() ->
    case mnesia:transaction(fun() ->
        mnesia:foldl(
            fun({upload_reservations, FileName, UserId, _Bytes, _CreatedAt, _Status}, Acc) ->
                [{FileName, UserId} | Acc]
            end, [], upload_reservations)
    end) of
        {atomic, Reservations} -> {ok, lists:reverse(Reservations)};
        {aborted, Reason} -> {error, Reason}
    end.

recover_stale_upload_reservations(TTLms)
        when is_integer(TTLms), TTLms >= 0 ->
    Cutoff = erlang:system_time(millisecond) - TTLms,
    case mnesia:transaction(fun() ->
        mnesia:foldl(
            fun({upload_reservations, FileName, UserId, FileReserved, CreatedAt, Status}, Acc)
                    when CreatedAt =< Cutoff,
                         (Status =:= active orelse Status =:= deleting) ->
                    mnesia:write({upload_reservations, FileName, UserId,
                                  FileReserved, CreatedAt, deleting}),
                    [{FileName, UserId} | Acc];
               (_, Acc) ->
                    Acc
            end, [], upload_reservations)
    end) of
        {atomic, Reservations} -> {ok, lists:reverse(Reservations)};
        {aborted, Reason} -> {error, Reason}
    end;
recover_stale_upload_reservations(_) ->
    {error, invalid_arguments}.

claim_expired_uploads(TTLms) when is_integer(TTLms), TTLms >= 0 ->
    Cutoff = erlang:system_time(millisecond) - TTLms,
    case mnesia:transaction(fun() ->
        mnesia:foldl(
            fun({uploaded_files, FileName, OwnerId, Size, CreatedAt, Status}, Acc)
                    when CreatedAt =< Cutoff,
                         (Status =:= unreferenced orelse Status =:= deleting) ->
                    mnesia:write({uploaded_files, FileName, OwnerId, Size,
                                  CreatedAt, deleting}),
                    [{FileName, OwnerId, Size} | Acc];
               (_, Acc) ->
                    Acc
            end, [], uploaded_files)
    end) of
        {atomic, Files} -> {ok, lists:reverse(Files)};
        {aborted, Reason} -> {error, Reason}
    end;
claim_expired_uploads(_) ->
    {error, invalid_arguments}.

finish_upload_cleanup(FileName) when is_binary(FileName) ->
    case mnesia:transaction(fun() ->
        case mnesia:read(uploaded_files, FileName, write) of
            [{uploaded_files, FileName, OwnerId, Size, _CreatedAt, deleting}] ->
                {Used, Reserved, Active} = read_upload_usage(OwnerId, write),
                {GlobalUsed, GlobalReserved, GlobalActive} =
                    read_upload_usage(global, write),
                write_upload_usage(OwnerId, erlang:max(0, Used - Size),
                                   Reserved, Active),
                write_upload_usage(global, erlang:max(0, GlobalUsed - Size),
                                   GlobalReserved, GlobalActive),
                mnesia:delete({uploaded_files, FileName}),
                ok;
            [] -> ok;
            _ -> {error, cleanup_not_claimed}
        end
    end) of
        {atomic, Result} -> Result;
        {aborted, Reason} -> {error, Reason}
    end;
finish_upload_cleanup(_) ->
    {error, invalid_arguments}.

cancel_upload_cleanup(FileName) when is_binary(FileName) ->
    case mnesia:transaction(fun() ->
        case mnesia:read(uploaded_files, FileName, write) of
            [{uploaded_files, FileName, OwnerId, Size, CreatedAt, deleting}] ->
                mnesia:write({uploaded_files, FileName, OwnerId, Size,
                              CreatedAt, unreferenced}),
                ok;
            [] -> ok;
            _ -> {error, cleanup_not_claimed}
        end
    end) of
        {atomic, Result} -> Result;
        {aborted, Reason} -> {error, Reason}
    end;
cancel_upload_cleanup(_) ->
    {error, invalid_arguments}.

read_upload_usage(UserId, Lock) ->
    case mnesia:read(upload_usage, UserId, Lock) of
        [{upload_usage, UserId, Used, Reserved, Active}] ->
            {Used, Reserved, Active};
        [] ->
            {0, 0, 0}
    end.

write_upload_usage(UserId, Used, Reserved, Active) ->
    mnesia:write({upload_usage, UserId, Used, Reserved, Active}).

positive_upload_config(Key, Default) ->
    case application:get_env(imdemo, Key, Default) of
        Value when is_integer(Value), Value > 0 -> Value;
        _ -> Default
    end.

link_uploaded_attachment(UserId, Content) ->
    case extract_attachment_filename(Content) of
        {ok, FileName} ->
            case mnesia:read(uploaded_files, FileName, write) of
                [] ->
                    %% Preserve compatibility with files already present in v1.
                    ok;
                [{uploaded_files, FileName, UserId, Size, CreatedAt, Status}]
                        when Status =:= unreferenced; Status =:= referenced ->
                    mnesia:write({uploaded_files, FileName, UserId, Size,
                                  CreatedAt, referenced}),
                    ok;
                [{uploaded_files, FileName, <<"__legacy__">>, _Size,
                  _CreatedAt, referenced}] ->
                    case can_access_attachment_tx(UserId, FileName) of
                        true -> ok;
                        false -> mnesia:abort(attachment_access_denied)
                    end;
                _ ->
                    mnesia:abort(attachment_not_owned_or_deleting)
            end;
        none ->
            ok
    end.

attachment_access_allowed(_UserId, _FromId, <<"__group__">>) ->
    true;
attachment_access_allowed(UserId, FromId, ToId) when FromId =:= UserId ->
    can_read_message_target(UserId, ToId);
attachment_access_allowed(UserId, FromId, ToId) when ToId =:= UserId ->
    can_read_message_target(UserId, FromId);
attachment_access_allowed(UserId, _FromId, <<"grp_", _/binary>> = GroupId) ->
    mnesia:read(group_members, {GroupId, UserId}, read) =/= [];
attachment_access_allowed(_UserId, _FromId, _ToId) ->
    false.

group_history(UserId, GroupId, Limit) ->
    case group_history_page(UserId, GroupId, Limit, undefined, undefined) of
        {ok, Page} -> {ok, maps:get(messages, Page)};
        Error -> Error
    end.

group_history_page(UserId, GroupId, Limit, BeforeTs, BeforeId)
        when is_binary(UserId), is_binary(GroupId),
             is_integer(Limit), Limit > 0, Limit =< 200 ->
    case mnesia:transaction(fun() ->
        case mnesia:read(group_members, {GroupId, UserId}, read) of
            [] -> {error, permission_denied};
            [_] ->
                Conversation = conversation_key(UserId, GroupId),
                {ok, timeline_page(Conversation, Limit, BeforeTs, BeforeId)}
        end
    end) of
        {atomic, {ok, Page}} -> {ok, Page};
        {atomic, Error} -> Error;
        {aborted, Reason} -> {error, Reason}
    end;
group_history_page(_, _, _, _, _) -> {error, invalid_arguments}.

can_read_message_target(UserId, <<"grp_", _/binary>> = GroupId) ->
    mnesia:read(group_members, {GroupId, UserId}, read) =/= [];
can_read_message_target(UserId, PeerId) ->
    mnesia:read(friends, {UserId, PeerId}, read) =/= [].

are_friends(UserId, FriendId) ->
    case mnesia:transaction(fun() ->
        mnesia:read(friends, {UserId, FriendId}, read) =/= []
    end) of
        {atomic, Result} -> Result;
        _ -> false
    end.

save_message(FromId, ToId, Content)
        when is_binary(FromId), is_binary(ToId), is_binary(Content) ->
    Id = crypto:strong_rand_bytes(16),
    Timestamp = erlang:system_time(millisecond),
    case mnesia:transaction(fun() ->
        link_uploaded_attachment(FromId, Content),
        mnesia:write({messages, Id, FromId, ToId, Content, Timestamp}),
        Conversation = conversation_key(FromId, ToId),
        TimelineKey = {Conversation, Timestamp, Id},
        mnesia:write({message_timeline, TimelineKey, Id}),
        case extract_attachment_filename(Content) of
            {ok, FileName} ->
                mnesia:write({
                    message_attachments, {FileName, Id}, FileName, Id
                });
            none ->
                ok
        end,
        Timestamp
    end) of
        {atomic, SavedAt} -> {ok, SavedAt};
        {aborted, Reason} -> {error, Reason}
    end.


%% Persist public-group messages once in a shared ordered log. Private-group
%% messages retain durable per-device fan-out, with membership checked in the
%% same transaction that stores the message and its delivery rows.
save_group_message(FromId, FromDeviceId, GroupId, Content)
        when is_binary(FromId), is_binary(FromDeviceId),
             is_binary(GroupId), is_binary(Content) ->
    Id = crypto:strong_rand_bytes(16),
    Timestamp = erlang:system_time(millisecond),
    Room = case GroupId of
        <<"__group__">> -> <<"group">>;
        _ -> <<"private_group">>
    end,
    case mnesia:transaction(fun() ->
        RecipientIds = case Room of
            <<"group">> -> [];
            <<"private_group">> ->
                case mnesia:read(group_members, {GroupId, FromId}, read) of
                    [] -> mnesia:abort(not_group_member);
                    [_] ->
                        mnesia:foldl(
                            fun({group_members, _Key, Gid, UserId, _Role, _Joined}, Acc)
                                    when Gid =:= GroupId -> [UserId | Acc];
                               (_, Acc) -> Acc
                            end, [], group_members)
                end
        end,
        link_uploaded_attachment(FromId, Content),
        mnesia:write({messages, Id, FromId, GroupId, Content, Timestamp}),
        mnesia:write({message_timeline,
                      {conversation_key(FromId, GroupId), Timestamp, Id}, Id}),
        case extract_attachment_filename(Content) of
            {ok, FileName} ->
                mnesia:write({message_attachments, {FileName, Id}, FileName, Id});
            none -> ok
        end,
        case Room of
            <<"group">> ->
                Seq = next_public_group_sequence(),
                mnesia:write({public_group_messages, Seq, Id, FromId, Content, Timestamp}),
                %% The sending device must not receive its own public message.
                ensure_public_group_device(FromId, FromDeviceId),
                acknowledge_public_group_sequence(FromId, FromDeviceId, Seq),
                {Timestamp, Seq};
            <<"private_group">> ->
                lists:foreach(
                    fun(RecipientId) ->
                        DeviceRows = mnesia:index_read(user_devices, RecipientId, 3),
                        DeviceIds = case DeviceRows of
                            [] -> [<<"legacy_device">>];
                            _ -> [Device || {user_devices, _Key, _User, Device, _Created, _Seen}
                                              <- DeviceRows]
                        end,
                        lists:foreach(
                            fun(DeviceId) ->
                                case RecipientId =:= FromId andalso DeviceId =:= FromDeviceId of
                                    true -> ok;
                                    false ->
                                        Key = {RecipientId, DeviceId, Id},
                                        DeliveryRow = {group_message_deliveries, Key,
                                                       RecipientId, DeviceId, Id, Room,
                                                       GroupId, Timestamp},
                                        mnesia:write(DeliveryRow),
                                        write_group_delivery_timeline(DeliveryRow)
                                end
                            end, DeviceIds)
                    end, lists:usort(RecipientIds)),
                {Timestamp, undefined}
        end
    end) of
        {atomic, {SavedAt, Seq}} ->
            case Seq of
                undefined -> {ok, SavedAt, base64:encode(Id)};
                _ -> {ok, SavedAt, base64:encode(Id), Seq}
            end;
        {aborted, Reason} -> {error, Reason}
    end;
save_group_message(_, _, _, _) ->
    {error, invalid_arguments}.

next_public_group_sequence() ->
    Seq = case mnesia:read(schema_migrations, public_group_sequence, write) of
        [{schema_migrations, public_group_sequence, Current}] -> Current + 1;
        [] -> 1
    end,
    mnesia:write({schema_migrations, public_group_sequence, Seq}),
    Seq.

current_public_group_sequence() ->
    case mnesia:read(schema_migrations, public_group_sequence, read) of
        [{schema_migrations, public_group_sequence, Current}] -> Current;
        [] -> 0
    end.

ensure_public_group_cutover() ->
    case mnesia:transaction(fun() ->
        case mnesia:read(schema_migrations, public_group_cutover_seq, write) of
            [] ->
                mnesia:write({schema_migrations, public_group_cutover_seq,
                              current_public_group_sequence()});
            [_] -> ok
        end
    end) of
        {atomic, ok} -> ok;
        {aborted, Reason} -> erlang:error({public_group_cutover_failed, Reason})
    end.

public_group_cutover_sequence() ->
    case mnesia:read(schema_migrations, public_group_cutover_seq, read) of
        [{schema_migrations, public_group_cutover_seq, Seq}] -> Seq;
        [] -> current_public_group_sequence()
    end.

ensure_public_group_device(UserId, DeviceId) ->
    ensure_public_group_device(UserId, DeviceId, public_group_cutover_sequence()).

ensure_public_group_device(UserId, DeviceId, InitialSeq) ->
    Key = {UserId, DeviceId},
    case mnesia:read(public_group_devices, Key, write) of
        [] ->
            mnesia:write({public_group_devices, Key, UserId, DeviceId,
                          InitialSeq});
        [_] -> ok
    end.

register_public_group_device(UserId, DeviceId, ExistingDevices, DeviceAlreadyKnown) ->
    Key = {UserId, DeviceId},
    case mnesia:read(public_group_devices, Key, write) of
        [_] -> ok;
        [] when DeviceId =/= <<"legacy_device">>, ExistingDevices =:= [] ->
            LegacyKey = {UserId, <<"legacy_device">>},
            case mnesia:read(public_group_devices, LegacyKey, write) of
                [{public_group_devices, LegacyKey, UserId, <<"legacy_device">>,
                  LegacyAcked}] ->
                    mnesia:write({public_group_devices, Key, UserId, DeviceId,
                                  LegacyAcked}),
                    mnesia:delete({public_group_devices, LegacyKey}),
                    LegacyGaps = [
                        Row || Row = {public_group_ack_gaps, _GapKey, GapUserId,
                                      <<"legacy_device">>, _GapSeq}
                               <- mnesia:index_read(public_group_ack_gaps, UserId, 3),
                               GapUserId =:= UserId
                    ],
                    lists:foreach(
                        fun({public_group_ack_gaps, _GapKey, GapUserId,
                             <<"legacy_device">>, GapSeq})
                                when GapUserId =:= UserId ->
                            mnesia:write({public_group_ack_gaps,
                                          {UserId, DeviceId, GapSeq},
                                          UserId, DeviceId, GapSeq}),
                            mnesia:delete({public_group_ack_gaps,
                                           {UserId, <<"legacy_device">>, GapSeq}})
                        end, LegacyGaps);
                [] ->
                    ensure_public_group_device(
                        UserId, DeviceId, public_group_cutover_sequence())
            end;
        [] when DeviceAlreadyKnown ->
            ensure_public_group_device(
                UserId, DeviceId, public_group_cutover_sequence());
        [] when ExistingDevices =:= [] ->
            ensure_public_group_device(
                UserId, DeviceId, public_group_cutover_sequence());
        [] ->
            ensure_public_group_device(
                UserId, DeviceId, current_public_group_sequence())
    end.

acknowledge_public_group_sequence(UserId, DeviceId, Seq) ->
    Key = {UserId, DeviceId},
    [{public_group_devices, Key, UserId, DeviceId, Acked}] =
        mnesia:read(public_group_devices, Key, write),
    case Seq =< Acked of
        true -> ok;
        false when Seq =:= Acked + 1 ->
            NewAcked = advance_public_ack(UserId, DeviceId, Seq),
            mnesia:write({public_group_devices, Key, UserId, DeviceId, NewAcked});
        false ->
            GapKey = {UserId, DeviceId, Seq},
            mnesia:write({public_group_ack_gaps, GapKey, UserId, DeviceId, Seq})
    end.

advance_public_ack(UserId, DeviceId, Acked) ->
    Next = Acked + 1,
    GapKey = {UserId, DeviceId, Next},
    case mnesia:read(public_group_ack_gaps, GapKey, write) of
        [{public_group_ack_gaps, GapKey, UserId, DeviceId, Next}] ->
            mnesia:delete({public_group_ack_gaps, GapKey}),
            advance_public_ack(UserId, DeviceId, Next);
        [] -> Acked
    end.

pending_public_group_deliveries(UserId, DeviceId, Limit, AfterSeq)
        when is_binary(UserId), is_binary(DeviceId),
             is_integer(Limit), Limit > 0, Limit =< 500,
             (AfterSeq =:= undefined orelse
              (is_integer(AfterSeq) andalso AfterSeq >= 0)) ->
    case mnesia:transaction(fun() ->
        ensure_public_group_device(UserId, DeviceId),
        [{public_group_devices, _Key, UserId, DeviceId, Acked}] =
            mnesia:read(public_group_devices, {UserId, DeviceId}, read),
        StartSeq = case AfterSeq of undefined -> Acked; Value -> max(Acked, Value) end,
        collect_public_group_messages(UserId, DeviceId, StartSeq, Limit, [])
    end) of
        {atomic, Messages} -> {ok, Messages};
        {aborted, Reason} -> {error, Reason}
    end;
pending_public_group_deliveries(_, _, _, _) ->
    {error, invalid_arguments}.

collect_public_group_messages(_UserId, _DeviceId, _Seq, 0, Acc) ->
    lists:reverse(Acc);
collect_public_group_messages(UserId, DeviceId, Seq, Remaining, Acc) ->
    case mnesia:next(public_group_messages, Seq) of
        '$end_of_table' -> lists:reverse(Acc);
        NextSeq when is_integer(NextSeq) ->
            case mnesia:read(public_group_messages, NextSeq, read) of
                [{public_group_messages, NextSeq, MessageId, FromId, Content, Timestamp}] ->
                    GapKey = {UserId, DeviceId, NextSeq},
                    case mnesia:read(public_group_ack_gaps, GapKey, read) of
                        [_] ->
                            collect_public_group_messages(
                                UserId, DeviceId, NextSeq, Remaining, Acc);
                        [] ->
                            Message = #{
                                message_id => base64:encode(MessageId),
                                from_id => FromId,
                                to_id => <<"__group__">>,
                                message => Content,
                                timestamp => Timestamp,
                                room => <<"group">>,
                                group_id => <<"__group__">>,
                                delivery_seq => NextSeq
                            },
                            collect_public_group_messages(
                                UserId, DeviceId, NextSeq, Remaining - 1,
                                [Message | Acc])
                    end;
                [] ->
                    collect_public_group_messages(
                        UserId, DeviceId, NextSeq, Remaining, Acc)
            end
    end.

ack_public_group_delivery(UserId, DeviceId, Seq, MessageId)
        when is_binary(UserId), is_binary(DeviceId),
             is_integer(Seq), Seq > 0,
             is_binary(MessageId), byte_size(MessageId) =:= 16 ->
    case mnesia:transaction(fun() ->
        case mnesia:read(public_group_messages, Seq, read) of
            [{public_group_messages, Seq, MessageId, _FromId, _Content, _Timestamp}] ->
                ensure_public_group_device(UserId, DeviceId),
                acknowledge_public_group_sequence(UserId, DeviceId, Seq),
                ok;
            _ -> mnesia:abort(invalid_public_group_ack)
        end
    end) of
        {atomic, ok} -> ok;
        {aborted, Reason} -> {error, Reason}
    end;
ack_public_group_delivery(_, _, _, _) ->
    {error, invalid_arguments}.

%% Compatibility for clients that ACK public messages without delivery_seq.
%% The message ID is indexed and resolves to the same per-device sequence.
ack_public_group_delivery_by_id(UserId, DeviceId, MessageId)
        when is_binary(UserId), is_binary(DeviceId),
             is_binary(MessageId), byte_size(MessageId) =:= 16 ->
    case mnesia:transaction(fun() ->
        case mnesia:index_read(public_group_messages, MessageId, 3) of
            [{public_group_messages, Seq, MessageId, _FromId, _Content, _Timestamp}] ->
                ensure_public_group_device(UserId, DeviceId),
                acknowledge_public_group_sequence(UserId, DeviceId, Seq),
                ok;
            [] -> not_found
        end
    end) of
        {atomic, Result} when Result =:= ok -> ok;
        {atomic, not_found} -> {error, not_found};
        {aborted, Reason} -> {error, Reason}
    end;
ack_public_group_delivery_by_id(_, _, _) ->
    {error, invalid_arguments}.

pending_group_deliveries(UserId, DeviceId, Limit, AfterTs, AfterId)
        when is_binary(UserId), is_binary(DeviceId),
             is_integer(Limit), Limit > 0, Limit =< 500,
             ((AfterTs =:= undefined andalso AfterId =:= undefined) orelse
              (is_integer(AfterTs) andalso is_binary(AfterId) andalso
               byte_size(AfterId) =:= 16)) ->
    case mnesia:transaction(fun() ->
        StartKey = case {AfterTs, AfterId} of
            {undefined, undefined} -> {UserId, DeviceId, -1, <<>>};
            {Ts, Id} -> {UserId, DeviceId, Ts, Id}
        end,
        Selected = collect_group_deliveries(UserId, DeviceId, StartKey, Limit, []),
        [begin
            [{messages, MessageId, FromId, ToId, Content, Timestamp}] =
                mnesia:read(messages, MessageId, read),
            #{message_id => base64:encode(MessageId), from_id => FromId,
              to_id => ToId, message => Content, timestamp => Timestamp,
              room => Room, group_id => ConversationId}
         end || {group_message_deliveries, _Key, _User, _Device, MessageId,
                  Room, ConversationId, _Created} <- Selected]
    end) of
        {atomic, Messages} -> {ok, Messages};
        {aborted, Reason} -> {error, Reason}
    end;
pending_group_deliveries(_, _, _, _, _) ->
    {error, invalid_arguments}.

%% Walk only one user's one device's ordered key range. A cursor need not
%% still exist: ACK may have deleted it between two pagination requests.
collect_group_deliveries(_UserId, _DeviceId, _Cursor, 0, Acc) ->
    lists:reverse(Acc);
collect_group_deliveries(UserId, DeviceId, Cursor, Remaining, Acc) ->
    case mnesia:next(group_delivery_timeline, Cursor) of
        '$end_of_table' ->
            lists:reverse(Acc);
        {UserId, DeviceId, CreatedAt, MessageId} = TimelineKey ->
            case mnesia:read(group_delivery_timeline, TimelineKey, read) of
                [{group_delivery_timeline, TimelineKey, DeliveryKey}] ->
                    case mnesia:read(group_message_deliveries, DeliveryKey, write) of
                        [Row = {group_message_deliveries, DeliveryKey, UserId,
                                DeviceId, MessageId, <<"private_group">>, GroupId,
                                CreatedAt}] ->
                            case mnesia:read(group_members, {GroupId, UserId}, read) of
                                [] ->
                                    delete_group_delivery(Row),
                                    collect_group_deliveries(
                                        UserId, DeviceId, TimelineKey, Remaining, Acc);
                                [_] ->
                                    collect_group_deliveries(
                                        UserId, DeviceId, TimelineKey, Remaining - 1,
                                        [Row | Acc])
                            end;
                        [Row] ->
                            collect_group_deliveries(
                                UserId, DeviceId, TimelineKey, Remaining - 1,
                                [Row | Acc]);
                        [] ->
                            mnesia:delete({group_delivery_timeline, TimelineKey}),
                            collect_group_deliveries(
                                UserId, DeviceId, TimelineKey, Remaining, Acc)
                    end;
                [] ->
                    collect_group_deliveries(
                        UserId, DeviceId, TimelineKey, Remaining, Acc)
            end;
        _OtherUserOrDevice ->
            lists:reverse(Acc)
    end.

ack_group_delivery(UserId, DeviceId, MessageId)
        when is_binary(UserId), is_binary(DeviceId),
             is_binary(MessageId), byte_size(MessageId) =:= 16 ->
    case mnesia:transaction(fun() ->
        Key = {UserId, DeviceId, MessageId},
        case mnesia:read(group_message_deliveries, Key, write) of
            [] -> already_acknowledged;
            [Row] -> delete_group_delivery(Row), acknowledged
        end
    end) of
        {atomic, _} -> ok;
        {aborted, Reason} -> {error, Reason}
    end;
ack_group_delivery(_, _, _) ->
    {error, invalid_arguments}.

%% Persist a direct message and its recipient's pending-delivery record
%% atomically. The delivery row survives disconnects and server restarts.
save_direct_message(FromId, ToId, Content)
        when is_binary(FromId), is_binary(ToId), is_binary(Content) ->
    Id = crypto:strong_rand_bytes(16),
    Timestamp = erlang:system_time(millisecond),
    case mnesia:transaction(fun() ->
        case mnesia:read(friends, {FromId, ToId}, read) of
            [] ->
                mnesia:abort(not_friends);
            [_] ->
                link_uploaded_attachment(FromId, Content),
                mnesia:write({messages, Id, FromId, ToId, Content, Timestamp}),
                Conversation = conversation_key(FromId, ToId),
                mnesia:write({message_timeline, {Conversation, Timestamp, Id}, Id}),
                case extract_attachment_filename(Content) of
                    {ok, FileName} ->
                        mnesia:write({message_attachments, {FileName, Id}, FileName, Id});
                    none -> ok
                end,
                DeviceRows = mnesia:index_read(user_devices, ToId, 3),
                DeviceIds = case DeviceRows of
                    [] -> [<<"legacy_device">>];
                    _ -> [Device || {user_devices, _Key, _User, Device, _Created, _Seen}
                                      <- DeviceRows]
                end,
                case DeviceRows of
                    [] ->
                        %% Keep the account-level compatibility row for older callers.
                        mnesia:write({message_deliveries, {ToId, Id}, ToId, Id, Timestamp});
                    _ -> ok
                end,
                lists:foreach(
                    fun(DeviceId) ->
                        mnesia:write({message_deliveries_v2,
                                      {ToId, DeviceId, Id}, ToId, DeviceId, Id, Timestamp})
                    end, DeviceIds),
                Timestamp
        end
    end) of
        {atomic, SavedAt} -> {ok, SavedAt, base64:encode(Id)};
        {aborted, Reason} -> {error, Reason}
    end;
save_direct_message(_, _, _) ->
    {error, invalid_arguments}.

%% Register a stable client device. Device IDs are scoped to the authenticated user.
register_device(UserId, DeviceId)
        when is_binary(UserId), is_binary(DeviceId),
             byte_size(DeviceId) >= 8, byte_size(DeviceId) =< 128 ->
    Now = erlang:system_time(millisecond),
    case mnesia:transaction(fun() ->
        Key = {UserId, DeviceId},
        ExistingDevices = mnesia:index_read(user_devices, UserId, 3),
        DeviceAlreadyKnown = mnesia:read(user_devices, Key, write) =/= [],
        register_public_group_device(
            UserId, DeviceId, ExistingDevices, DeviceAlreadyKnown),
        case mnesia:read(user_devices, Key, write) of
            [{user_devices, Key, UserId, DeviceId, CreatedAt, _}] ->
                mnesia:write({user_devices, Key, UserId, DeviceId, CreatedAt, Now});
            [] ->
                mnesia:write({user_devices, Key, UserId, DeviceId, Now, Now})
        end,
        %% Move any account-level legacy pending rows to the first device
        %% that registers after the per-device schema is introduced.
        LegacyRows = mnesia:index_read(message_deliveries, UserId, 3),
        lists:foreach(
            fun({message_deliveries, {KeyUserId, KeyMessageId}, RowUserId,
                 RowMessageId, CreatedAt})
                    when KeyUserId =:= UserId, RowUserId =:= UserId,
                         KeyMessageId =:= RowMessageId ->
                mnesia:write({message_deliveries_v2,
                              {UserId, DeviceId, RowMessageId},
                              UserId, DeviceId, RowMessageId, CreatedAt}),
                mnesia:delete({message_deliveries, {UserId, RowMessageId}})
            end, LegacyRows),
        LegacyDeviceRows = [
            Row || Row = {message_deliveries_v2, _Key, RowUserId, RowDeviceId,
                          _MessageId, _CreatedAt}
                       <- mnesia:index_read(message_deliveries_v2, UserId, 3),
                   RowUserId =:= UserId,
                   RowDeviceId =:= <<"legacy_device">>,
                   RowDeviceId =/= DeviceId
        ],
        lists:foreach(
            fun({message_deliveries_v2, {KeyUserId, KeyDeviceId, KeyMessageId},
                 RowUserId, RowDeviceId, RowMessageId, CreatedAt})
                    when KeyUserId =:= UserId, RowUserId =:= UserId,
                         KeyDeviceId =:= <<"legacy_device">>,
                         RowDeviceId =:= <<"legacy_device">>,
                         KeyMessageId =:= RowMessageId ->
                mnesia:write({message_deliveries_v2,
                              {UserId, DeviceId, RowMessageId},
                              UserId, DeviceId, RowMessageId, CreatedAt}),
                mnesia:delete({message_deliveries_v2,
                               {UserId, <<"legacy_device">>, RowMessageId}})
            end, LegacyDeviceRows),
        LegacyGroupRows = [
            Row || Row = {group_message_deliveries, _Key, RowUserId, RowDeviceId,
                          _MessageId, _Room, _Conversation, _CreatedAt}
                       <- mnesia:index_read(group_message_deliveries, UserId, 3),
                   RowUserId =:= UserId,
                   RowDeviceId =:= <<"legacy_device">>,
                   RowDeviceId =/= DeviceId
        ],
        lists:foreach(
            fun(Row = {group_message_deliveries,
                       {KeyUserId, KeyDeviceId, KeyMessageId},
                       RowUserId, RowDeviceId, RowMessageId,
                       Room, ConversationId, CreatedAt})
                    when KeyUserId =:= UserId, RowUserId =:= UserId,
                         KeyDeviceId =:= <<"legacy_device">>,
                         RowDeviceId =:= <<"legacy_device">>,
                         KeyMessageId =:= RowMessageId ->
                NewRow = {group_message_deliveries,
                          {UserId, DeviceId, RowMessageId},
                          UserId, DeviceId, RowMessageId, Room, ConversationId, CreatedAt},
                delete_group_delivery(Row),
                mnesia:write(NewRow),
                write_group_delivery_timeline(NewRow)
            end, LegacyGroupRows),
        ok
    end) of
        {atomic, ok} -> ok;
        {aborted, Reason} -> {error, Reason}
    end;
register_device(_, _) ->
    {error, invalid_device_id}.

pending_deliveries(UserId, DeviceId, Limit, AfterTs, AfterId)
        when is_binary(UserId), is_binary(DeviceId),
             is_integer(Limit), Limit > 0, Limit =< 500,
             ((AfterTs =:= undefined andalso AfterId =:= undefined) orelse
              (is_integer(AfterTs) andalso is_binary(AfterId) andalso
               byte_size(AfterId) =:= 16)) ->
    case mnesia:transaction(fun() ->
        Rows = mnesia:index_read(message_deliveries_v2, DeviceId, 4),
        DeviceRows = [Row || Row = {message_deliveries_v2, _Key, User,
                                      Device, _MessageId, _Created} <- Rows,
                             User =:= UserId, Device =:= DeviceId],
        Ordered = lists:sort(
            fun(A, B) ->
                {element(6, A), element(5, A)} =< {element(6, B), element(5, B)}
            end, DeviceRows),
        Eligible = case {AfterTs, AfterId} of
            {undefined, undefined} -> Ordered;
            {Ts, Id} ->
                [Row || Row = {message_deliveries_v2, _Key, _User, _Device,
                               MessageId, Created} <- Ordered,
                        Created > Ts orelse (Created =:= Ts andalso MessageId > Id)]
        end,
        Selected = lists:sublist(Eligible, Limit),
        [begin
            [{messages, MessageId, FromId, ToId, Content, Timestamp}] =
                mnesia:read(messages, MessageId, read),
            #{message_id => base64:encode(MessageId), from_id => FromId,
              to_id => ToId, message => Content, timestamp => Timestamp}
         end || {message_deliveries_v2, _Key, _User, _Device, MessageId, _Created}
                    <- Selected]
    end) of
        {atomic, Messages} -> {ok, Messages};
        {aborted, Reason} -> {error, Reason}
    end;
pending_deliveries(_, _, _, _, _) ->
    {error, invalid_arguments}.

ack_delivery(UserId, DeviceId, MessageId)
        when is_binary(UserId), is_binary(DeviceId),
             is_binary(MessageId), byte_size(MessageId) =:= 16 ->
    case mnesia:transaction(fun() ->
        Key = {UserId, DeviceId, MessageId},
        case DeviceId of
            <<"legacy_device">> ->
                mnesia:delete({message_deliveries, {UserId, MessageId}});
            _ -> ok
        end,
        case mnesia:read(message_deliveries_v2, Key, write) of
            [] -> already_acknowledged;
            [_] -> mnesia:delete({message_deliveries_v2, Key}), acknowledged
        end
    end) of
        {atomic, _} -> ok;
        {aborted, Reason} -> {error, Reason}
    end;
ack_delivery(_, _, _) ->
    {error, invalid_arguments}.

%% Return oldest unacknowledged direct messages for a reconnecting recipient.
pending_deliveries(UserId, Limit) ->
    pending_deliveries(UserId, Limit, undefined, undefined).

pending_deliveries(UserId, Limit, AfterTs, AfterId)
        when is_binary(UserId), is_integer(Limit), Limit > 0, Limit =< 500,
             ((AfterTs =:= undefined andalso AfterId =:= undefined) orelse
              (is_integer(AfterTs) andalso is_binary(AfterId) andalso
               byte_size(AfterId) =:= 16)) ->
    case mnesia:transaction(fun() ->
        Rows = mnesia:index_read(message_deliveries, UserId, 3),
        Ordered = lists:sort(
            fun(A, B) ->
                {element(5, A), element(4, A)} =<
                {element(5, B), element(4, B)}
            end, Rows),
        Eligible = case {AfterTs, AfterId} of
            {undefined, undefined} -> Ordered;
            {Ts, Id} ->
                [Row || Row = {message_deliveries, _Key, _User, MessageId, Created}
                            <- Ordered,
                        Created > Ts orelse
                        (Created =:= Ts andalso MessageId > Id)]
        end,
        Selected = lists:sublist(Eligible, Limit),
        [
            begin
                [{messages, MessageId, FromId, ToId, Content, Timestamp}] =
                    mnesia:read(messages, MessageId, read),
                #{message_id => base64:encode(MessageId), from_id => FromId,
                  to_id => ToId, message => Content, timestamp => Timestamp}
            end
            || {message_deliveries, {_Recipient, MessageId}, _User, MessageId, _Created}
                   <- Selected
        ]
    end) of
        {atomic, Messages} -> {ok, Messages};
        {aborted, Reason} -> {error, Reason}
    end;
pending_deliveries(_, _, _, _) ->
    {error, invalid_arguments}.

%% An ACK can only remove a delivery row belonging to the authenticated user.
ack_delivery(UserId, MessageId)
        when is_binary(UserId), is_binary(MessageId), byte_size(MessageId) =:= 16 ->
    case mnesia:transaction(fun() ->
        Key = {UserId, MessageId},
        mnesia:delete({message_deliveries_v2,
                       {UserId, <<"legacy_device">>, MessageId}}),
        case mnesia:read(message_deliveries, Key, write) of
            [] -> already_acknowledged;
            [_] -> mnesia:delete({message_deliveries, Key}), acknowledged
        end
    end) of
        {atomic, acknowledged} -> ok;
        {atomic, already_acknowledged} -> ok;
        {aborted, Reason} -> {error, Reason}
    end;
ack_delivery(_, _) ->
    {error, invalid_arguments}.

history(UserId, FriendId, Limit)
        when is_integer(Limit), Limit > 0 ->
    case history_page(UserId, FriendId, Limit, undefined, undefined) of
        {ok, Page} -> maps:get(messages, Page);
        _ -> []
    end;
history(_, _, _) -> [].

history_page(UserId, FriendId, Limit, BeforeTs, BeforeId)
        when is_binary(UserId), is_binary(FriendId),
             is_integer(Limit), Limit > 0, Limit =< 200 ->
    case mnesia:transaction(fun() ->
        Conversation = conversation_key(UserId, FriendId),
        timeline_page(Conversation, Limit, BeforeTs, BeforeId)
    end) of
        {atomic, Page} -> {ok, Page};
        {aborted, Reason} ->
            io:format("[DB] history error: ~p~n", [Reason]),
            {error, Reason}
    end;
history_page(_, _, _, _, _) -> {error, invalid_arguments}.

%% Read newest-to-oldest from the ordered timeline. At most Limit + 1
%% keys are visited, and the extra key determines has_more.
timeline_page(Conversation, Limit, BeforeTs, BeforeId) ->
    StartKey = case {BeforeTs, BeforeId} of
        {undefined, undefined} ->
            {Conversation, infinity, <<>>};
        {Ts, Id} when is_integer(Ts), is_binary(Id), byte_size(Id) =:= 16 ->
            {Conversation, Ts, Id};
        _ ->
            invalid_cursor
    end,
    case StartKey of
        invalid_cursor ->
            #{messages => [], has_more => false, next_cursor => null};
        _ ->
            KeysOldestFirst = collect_timeline_keys(
                Conversation, StartKey, Limit + 1, []),
            Keys = lists:reverse(KeysOldestFirst),
            HasMore = length(Keys) > Limit,
            SelectedNewestFirst = lists:sublist(Keys, Limit),
            OrderedKeys = lists:reverse(SelectedNewestFirst),
            Messages = [
                begin
                    [{messages, StoredId, From, To, Content, Timestamp}] =
                        mnesia:read(messages, MessageId, read),
                    #{message_id => base64:encode(StoredId), from_id => From,
                      to_id => To, message => Content, timestamp => Timestamp}
                end
                || {_Conversation, _Ts, MessageId} <- OrderedKeys
            ],
            NextCursor = case {HasMore, OrderedKeys} of
                {true, [{_Conv, FirstTs, FirstId} | _]} ->
                    #{timestamp => FirstTs,
                      message_id => base64:encode(FirstId)};
                _ -> null
            end,
            #{messages => Messages, has_more => HasMore,
              next_cursor => NextCursor}
    end.

collect_timeline_keys(_Conversation, _CurrentKey, 0, Acc) ->
    Acc;
collect_timeline_keys(Conversation, CurrentKey, Remaining, Acc) ->
    case mnesia:prev(message_timeline, CurrentKey) of
        '$end_of_table' ->
            Acc;
        {Conversation, _Timestamp, _MessageId} = Key ->
            collect_timeline_keys(
                Conversation, Key, Remaining - 1, [Key | Acc]);
        _OtherConversation ->
            Acc
    end.
