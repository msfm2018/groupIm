-module(ws_handler_tests).

-include_lib("eunit/include/eunit.hrl").

private_group_protocol_authorization_test_() ->
    {setup,
     fun setup/0,
     fun cleanup/1,
     fun(_Dir) ->
         [
             ?_test(non_member_cannot_send_or_read_private_group_case()),
             ?_test(direct_message_reconnect_delivery_and_ack_case()),
             ?_test(private_group_reconnect_delivery_and_ack_case()),
             ?_test(public_group_reconnect_delivery_and_ack_case()),
             ?_test(non_friend_cannot_start_call_case()),
             ?_test(turn_ice_config_uses_short_lived_pion_rest_credentials_case()),
             ?_test(oversized_chat_message_is_rejected_case())
         ]
     end}.

setup() ->
    _ = application:stop(mnesia),
    Dir = filename:join(
        "/tmp",
        "groupim_ws_eunit_" ++ integer_to_list(erlang:unique_integer([positive]))
    ),
    ok = filelib:ensure_dir(filename:join(Dir, "placeholder")),
    ok = application:set_env(mnesia, dir, Dir),
    ok = chat_db:start(),
    Dir.

cleanup(Dir) ->
    _ = application:stop(mnesia),
    _ = mnesia:delete_schema([node()]),
    _ = file:del_dir_r(Dir),
    ok.

direct_message_reconnect_delivery_and_ack_case() ->
    {ok, <<"senderws">>, _} =
        chat_db:register(<<"senderws">>, <<"secret123">>, <<"Sender">>),
    {ok, <<"receiverws">>, _} =
        chat_db:register(<<"receiverws">>, <<"secret123">>, <<"Receiver">>),
    ?assertEqual(ok, chat_db:add_friend(<<"senderws">>, <<"receiverws">>)),
    {ok, <<"senderws">>, _, SenderToken} =
        chat_db:login(<<"senderws">>, <<"secret123">>),
    {ok, <<"receiverws">>, _, ReceiverToken} =
        chat_db:login(<<"receiverws">>, <<"secret123">>),
    SenderState = #{
        authenticated => true, token => SenderToken,
        user_id => <<"senderws">>, nickname => <<"Sender">>
    },
    Outbound = #{
        <<"type">> => <<"chat">>,
        <<"to">> => <<"receiverws">>,
        <<"message">> => <<"deliver after reconnect">>
    },
    {reply, {text, QueuedReply}, _} =
        ws_handler:websocket_handle({text, jsx:encode(Outbound)}, SenderState),
    Queued = jsx:decode(QueuedReply, [return_maps]),
    ?assertEqual(<<"chat_queued">>, maps:get(<<"type">>, Queued)),
    MessageId = maps:get(<<"message_id">>, Queued),
    {ok, [Pending]} = chat_db:pending_deliveries(<<"receiverws">>, 20),
    ?assertEqual(MessageId, maps:get(message_id, Pending)),

    ReceiverState = #{
        authenticated => true, token => ReceiverToken,
        user_id => <<"receiverws">>, device_id => <<"legacy_device">>, nickname => <<"Receiver">>
    },
    {reply, {text, DeliveryReply}, _} =
        ws_handler:websocket_info({deliver_pending, <<"receiverws">>}, ReceiverState),
    Delivery = jsx:decode(DeliveryReply, [return_maps]),
    ?assertEqual(<<"chat">>, maps:get(<<"type">>, Delivery)),
    ?assertEqual(MessageId, maps:get(<<"message_id">>, Delivery)),
    ?assertEqual(<<"deliver after reconnect">>, maps:get(<<"message">>, Delivery)),

    Ack = #{<<"type">> => <<"message_ack">>, <<"message_id">> => MessageId},
    {reply, {text, AckReply}, _} =
        ws_handler:websocket_handle({text, jsx:encode(Ack)}, ReceiverState),
    ?assertEqual(<<"message_acked">>,
                 maps:get(<<"type">>, jsx:decode(AckReply, [return_maps]))),
    ?assertEqual({ok, []}, chat_db:pending_deliveries(<<"receiverws">>, 20)).

private_group_reconnect_delivery_and_ack_case() ->
    {ok, <<"groupownerws">>, _} =
        chat_db:register(<<"groupownerws">>, <<"secret123">>, <<"Owner">>),
    {ok, <<"groupmemberws">>, _} =
        chat_db:register(<<"groupmemberws">>, <<"secret123">>, <<"Member">>),
    {ok, <<"groupownerws">>, _, _OwnerToken} =
        chat_db:login(<<"groupownerws">>, <<"secret123">>),
    {ok, <<"groupmemberws">>, _, MemberToken} =
        chat_db:login(<<"groupmemberws">>, <<"secret123">>),
    OwnerDevice = <<"owner-ws-device-123">>,
    MemberDevice = <<"member-ws-device-123">>,
    ?assertEqual(ok, chat_db:register_device(<<"groupownerws">>, OwnerDevice)),
    ?assertEqual(ok, chat_db:register_device(<<"groupmemberws">>, MemberDevice)),
    {ok, GroupId} = chat_db:create_group(<<"groupownerws">>, <<"Reconnect Room">>),
    ?assertEqual(ok, chat_db:invite_group_member(
        <<"groupownerws">>, GroupId, <<"groupmemberws">>)),
    ?assertEqual(ok, chat_db:accept_group_invite(<<"groupmemberws">>, GroupId)),
    {ok, _Timestamp, MessageId} = chat_db:save_group_message(
        <<"groupownerws">>, OwnerDevice, GroupId, <<"group queued message">>),
    MemberState = #{
        authenticated => true, token => MemberToken,
        user_id => <<"groupmemberws">>, device_id => MemberDevice,
        nickname => <<"Member">>
    },
    {reply, {text, DeliveryReply}, _} = ws_handler:websocket_info(
        {deliver_group_pending, <<"groupmemberws">>, MemberDevice}, MemberState),
    Delivery = jsx:decode(DeliveryReply, [return_maps]),
    ?assertEqual(<<"chat">>, maps:get(<<"type">>, Delivery)),
    ?assertEqual(<<"private_group">>, maps:get(<<"room">>, Delivery)),
    ?assertEqual(GroupId, maps:get(<<"group_id">>, Delivery)),
    ?assertEqual(MessageId, maps:get(<<"message_id">>, Delivery)),
    Ack = #{<<"type">> => <<"message_ack">>,
            <<"room">> => <<"private_group">>,
            <<"message_id">> => MessageId},
    {reply, {text, AckReply}, _} = ws_handler:websocket_handle(
        {text, jsx:encode(Ack)}, MemberState),
    ?assertEqual(<<"message_acked">>,
                 maps:get(<<"type">>, jsx:decode(AckReply, [return_maps]))),
    ?assertEqual({ok, []}, chat_db:pending_group_deliveries(
        <<"groupmemberws">>, MemberDevice, 20, undefined, undefined)).

public_group_reconnect_delivery_and_ack_case() ->
    {ok, <<"publicownerws">>, _} =
        chat_db:register(<<"publicownerws">>, <<"secret123">>, <<"Public Owner">>),
    {ok, <<"publicreaderws">>, _} =
        chat_db:register(<<"publicreaderws">>, <<"secret123">>, <<"Public Reader">>),
    {ok, <<"publicownerws">>, _, _OwnerToken} =
        chat_db:login(<<"publicownerws">>, <<"secret123">>),
    {ok, <<"publicreaderws">>, _, ReaderToken} =
        chat_db:login(<<"publicreaderws">>, <<"secret123">>),
    OwnerDevice = <<"public-owner-ws-device">>,
    ReaderDevice = <<"public-reader-ws-device">>,
    ?assertEqual(ok, chat_db:register_device(<<"publicownerws">>, OwnerDevice)),
    ?assertEqual(ok, chat_db:register_device(<<"publicreaderws">>, ReaderDevice)),
    {ok, _Timestamp, MessageId, DeliverySeq} = chat_db:save_group_message(
        <<"publicownerws">>, OwnerDevice, <<"__group__">>, <<"public ws message">>),
    ReaderState = #{
        authenticated => true, token => ReaderToken,
        user_id => <<"publicreaderws">>, device_id => ReaderDevice,
        nickname => <<"Public Reader">>
    },
    {reply, {text, DeliveryReply}, _} = ws_handler:websocket_info(
        {deliver_public_group_pending, <<"publicreaderws">>, ReaderDevice, undefined},
        ReaderState),
    Delivery = jsx:decode(DeliveryReply, [return_maps]),
    ?assertEqual(<<"chat">>, maps:get(<<"type">>, Delivery)),
    ?assertEqual(<<"group">>, maps:get(<<"room">>, Delivery)),
    ?assertEqual(MessageId, maps:get(<<"message_id">>, Delivery)),
    ?assertEqual(DeliverySeq, maps:get(<<"delivery_seq">>, Delivery)),
    Ack = #{<<"type">> => <<"message_ack">>,
            <<"room">> => <<"group">>,
            <<"message_id">> => MessageId,
            <<"delivery_seq">> => DeliverySeq},
    {reply, {text, AckReply}, _} = ws_handler:websocket_handle(
        {text, jsx:encode(Ack)}, ReaderState),
    ?assertEqual(<<"message_acked">>,
                 maps:get(<<"type">>, jsx:decode(AckReply, [return_maps]))),
    ?assertEqual({ok, []}, chat_db:pending_public_group_deliveries(
        <<"publicreaderws">>, ReaderDevice, 20, undefined)),
    %% Older clients omit delivery_seq; the server resolves it by message ID.
    {ok, _Timestamp2, LegacyMessageId, _Seq2} = chat_db:save_group_message(
        <<"publicownerws">>, OwnerDevice, <<"__group__">>, <<"legacy public ACK">>),
    LegacyAck = #{<<"type">> => <<"message_ack">>,
                  <<"room">> => <<"group">>,
                  <<"message_id">> => LegacyMessageId},
    {reply, {text, LegacyAckReply}, _} = ws_handler:websocket_handle(
        {text, jsx:encode(LegacyAck)}, ReaderState),
    ?assertEqual(<<"message_acked">>,
                 maps:get(<<"type">>, jsx:decode(LegacyAckReply, [return_maps]))),
    ?assertEqual({ok, []}, chat_db:pending_public_group_deliveries(
        <<"publicreaderws">>, ReaderDevice, 20, undefined)).

non_member_cannot_send_or_read_private_group_case() ->
    {ok, <<"ownerws">>, _} =
        chat_db:register(<<"ownerws">>, <<"secret123">>, <<"Owner">>),
    {ok, <<"outsiderws">>, _} =
        chat_db:register(<<"outsiderws">>, <<"secret123">>, <<"Outsider">>),
    {ok, GroupId} = chat_db:create_group(<<"ownerws">>, <<"Private Room">>),
    {ok, <<"outsiderws">>, _, Token} =
        chat_db:login(<<"outsiderws">>, <<"secret123">>),
    State = #{
        authenticated => true,
        token => Token,
        user_id => <<"outsiderws">>,
        nickname => <<"Outsider">>
    },

    Send = #{
        <<"type">> => <<"chat">>,
        <<"to">> => GroupId,
        <<"message">> => <<"unauthorized">>
    },
    {reply, {text, SendReply}, _} =
        ws_handler:websocket_handle({text, jsx:encode(Send)}, State),
    SendData = jsx:decode(SendReply, [return_maps]),
    ?assertEqual(<<"error">>, maps:get(<<"type">>, SendData)),

    History = #{
        <<"type">> => <<"history">>,
        <<"room">> => <<"private_group">>,
        <<"group_id">> => GroupId
    },
    {reply, {text, HistoryReply}, _} =
        ws_handler:websocket_handle({text, jsx:encode(History)}, State),
    HistoryData = jsx:decode(HistoryReply, [return_maps]),
    ?assertEqual(<<"error">>, maps:get(<<"type">>, HistoryData)),
    ?assertEqual([], mnesia:dirty_index_read(messages, GroupId, 4)).


non_friend_cannot_start_call_case() ->
    {ok, <<"callrequester">>, _} =
        chat_db:register(<<"callrequester">>, <<"secret123">>, <<"Caller">>),
    {ok, <<"callstranger">>, _} =
        chat_db:register(<<"callstranger">>, <<"secret123">>, <<"Stranger">>),
    {ok, <<"callrequester">>, _, Token} =
        chat_db:login(<<"callrequester">>, <<"secret123">>),
    State = #{authenticated => true, token => Token,
              user_id => <<"callrequester">>, nickname => <<"Caller">>},
    Invite = #{<<"type">> => <<"call_invite">>,
               <<"call_id">> => <<"call-id-0123456789abcdef">>,
               <<"callee_id">> => <<"callstranger">>,
               <<"media">> => <<"audio">>},
    {reply, {text, Reply}, _} =
        ws_handler:websocket_handle({text, jsx:encode(Invite)}, State),
    Data = jsx:decode(Reply, [return_maps]),
    ?assertEqual(<<"error">>, maps:get(<<"type">>, Data)),
    ?assert(maps:is_key(<<"msg">>, Data)),
    ?assert(is_binary(maps:get(<<"msg">>, Data))).

turn_ice_config_uses_short_lived_pion_rest_credentials_case() ->
    {ok, <<"turnuser">>, _} =
        chat_db:register(<<"turnuser">>, <<"secret123">>, <<"TURN User">>),
    {ok, <<"turnuser">>, _, Token} =
        chat_db:login(<<"turnuser">>, <<"secret123">>),
    _ = application:ensure_all_started(crypto),
    OldSecret = os:getenv("GROUPIM_TURN_SECRET"),
    OldUrl = os:getenv("GROUPIM_TURN_URL"),
    OldTcpUrl = os:getenv("GROUPIM_TURN_URL_TCP"),
    try
        true = os:putenv("GROUPIM_TURN_SECRET", "test-turn-shared-secret"),
        true = os:putenv("GROUPIM_TURN_URL", "turn:8.140.51.191:3478?transport=udp"),
        _ = os:unsetenv("GROUPIM_TURN_URL_TCP"),
        State = #{authenticated => true, token => Token,
                  user_id => <<"turnuser">>, nickname => <<"TURN User">>},
        RequestId = <<"turn-request-123456">>,
        Request = #{<<"type">> => <<"rtc_ice_config_request">>,
                    <<"request_id">> => RequestId},
        {reply, {text, Reply}, UpdatedState} =
            ws_handler:websocket_handle({text, jsx:encode(Request)}, State),
        Data = jsx:decode(Reply, [return_maps]),
        ?assertEqual(<<"rtc_ice_config">>, maps:get(<<"type">>, Data)),
        ?assertEqual(RequestId, maps:get(<<"request_id">>, Data)),
        ExpiresAt = maps:get(<<"expires_at">>, Data),
        ?assert(ExpiresAt > erlang:system_time(second)),
        ?assert(ExpiresAt =< erlang:system_time(second) + 3601),
        [IceServer] = maps:get(<<"ice_servers">>, Data),
        Username = maps:get(<<"username">>, IceServer),
        ?assertMatch(<<"turnuser">>, binary:part(
            Username, byte_size(Username) - byte_size(<<"turnuser">>),
            byte_size(<<"turnuser">>))),
        ExpectedMac = crypto:mac(hmac, sha, <<"test-turn-shared-secret">>, Username),
        ?assertEqual(base64:encode(ExpectedMac),
                     maps:get(<<"credential">>, IceServer)),
        ?assertEqual(<<"turn:8.140.51.191:3478?transport=udp">>,
                     maps:get(<<"urls">>, IceServer)),
        {reply, {text, RateReply}, _} =
            ws_handler:websocket_handle({text, jsx:encode(Request)}, UpdatedState),
        RateData = jsx:decode(RateReply, [return_maps]),
        ?assertEqual(<<"error">>, maps:get(<<"type">>, RateData))
    after
        restore_test_env("GROUPIM_TURN_SECRET", OldSecret),
        restore_test_env("GROUPIM_TURN_URL", OldUrl),
        restore_test_env("GROUPIM_TURN_URL_TCP", OldTcpUrl)
    end.

restore_test_env(Name, false) -> os:unsetenv(Name);
restore_test_env(Name, Value) when is_list(Value) -> os:putenv(Name, Value).

oversized_chat_message_is_rejected_case() ->
    {ok, <<"limituser">>, _} =
        chat_db:register(<<"limituser">>, <<"secret123">>, <<"Limit User">>),
    {ok, <<"limituser">>, _, Token} =
        chat_db:login(<<"limituser">>, <<"secret123">>),
    State = #{authenticated => true, token => Token,
              user_id => <<"limituser">>, nickname => <<"Limit User">>},
    BeforeMessageCount = mnesia:table_info(messages, size),
    Oversized = binary:copy(<<"x">>, 65537),
    Payload = jsx:encode(#{<<"type">> => <<"chat">>,
                           <<"message">> => Oversized}),
    {reply, {text, Reply}, _} =
        ws_handler:websocket_handle({text, Payload}, State),
    Data = jsx:decode(Reply, [return_maps]),
    ?assertEqual(<<"error">>, maps:get(<<"type">>, Data)),
    ?assertEqual(BeforeMessageCount, mnesia:table_info(messages, size)).
