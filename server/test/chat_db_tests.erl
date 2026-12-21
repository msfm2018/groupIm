-module(chat_db_tests).

-include_lib("eunit/include/eunit.hrl").

chat_db_test_() ->
    {setup,
     fun setup/0,
     fun cleanup/1,
     fun(_Dir) ->
         [
             ?_test(demo_accounts_are_not_seeded_by_default_case()),
             ?_test(register_login_and_revoke_case()),
             ?_test(expired_token_is_removed_case()),
             ?_test(legacy_password_is_rehashed_on_login_case()),
             ?_test(friend_relationship_and_history_case()),
             ?_test(durable_direct_delivery_ack_case()),
             {timeout, 120, ?_test(pending_delivery_cursor_pagination_case())},
             ?_test(friend_request_lifecycle_case()),
             ?_test(upload_content_validation_case()),
             ?_test(upload_quota_reservation_and_cleanup_case()),
             ?_test(upload_reservation_schema_migration_case()),
             ?_test(legacy_attachment_quota_backfill_case()),
             ?_test(private_group_authorization_case()),
             ?_test(durable_group_delivery_device_ack_case()),
             ?_test(per_device_delivery_ack_isolated_case()),
             ?_test(public_group_single_copy_selective_ack_case()),
             ?_test(public_group_device_schema_migration_case()),
             ?_test(cursor_pagination_is_stable_case()),
             ?_test(message_timeline_backfill_case()),
             ?_test(attachment_index_backfill_case()),
             ?_test(group_delivery_timeline_backfill_case()),
             {timeout, 120, ?_test(history_page_performance_smoke_case())},
             ?_test(secondary_indexes_exist_case()),
             {timeout, 120, ?_test(legacy_v1_database_upgrade_case())}
         ]
     end}.

setup() ->
    _ = application:stop(mnesia),
    Dir = filename:join(
        "/tmp",
        "groupim_eunit_" ++ integer_to_list(erlang:unique_integer([positive]))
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

demo_accounts_are_not_seeded_by_default_case() ->
    ?assertEqual({error, not_found}, chat_db:get_user(<<"admin">>)).

register_login_and_revoke_case() ->
    {ok, <<"tester">>, <<"Tester">>} =
        chat_db:register(<<"tester">>, <<"secret123">>, <<"Tester">>),
    {ok, <<"tester">>, <<"Tester">>, Token} =
        chat_db:login(<<"tester">>, <<"secret123">>),
    ?assertEqual({ok, <<"tester">>}, chat_db:authenticate(Token)),
    ?assertEqual(ok, chat_db:revoke_token(Token)),
    ?assertEqual({error, invalid_token}, chat_db:authenticate(Token)).

expired_token_is_removed_case() ->
    Token = <<"expired-token">>,
    CreatedAt = erlang:system_time(millisecond) - 604800001,
    mnesia:dirty_write({tokens, Token, <<"expired-user">>, CreatedAt}),
    ?assertEqual({error, expired_token}, chat_db:authenticate(Token)),
    ?assertEqual([], mnesia:dirty_read(tokens, Token)).

legacy_password_is_rehashed_on_login_case() ->
    Username = <<"legacyuser">>,
    Password = <<"legacy-pass">>,
    LegacyHash = crypto:hash(sha256, Password),
    mnesia:dirty_write({
        users, Username, Username, LegacyHash, <<"Legacy User">>
    }),
    {ok, Username, <<"Legacy User">>, _Token} =
        chat_db:login(Username, Password),
    [{users, Username, Username, NewHash, <<"Legacy User">>}] =
        mnesia:dirty_read(users, Username),
    ?assertMatch(<<"pbkdf2_sha256$", _/binary>>, NewHash).

friend_relationship_and_history_case() ->
    {ok, <<"alice2">>, _} =
        chat_db:register(<<"alice2">>, <<"secret123">>, <<"Alice 2">>),
    {ok, <<"bob2">>, _} =
        chat_db:register(<<"bob2">>, <<"secret123">>, <<"Bob 2">>),
    {ok, <<"carol2">>, _} =
        chat_db:register(<<"carol2">>, <<"secret123">>, <<"Carol 2">>),
    ?assertEqual(ok, chat_db:add_friend(<<"alice2">>, <<"bob2">>)),
    ?assert(chat_db:are_friends(<<"alice2">>, <<"bob2">>)),
    ?assert(chat_db:are_friends(<<"bob2">>, <<"alice2">>)),
    ?assertNot(chat_db:are_friends(<<"alice2">>, <<"carol2">>)),
    {ok, _} = chat_db:save_message(<<"alice2">>, <<"bob2">>, <<"private">>),
    History = chat_db:history(<<"alice2">>, <<"bob2">>, 100),
    ?assertEqual(1, length(History)),
    ?assertEqual([], chat_db:history(<<"alice2">>, <<"carol2">>, 100)),
    DirectFile = <<"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.jpg">>,
    {ok, _} = chat_db:save_message(
        <<"alice2">>, <<"bob2">>,
        <<"[img]/files/", DirectFile/binary>>
    ),
    ?assert(chat_db:can_access_attachment(<<"alice2">>, DirectFile)),
    ?assert(chat_db:can_access_attachment(<<"bob2">>, DirectFile)),
    ?assertNot(chat_db:can_access_attachment(<<"carol2">>, DirectFile)),
    GroupFile = <<"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.jpg">>,
    {ok, _} = chat_db:save_message(
        <<"alice2">>, <<"__group__">>,
        <<"[img]/files/", GroupFile/binary>>
    ),
    ?assert(chat_db:can_access_attachment(<<"carol2">>, GroupFile)).

durable_direct_delivery_ack_case() ->
    {ok, <<"deliveralice">>, _} =
        chat_db:register(<<"deliveralice">>, <<"secret123">>, <<"Alice">>),
    {ok, <<"deliverbob">>, _} =
        chat_db:register(<<"deliverbob">>, <<"secret123">>, <<"Bob">>),
    {ok, <<"delivercarol">>, _} =
        chat_db:register(<<"delivercarol">>, <<"secret123">>, <<"Carol">>),
    ?assertEqual(ok, chat_db:add_friend(<<"deliveralice">>, <<"deliverbob">>)),
    {ok, Timestamp, EncodedId} =
        chat_db:save_direct_message(
            <<"deliveralice">>, <<"deliverbob">>, <<"offline payload">>),
    ?assert(is_integer(Timestamp)),
    MessageId = base64:decode(EncodedId),
    {ok, [Pending]} = chat_db:pending_deliveries(<<"deliverbob">>, 20),
    ?assertEqual(EncodedId, maps:get(message_id, Pending)),
    ?assertEqual(<<"offline payload">>, maps:get(message, Pending)),
    %% An unrelated account cannot clear another user's pending delivery.
    ?assertEqual(ok, chat_db:ack_delivery(<<"delivercarol">>, MessageId)),
    {ok, [_]} = chat_db:pending_deliveries(<<"deliverbob">>, 20),
    ?assertEqual(ok, chat_db:ack_delivery(<<"deliverbob">>, MessageId)),
    ?assertEqual({ok, []}, chat_db:pending_deliveries(<<"deliverbob">>, 20)),
    %% ACK is idempotent and a removed friendship blocks future durable sends.
    ?assertEqual(ok, chat_db:ack_delivery(<<"deliverbob">>, MessageId)),
    DirectFile = <<"dddddddddddddddddddddddddddddddd.jpg">>,
    {ok, _} = chat_db:save_message(
        <<"deliveralice">>, <<"deliverbob">>,
        <<"[img]/files/", DirectFile/binary>>
    ),
    ?assert(chat_db:can_access_attachment(<<"deliverbob">>, DirectFile)),
    ?assertEqual(ok, chat_db:remove_friend(<<"deliveralice">>, <<"deliverbob">>)),
    ?assertNot(chat_db:can_access_attachment(<<"deliverbob">>, DirectFile)),
    ?assertMatch({error, _}, chat_db:save_direct_message(
        <<"deliveralice">>, <<"deliverbob">>, <<"must not queue">>)).

per_device_delivery_ack_isolated_case() ->
    {ok, <<"devicealice">>, _} =
        chat_db:register(<<"devicealice">>, <<"secret123">>, <<"Alice">>),
    {ok, <<"devicebob">>, _} =
        chat_db:register(<<"devicebob">>, <<"secret123">>, <<"Bob">>),
    ?assertEqual(ok, chat_db:add_friend(<<"devicealice">>, <<"devicebob">>)),
    DeviceA = <<"device-a-0123456789">>,
    DeviceB = <<"device-b-0123456789">>,
    ?assertEqual(ok, chat_db:register_device(<<"devicebob">>, DeviceA)),
    ?assertEqual(ok, chat_db:register_device(<<"devicebob">>, DeviceB)),
    {ok, _Timestamp, EncodedId} =
        chat_db:save_direct_message(
            <<"devicealice">>, <<"devicebob">>, <<"multi-device payload">>),
    MessageId = base64:decode(EncodedId),
    {ok, [PendingA]} = chat_db:pending_deliveries(
        <<"devicebob">>, DeviceA, 20, undefined, undefined),
    {ok, [PendingB]} = chat_db:pending_deliveries(
        <<"devicebob">>, DeviceB, 20, undefined, undefined),
    ?assertEqual(EncodedId, maps:get(message_id, PendingA)),
    ?assertEqual(EncodedId, maps:get(message_id, PendingB)),
    ?assertEqual(ok, chat_db:ack_delivery(<<"devicebob">>, DeviceA, MessageId)),
    ?assertEqual({ok, []}, chat_db:pending_deliveries(
        <<"devicebob">>, DeviceA, 20, undefined, undefined)),
    {ok, [StillPendingB]} = chat_db:pending_deliveries(
        <<"devicebob">>, DeviceB, 20, undefined, undefined),
    ?assertEqual(EncodedId, maps:get(message_id, StillPendingB)),
    ?assertEqual(ok, chat_db:ack_delivery(<<"devicebob">>, DeviceB, MessageId)),
    ?assertEqual({ok, []}, chat_db:pending_deliveries(
        <<"devicebob">>, DeviceB, 20, undefined, undefined)).

pending_delivery_cursor_pagination_case() ->
    {ok, <<"batchsender">>, _} =
        chat_db:register(<<"batchsender">>, <<"secret123">>, <<"Sender">>),
    {ok, <<"batchreceiver">>, _} =
        chat_db:register(<<"batchreceiver">>, <<"secret123">>, <<"Receiver">>),
    ?assertEqual(ok, chat_db:add_friend(<<"batchsender">>, <<"batchreceiver">>)),
    lists:foreach(
        fun(N) ->
            {ok, _Timestamp, _MessageId} = chat_db:save_direct_message(
                <<"batchsender">>, <<"batchreceiver">>,
                integer_to_binary(N))
        end,
        lists:seq(1, 505)),
    {ok, FirstPage} = chat_db:pending_deliveries(<<"batchreceiver">>, 500),
    ?assertEqual(500, length(FirstPage)),
    Last = lists:last(FirstPage),
    {ok, SecondPage} = chat_db:pending_deliveries(
        <<"batchreceiver">>, 500,
        maps:get(timestamp, Last),
        base64:decode(maps:get(message_id, Last))),
    ?assertEqual(5, length(SecondPage)),
    FirstIds = [maps:get(message_id, M) || M <- FirstPage],
    SecondIds = [maps:get(message_id, M) || M <- SecondPage],
    ?assertEqual([], [Id || Id <- FirstIds, lists:member(Id, SecondIds)]),
    ?assertEqual({ok, []}, chat_db:pending_deliveries(
        <<"batchreceiver">>, 500,
        maps:get(timestamp, lists:last(SecondPage)),
        base64:decode(maps:get(message_id, lists:last(SecondPage))))).

friend_request_lifecycle_case() ->
    {ok, <<"requester">>, _} =
        chat_db:register(<<"requester">>, <<"secret123">>, <<"Requester">>),
    {ok, <<"recipient">>, _} =
        chat_db:register(<<"recipient">>, <<"secret123">>, <<"Recipient">>),
    ?assertEqual(ok, chat_db:request_friend(<<"requester">>, <<"recipient">>)),
    ?assertEqual({error, request_exists},
                 chat_db:request_friend(<<"requester">>, <<"recipient">>)),
    ?assertEqual({error, incoming_request_exists},
                 chat_db:request_friend(<<"recipient">>, <<"requester">>)),
    Requests = chat_db:pending_friend_requests(<<"recipient">>),
    ?assertEqual(1, length(Requests)),
    ?assertEqual(<<"requester">>, maps:get(user_id, hd(Requests))),
    ?assertEqual(ok, chat_db:accept_friend_request(<<"recipient">>, <<"requester">>)),
    ?assert(chat_db:are_friends(<<"requester">>, <<"recipient">>)),
    ?assertEqual(
        [#{user_id => <<"recipient">>, nickname => <<"Recipient">>}],
        chat_db:get_friends(<<"requester">>)),
    ?assertEqual(
        [#{user_id => <<"requester">>, nickname => <<"Requester">>}],
        chat_db:get_friends(<<"recipient">>)),
    ?assertEqual([], chat_db:pending_friend_requests(<<"recipient">>)),
    ?assertEqual(ok, chat_db:remove_friend(<<"recipient">>, <<"requester">>)),
    ?assertNot(chat_db:are_friends(<<"requester">>, <<"recipient">>)),
    ?assertEqual(ok, chat_db:request_friend(<<"requester">>, <<"recipient">>)),
    ?assertEqual(ok, chat_db:reject_friend_request(<<"recipient">>, <<"requester">>)),
    ?assertEqual([], chat_db:pending_friend_requests(<<"recipient">>)).

upload_content_validation_case() ->
    Path = filename:join(
        "/tmp",
        "groupim_upload_validation_" ++ integer_to_list(erlang:unique_integer([positive]))
    ),
    ok = file:write_file(Path, <<16#FF, 16#D8, 16#FF, 0>>),
    ?assert(upload_handler:valid_content(Path, <<".jpg">>)),
    ?assertNot(upload_handler:valid_content(Path, <<".png">>)),
    ok = file:write_file(Path, <<>>),
    ?assertNot(upload_handler:valid_content(Path, <<".txt">>)),
    ok = file:delete(Path).

upload_quota_reservation_and_cleanup_case() ->
    PreviousQuota = application:get_env(imdemo, upload_user_quota_bytes),
    PreviousGlobalQuota = application:get_env(imdemo, global_upload_quota_bytes),
    PreviousConcurrent = application:get_env(imdemo, upload_user_max_concurrent),
    ok = application:set_env(imdemo, upload_user_quota_bytes, 100),
    ok = application:set_env(imdemo, global_upload_quota_bytes, 120),
    ok = application:set_env(imdemo, upload_user_max_concurrent, 2),
    try
        {ok, <<"quotaowner">>, _} =
            chat_db:register(<<"quotaowner">>, <<"secret123">>, <<"Quota Owner">>),
        {ok, <<"quotapeer">>, _} =
            chat_db:register(<<"quotapeer">>, <<"secret123">>, <<"Quota Peer">>),
        ?assertEqual(ok, chat_db:add_friend(<<"quotaowner">>, <<"quotapeer">>)),
        File1 = <<"11111111111111111111111111111111.jpg">>,
        File2 = <<"22222222222222222222222222222222.jpg">>,
        File3 = <<"33333333333333333333333333333333.jpg">>,
        File4 = <<"44444444444444444444444444444444.jpg">>,
        File5 = <<"55555555555555555555555555555555.jpg">>,
        ?assertEqual(ok, chat_db:begin_upload(<<"quotaowner">>, File1)),
        ?assertEqual(ok, chat_db:reserve_upload_bytes(<<"quotaowner">>, File1, 60)),
        ?assertEqual(ok, chat_db:begin_upload(<<"quotaowner">>, File2)),
        ?assertEqual({error, too_many_uploads},
                     chat_db:begin_upload(<<"quotaowner">>, File3)),
        ?assertEqual(ok, chat_db:reserve_upload_bytes(<<"quotaowner">>, File2, 40)),
        ?assertEqual({error, quota_exceeded},
                     chat_db:reserve_upload_bytes(<<"quotaowner">>, File1, 1)),
        ?assertEqual(ok, chat_db:commit_upload(<<"quotaowner">>, File1, 60)),
        ?assertEqual(ok, chat_db:commit_upload(<<"quotaowner">>, File2, 40)),
        ?assertEqual(
            [{upload_usage, <<"quotaowner">>, 100, 0, 0}],
            mnesia:dirty_read(upload_usage, <<"quotaowner">>)),
        ?assertEqual(ok, chat_db:begin_upload(<<"quotaowner">>, File3)),
        ?assertEqual({error, quota_exceeded},
                     chat_db:reserve_upload_bytes(<<"quotaowner">>, File3, 1)),
        ?assertEqual(ok, chat_db:release_upload(<<"quotaowner">>, File3)),
        {ok, _Timestamp, _MessageId} = chat_db:save_direct_message(
            <<"quotaowner">>, <<"quotapeer">>,
            <<"[img]/files/", File1/binary>>),
        ?assertEqual(
            {error, attachment_not_owned_or_deleting},
            chat_db:save_direct_message(
                <<"quotapeer">>, <<"quotaowner">>,
                <<"[img]/files/", File1/binary>>)),
        {ok, [{File2, <<"quotaowner">>, 40}]} =
            chat_db:claim_expired_uploads(0),
        ?assertEqual(ok, chat_db:finish_upload_cleanup(File2)),
        ?assertEqual(
            [{upload_usage, <<"quotaowner">>, 60, 0, 0}],
            mnesia:dirty_read(upload_usage, <<"quotaowner">>)),
        ?assertEqual(
            [{upload_usage, global, 60, 0, 0}],
            mnesia:dirty_read(upload_usage, global)),
        ?assertEqual(ok, chat_db:begin_upload(<<"quotaowner">>, File4)),
        ?assertEqual(ok, chat_db:reserve_upload_bytes(<<"quotaowner">>, File4, 40)),
        ?assertEqual({error, quota_exceeded},
                     chat_db:reserve_upload_bytes(<<"quotaowner">>, File4, 1)),
        ?assertEqual(ok, chat_db:release_upload(<<"quotaowner">>, File4)),
        ?assertEqual(ok, chat_db:begin_upload(<<"quotaowner">>, File5)),
        ?assertEqual(ok, chat_db:reserve_upload_bytes(<<"quotaowner">>, File5, 10)),
        {ok, [{File5, <<"quotaowner">>}]} =
            chat_db:recover_stale_upload_reservations(0),
        ?assertEqual(ok, chat_db:release_upload(<<"quotaowner">>, File5)),
        File6 = <<"66666666666666666666666666666666.jpg">>,
        File7 = <<"77777777777777777777777777777777.jpg">>,
        ?assertEqual(ok, chat_db:begin_upload(<<"quotaowner">>, File6)),
        ?assertEqual(ok, chat_db:begin_upload(<<"quotaowner">>, File7)),
        Parent = self(),
        _ = spawn(fun() ->
            Parent ! {upload_reservation_result,
                chat_db:reserve_upload_bytes(<<"quotaowner">>, File6, 30)}
        end),
        _ = spawn(fun() ->
            Parent ! {upload_reservation_result,
                chat_db:reserve_upload_bytes(<<"quotaowner">>, File7, 30)}
        end),
        Results = [
            receive
                {upload_reservation_result, Result1} -> Result1
            after 5000 ->
                timeout
            end,
            receive
                {upload_reservation_result, Result2} -> Result2
            after 5000 ->
                timeout
            end
        ],
        ?assertEqual(1, length([ok || ok <- Results])),
        ?assertEqual(1, length([
            quota_exceeded || {error, quota_exceeded} <- Results
        ])),
        ?assertEqual(ok, chat_db:release_upload(<<"quotaowner">>, File6)),
        ?assertEqual(ok, chat_db:release_upload(<<"quotaowner">>, File7)),
        {ok, <<"globalpeer">>, _} =
            chat_db:register(<<"globalpeer">>, <<"secret123">>, <<"Global Peer">>),
        GlobalFile = <<"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.jpg">>,
        ?assertEqual(ok, chat_db:begin_upload(<<"globalpeer">>, GlobalFile)),
        ?assertEqual(ok, chat_db:reserve_upload_bytes(<<"globalpeer">>, GlobalFile, 60)),
        ?assertEqual({error, global_quota_exceeded},
                     chat_db:reserve_upload_bytes(<<"globalpeer">>, GlobalFile, 1)),
        ?assertEqual(ok, chat_db:release_upload(<<"globalpeer">>, GlobalFile))
    after
        restore_test_env(upload_user_quota_bytes, PreviousQuota),
        restore_test_env(global_upload_quota_bytes, PreviousGlobalQuota),
        restore_test_env(upload_user_max_concurrent, PreviousConcurrent)
    end.

legacy_attachment_quota_backfill_case() ->
    PreviousUploadDir = application:get_env(imdemo, upload_dir),
    UploadDir = filename:join(
        "/tmp",
        "groupim_legacy_quota_" ++ integer_to_list(erlang:unique_integer([positive]))
    ),
    ok = filelib:ensure_dir(filename:join(UploadDir, "placeholder")),
    try
        UserId = <<"legacyowner">>,
        PeerId = <<"legacypeer">>,
        OutsiderId = <<"legacyoutsider">>,
        FileName = list_to_binary(io_lib:format(
            "~32.16.0b.jpg", [erlang:unique_integer([positive])])),
        MessageId = <<888:128>>,
        Content = <<"[img]/files/", FileName/binary>>,
        {ok, UserId, _} =
            chat_db:register(UserId, <<"secret123">>, <<"Legacy Owner">>),
        {ok, PeerId, _} =
            chat_db:register(PeerId, <<"secret123">>, <<"Legacy Peer">>),
        {ok, OutsiderId, _} =
            chat_db:register(OutsiderId, <<"secret123">>, <<"Legacy Outsider">>),
        ?assertEqual(ok, chat_db:add_friend(UserId, PeerId)),
        mnesia:dirty_write({
            messages, MessageId, UserId, PeerId, Content, 1700000003000
        }),
        mnesia:dirty_write({
            message_attachments, {FileName, MessageId}, FileName, MessageId
        }),
        InvalidName = <<"../../outside.jpg">>,
        mnesia:dirty_write({
            message_attachments, {InvalidName, MessageId},
            InvalidName, MessageId
        }),
        {ok, LegacyNames} = chat_db:legacy_attachment_names(),
        ?assert(lists:member(FileName, LegacyNames)),
        ?assertNot(lists:member(InvalidName, LegacyNames)),
        ok = file:write_file(
            filename:join(UploadDir, binary_to_list(FileName)),
            <<16#FF, 16#D8, 16#FF, 0>>),
        ok = application:set_env(imdemo, upload_dir, UploadDir),
        {GlobalUsedBefore, GlobalReservedBefore, GlobalActiveBefore} =
            case mnesia:dirty_read(upload_usage, global) of
                [{upload_usage, global, UsedBefore, ReservedBefore, ActiveBefore}] ->
                    {UsedBefore, ReservedBefore, ActiveBefore};
                [] ->
                    {0, 0, 0}
            end,
        ?assertEqual(ok, upload_handler:backfill_legacy_attachment_quota()),
        ?assertEqual(ok, upload_handler:backfill_legacy_attachment_quota()),
        ?assertMatch(
            [{uploaded_files, FileName, <<"__legacy__">>, 4, _, referenced}],
            mnesia:dirty_read(uploaded_files, FileName)),
        ?assertEqual(
            [{upload_usage, global, GlobalUsedBefore + 4,
              GlobalReservedBefore, GlobalActiveBefore}],
            mnesia:dirty_read(upload_usage, global)),
        ?assertEqual([], mnesia:dirty_read(upload_usage, UserId)),
        ?assertMatch(
            {ok, _, _},
            chat_db:save_direct_message(PeerId, UserId, Content)),
        ?assert(chat_db:can_access_attachment(PeerId, FileName)),
        ?assertNot(chat_db:can_access_attachment(OutsiderId, FileName)),
        ?assertMatch(
            [{uploaded_files, FileName, <<"__legacy__">>, 4, _, referenced}],
            mnesia:dirty_read(uploaded_files, FileName)),
        ?assertEqual(
            [{upload_usage, global, GlobalUsedBefore + 4,
              GlobalReservedBefore, GlobalActiveBefore}],
            mnesia:dirty_read(upload_usage, global))
    after
        _ = file:del_dir_r(UploadDir),
        restore_test_env(upload_dir, PreviousUploadDir)
    end.

upload_reservation_schema_migration_case() ->
    UserId = <<"uploadschemauser">>,
    FileName = <<"88888888888888888888888888888888.jpg">>,
    {ok, UserId, _} =
        chat_db:register(UserId, <<"secret123">>, <<"Schema User">>),
    ?assertEqual(ok, chat_db:begin_upload(UserId, FileName)),
    ?assertEqual(ok, chat_db:reserve_upload_bytes(UserId, FileName, 10)),
    Transform = fun(
        {upload_reservations, Name, Owner, Bytes, CreatedAt, _Status}
    ) ->
        {upload_reservations, Name, Owner, Bytes, CreatedAt}
    end,
    ?assertEqual(
        {atomic, ok},
        mnesia:transform_table(
            upload_reservations, Transform,
            [id, user_id, reserved_bytes, created_at])),
    ?assertEqual(
        [id, user_id, reserved_bytes, created_at],
        mnesia:table_info(upload_reservations, attributes)),
    ?assertEqual(ok, chat_db:start()),
    ?assertEqual(
        [id, user_id, reserved_bytes, created_at, status],
        mnesia:table_info(upload_reservations, attributes)),
    ?assertMatch(
        [{upload_reservations, FileName, UserId, 10, _, active}],
        mnesia:dirty_read(upload_reservations, FileName)),
    ?assertEqual(ok, chat_db:release_upload(UserId, FileName)).

restore_test_env(Key, {ok, Value}) ->
    application:set_env(imdemo, Key, Value);
restore_test_env(Key, undefined) ->
    application:unset_env(imdemo, Key).

private_group_authorization_case() ->
    {ok, <<"owner1">>, _} =
        chat_db:register(<<"owner1">>, <<"secret123">>, <<"Owner">>),
    {ok, <<"admin1">>, _} =
        chat_db:register(<<"admin1">>, <<"secret123">>, <<"Admin">>),
    {ok, <<"member1">>, _} =
        chat_db:register(<<"member1">>, <<"secret123">>, <<"Member">>),
    {ok, <<"outsider1">>, _} =
        chat_db:register(<<"outsider1">>, <<"secret123">>, <<"Outsider">>),
    {ok, GroupId} = chat_db:create_group(<<"owner1">>, <<"Project Room">>),
    ?assertMatch(<<"grp_", _/binary>>, GroupId),
    ?assert(chat_db:is_group_member(<<"owner1">>, GroupId)),
    ?assertNot(chat_db:is_group_member(<<"outsider1">>, GroupId)),
    ?assertEqual(ok, chat_db:invite_group_member(<<"owner1">>, GroupId, <<"admin1">>)),
    ?assertEqual(ok, chat_db:invite_group_member(<<"owner1">>, GroupId, <<"member1">>)),
    ?assertEqual({error, not_group_member},
                 chat_db:invite_group_member(<<"member1">>, GroupId, <<"outsider1">>)),
    ?assertEqual(2, length(chat_db:pending_group_invites(<<"owner1">>)) +
                   length(chat_db:pending_group_invites(<<"admin1">>)) +
                   length(chat_db:pending_group_invites(<<"member1">>)) +
                   length(chat_db:pending_group_invites(<<"outsider1">>))),
    ?assertEqual(ok, chat_db:accept_group_invite(<<"admin1">>, GroupId)),
    ?assertEqual(ok, chat_db:accept_group_invite(<<"member1">>, GroupId)),
    ?assertEqual({error, permission_denied},
                 chat_db:invite_group_member(<<"member1">>, GroupId, <<"outsider1">>)),
    ?assertEqual(ok, chat_db:set_group_role(<<"owner1">>, GroupId, <<"admin1">>, admin)),
    ?assertEqual(ok, chat_db:invite_group_member(<<"admin1">>, GroupId, <<"outsider1">>)),
    ?assertEqual({error, permission_denied},
                 chat_db:group_members(GroupId, <<"outsider1">>)),
    ?assertEqual(ok, chat_db:accept_group_invite(<<"outsider1">>, GroupId)),
    ?assertEqual({error, permission_denied},
                 chat_db:set_group_role(<<"admin1">>, GroupId, <<"member1">>, admin)),
    {ok, Members} = chat_db:group_members(GroupId, <<"member1">>),
    ?assertEqual(4, length(Members)),
    {ok, _} = chat_db:save_message(
        <<"owner1">>, GroupId,
        <<"[img]/files/cccccccccccccccccccccccccccccccc.jpg">>
    ),
    ?assertMatch({ok, [_]}, chat_db:group_history(<<"member1">>, GroupId, 20)),
    ?assertEqual({error, permission_denied},
                 chat_db:group_history(<<"outsider2">>, GroupId, 20)),
    ?assert(chat_db:can_access_attachment(
        <<"member1">>, <<"cccccccccccccccccccccccccccccccc.jpg">>)),
    ?assertNot(chat_db:can_access_attachment(
        <<"outsider2">>, <<"cccccccccccccccccccccccccccccccc.jpg">>)),
    ?assertEqual({error, owner_must_transfer_ownership},
                 chat_db:leave_group(<<"owner1">>, GroupId)),
    ?assertEqual(ok, chat_db:remove_group_member(<<"admin1">>, GroupId, <<"member1">>)),
    ?assertNot(chat_db:is_group_member(<<"member1">>, GroupId)),
    ?assertNot(chat_db:can_access_attachment(
        <<"member1">>, <<"cccccccccccccccccccccccccccccccc.jpg">>)),
    ?assertEqual({error, permission_denied},
                 chat_db:group_history(<<"member1">>, GroupId, 20)),
    ?assertEqual(ok, chat_db:remove_group_member(<<"owner1">>, GroupId, <<"admin1">>)),
    ?assertEqual(ok, chat_db:remove_group_member(<<"owner1">>, GroupId, <<"outsider1">>)),
    ?assertEqual(ok, chat_db:leave_group(<<"owner1">>, GroupId)),
    ?assertEqual([], chat_db:list_groups(<<"owner1">>)),
    {ok, GroupId2} = chat_db:create_group(<<"owner1">>, <<"Transfer Room">>),
    ?assertEqual(ok, chat_db:invite_group_member(<<"owner1">>, GroupId2, <<"admin1">>)),
    ?assertEqual(ok, chat_db:accept_group_invite(<<"admin1">>, GroupId2)),
    ?assertEqual(ok, chat_db:transfer_group_ownership(
        <<"owner1">>, GroupId2, <<"admin1">>)),
    [Group2] = chat_db:list_groups(<<"admin1">>),
    ?assertEqual(<<"admin1">>, maps:get(owner_id, Group2)),
    ?assertEqual(ok, chat_db:leave_group(<<"owner1">>, GroupId2)),
    ?assertNot(chat_db:is_group_member(<<"owner1">>, GroupId2)),
    ?assert(chat_db:is_group_member(<<"admin1">>, GroupId2)).

durable_group_delivery_device_ack_case() ->
    {ok, <<"gowner">>, _} =
        chat_db:register(<<"gowner">>, <<"secret123">>, <<"Owner">>),
    {ok, <<"gmember">>, _} =
        chat_db:register(<<"gmember">>, <<"secret123">>, <<"Member">>),
    {ok, <<"goutsider">>, _} =
        chat_db:register(<<"goutsider">>, <<"secret123">>, <<"Outsider">>),
    OwnerDevice = <<"owner-device-123456">>,
    DeviceA = <<"member-device-a-123">>,
    DeviceB = <<"member-device-b-123">>,
    ?assertEqual(ok, chat_db:register_device(<<"gowner">>, OwnerDevice)),
    ?assertEqual(ok, chat_db:register_device(<<"gmember">>, DeviceA)),
    ?assertEqual(ok, chat_db:register_device(<<"gmember">>, DeviceB)),
    {ok, GroupId} = chat_db:create_group(<<"gowner">>, <<"Offline Group">>),
    ?assertEqual(ok, chat_db:invite_group_member(<<"gowner">>, GroupId, <<"gmember">>)),
    ?assertEqual(ok, chat_db:accept_group_invite(<<"gmember">>, GroupId)),
    {ok, _Timestamp, EncodedId} = chat_db:save_group_message(
        <<"gowner">>, OwnerDevice, GroupId, <<"private offline message">>),
    MessageId = base64:decode(EncodedId),
    {ok, [PendingA]} = chat_db:pending_group_deliveries(
        <<"gmember">>, DeviceA, 20, undefined, undefined),
    {ok, [PendingB]} = chat_db:pending_group_deliveries(
        <<"gmember">>, DeviceB, 20, undefined, undefined),
    ?assertEqual(EncodedId, maps:get(message_id, PendingA)),
    ?assertEqual(<<"private_group">>, maps:get(room, PendingA)),
    ?assertEqual(EncodedId, maps:get(message_id, PendingB)),
    ?assertEqual(ok, chat_db:ack_group_delivery(<<"gmember">>, DeviceA, MessageId)),
    ?assertEqual({ok, []}, chat_db:pending_group_deliveries(
        <<"gmember">>, DeviceA, 20, undefined, undefined)),
    {ok, [_StillPendingB]} = chat_db:pending_group_deliveries(
        <<"gmember">>, DeviceB, 20, undefined, undefined),
    %% A user's pending deliveries in a different private group must survive
    %% removal from this group.
    {ok, OtherGroupId} = chat_db:create_group(<<"gowner">>, <<"Other Offline Group">>),
    ?assertEqual(ok, chat_db:invite_group_member(
        <<"gowner">>, OtherGroupId, <<"gmember">>)),
    ?assertEqual(ok, chat_db:accept_group_invite(<<"gmember">>, OtherGroupId)),
    {ok, _OtherTimestamp, OtherEncodedId} = chat_db:save_group_message(
        <<"gowner">>, OwnerDevice, OtherGroupId, <<"other group message">>),
    %% Removing the member purges only this group's queued private messages.
    ?assertEqual(ok, chat_db:remove_group_member(<<"gowner">>, GroupId, <<"gmember">>)),
    {ok, RemainingGroupRows} = chat_db:pending_group_deliveries(
        <<"gmember">>, DeviceB, 20, undefined, undefined),
    ?assertNot(lists:any(
        fun(Row) -> maps:get(message_id, Row) =:= EncodedId end, RemainingGroupRows)),
    ?assert(lists:any(
        fun(Row) -> maps:get(message_id, Row) =:= OtherEncodedId end, RemainingGroupRows)),
    ?assertMatch({error, _}, chat_db:save_group_message(
        <<"gmember">>, DeviceB, GroupId, <<"not allowed">>)),
    %% Existing v1/v2 fan-out rows must survive cutover and device migration.
    LegacyPublicId = <<16#CD:128>>,
    LegacyPublicTs = 1700000004000,
    LegacyDeliveryKey = {<<"goutsider">>, <<"legacy_device">>, LegacyPublicId},
    mnesia:dirty_write({messages, LegacyPublicId, <<"gowner">>, <<"__group__">>,
                        <<"legacy queued public message">>, LegacyPublicTs}),
    mnesia:dirty_write({group_message_deliveries, LegacyDeliveryKey,
                        <<"goutsider">>, <<"legacy_device">>, LegacyPublicId,
                        <<"group">>, <<"__group__">>, LegacyPublicTs}),
    mnesia:dirty_write({group_delivery_timeline,
                        {<<"goutsider">>, <<"legacy_device">>,
                         LegacyPublicTs, LegacyPublicId},
                        LegacyDeliveryKey}),
    OutsiderDevice = <<"outsider-device-123">>,
    ?assertEqual(ok, chat_db:register_device(<<"goutsider">>, OutsiderDevice)),
    {ok, [LegacyPending]} = chat_db:pending_group_deliveries(
        <<"goutsider">>, OutsiderDevice, 20, undefined, undefined),
    ?assertEqual(base64:encode(LegacyPublicId), maps:get(message_id, LegacyPending)),
    ?assertEqual(ok, chat_db:ack_group_delivery(
        <<"goutsider">>, OutsiderDevice, LegacyPublicId)),
    %% New public-lobby messages are stored once and read by device sequence.
    {ok, _PublicTs, PublicId, PublicSeq} = chat_db:save_group_message(
        <<"gowner">>, OwnerDevice, <<"__group__">>, <<"public offline message">>),
    ?assertEqual([], mnesia:dirty_index_read(
        group_message_deliveries, <<"goutsider">>, 3)),
    {ok, [PublicPending]} = chat_db:pending_public_group_deliveries(
        <<"goutsider">>, OutsiderDevice, 20, undefined),
    ?assertEqual(PublicId, maps:get(message_id, PublicPending)),
    ?assertEqual(PublicSeq, maps:get(delivery_seq, PublicPending)),
    ?assertEqual(<<"group">>, maps:get(room, PublicPending)),
    ?assertEqual(ok, chat_db:ack_public_group_delivery(
        <<"goutsider">>, OutsiderDevice, PublicSeq, base64:decode(PublicId))),
    ?assertEqual({ok, []}, chat_db:pending_public_group_deliveries(
        <<"goutsider">>, OutsiderDevice, 20, undefined)).


public_group_single_copy_selective_ack_case() ->
    {ok, <<"pubowner">>, _} =
        chat_db:register(<<"pubowner">>, <<"secret123">>, <<"Public Owner">>),
    {ok, <<"pubreader">>, _} =
        chat_db:register(<<"pubreader">>, <<"secret123">>, <<"Public Reader">>),
    {ok, <<"puboffline">>, _} =
        chat_db:register(<<"puboffline">>, <<"secret123">>, <<"Public Offline">>),
    OwnerDevice = <<"public-owner-device">>,
    ReaderDevice = <<"public-reader-device">>,
    ReaderDevice2 = <<"public-reader-device-2">>,
    ?assertEqual(ok, chat_db:register_device(<<"pubowner">>, OwnerDevice)),
    ?assertEqual(ok, chat_db:register_device(<<"pubreader">>, ReaderDevice)),
    ?assertEqual(ok, chat_db:register_device(<<"pubreader">>, ReaderDevice2)),
    {ok, _Ts1, Id1, Seq1} = chat_db:save_group_message(
        <<"pubowner">>, OwnerDevice, <<"__group__">>, <<"public one">>),
    {ok, _Ts2, Id2, Seq2} = chat_db:save_group_message(
        <<"pubowner">>, OwnerDevice, <<"__group__">>, <<"public two">>),
    ?assertEqual(Seq1 + 1, Seq2),
    %% Each device has an independent cursor for the same account.
    {ok, Device2Initial} = chat_db:pending_public_group_deliveries(
        <<"pubreader">>, ReaderDevice2, 20, undefined),
    ?assertEqual([Id1, Id2],
        [maps:get(message_id, M) || M <- Device2Initial]),
    %% A mismatched sequence/message pair must never advance the cursor.
    ?assertEqual({error, invalid_public_group_ack},
        chat_db:ack_public_group_delivery(
            <<"pubreader">>, ReaderDevice, Seq1, base64:decode(Id2))),
    %% A device can ACK a later message first without advancing past the gap.
    ?assertEqual(ok, chat_db:ack_public_group_delivery(
        <<"pubreader">>, ReaderDevice, Seq2, base64:decode(Id2))),
    {ok, [OnlyFirst]} = chat_db:pending_public_group_deliveries(
        <<"pubreader">>, ReaderDevice, 20, undefined),
    ?assertEqual(Id1, maps:get(message_id, OnlyFirst)),
    ?assertEqual(ok, chat_db:ack_public_group_delivery(
        <<"pubreader">>, ReaderDevice, Seq1, base64:decode(Id1))),
    ?assertEqual({ok, []}, chat_db:pending_public_group_deliveries(
        <<"pubreader">>, ReaderDevice, 20, undefined)),
    %% ACKs on the first device must not move the second device's cursor.
    {ok, Device2StillPending} = chat_db:pending_public_group_deliveries(
        <<"pubreader">>, ReaderDevice2, 20, undefined),
    ?assertEqual([Id1, Id2],
        [maps:get(message_id, M) || M <- Device2StillPending]),
    ?assertEqual(ok, chat_db:ack_public_group_delivery(
        <<"pubreader">>, ReaderDevice2, Seq2, base64:decode(Id2))),
    {ok, Device2Gap} = chat_db:pending_public_group_deliveries(
        <<"pubreader">>, ReaderDevice2, 20, undefined),
    ?assertEqual([Id1], [maps:get(message_id, M) || M <- Device2Gap]),
    ?assertEqual(ok, chat_db:ack_public_group_delivery(
        <<"pubreader">>, ReaderDevice2, Seq1, base64:decode(Id1))),
    ?assertEqual({ok, []}, chat_db:pending_public_group_deliveries(
        <<"pubreader">>, ReaderDevice2, 20, undefined)),
    %% Older clients omit delivery_seq; the indexed message-id fallback ACKs it.
    {ok, _TsLegacyAck, LegacyAckId, _SeqLegacyAck} = chat_db:save_group_message(
        <<"pubowner">>, OwnerDevice, <<"__group__">>, <<"legacy client ack">>),
    ?assertEqual(ok, chat_db:ack_public_group_delivery_by_id(
        <<"pubreader">>, ReaderDevice, base64:decode(LegacyAckId))),
    ?assertEqual({ok, []}, chat_db:pending_public_group_deliveries(
        <<"pubreader">>, ReaderDevice, 20, undefined)),
    {ok, Device2LegacyPending} = chat_db:pending_public_group_deliveries(
        <<"pubreader">>, ReaderDevice2, 20, undefined),
    ?assertEqual([LegacyAckId],
        [maps:get(message_id, M) || M <- Device2LegacyPending]),
    ?assertEqual(ok, chat_db:ack_public_group_delivery_by_id(
        <<"pubreader">>, ReaderDevice2, base64:decode(LegacyAckId))),
    ?assertEqual({ok, []}, chat_db:pending_public_group_deliveries(
        <<"pubreader">>, ReaderDevice2, 20, undefined)),
    %% The first device of a user who was offline since account creation
    %% inherits the account-level cursor and receives messages sent meanwhile.
    OfflineDevice = <<"public-offline-device">>,
    ?assertEqual(ok, chat_db:register_device(<<"puboffline">>, OfflineDevice)),
    {ok, OfflinePending} = chat_db:pending_public_group_deliveries(
        <<"puboffline">>, OfflineDevice, 20, undefined),
    ?assertEqual([Id1, Id2, LegacyAckId],
        [maps:get(message_id, M) || M <- OfflinePending]),
    %% A device registered after these messages starts at the current tail.
    LateDevice = <<"public-late-device">>,
    ?assertEqual(ok, chat_db:register_device(<<"pubreader">>, LateDevice)),
    {ok, _Ts3, Id3, Seq3} = chat_db:save_group_message(
        <<"pubowner">>, OwnerDevice, <<"__group__">>, <<"public three">>),
    ?assertEqual(Seq2 + 2, Seq3),
    {ok, [OnlyThird]} = chat_db:pending_public_group_deliveries(
        <<"pubreader">>, LateDevice, 20, undefined),
    ?assertEqual(Id3, maps:get(message_id, OnlyThird)),
    %% Sender's current device is implicitly acknowledged and is not redelivered.
    ?assertEqual({ok, []}, chat_db:pending_public_group_deliveries(
        <<"pubowner">>, OwnerDevice, 20, undefined)).

public_group_device_schema_migration_case() ->
    UserId = <<"schemamigrate">>,
    DeviceId = <<"schema-device-123">>,
    MessageId1 = <<16#E1:128>>,
    MessageId2 = <<16#E2:128>>,
    CurrentSeq = case mnesia:dirty_read(schema_migrations, public_group_sequence) of
        [{schema_migrations, public_group_sequence, Value}] -> Value;
        [] -> 0
    end,
    Seq1 = CurrentSeq + 1,
    Seq2 = CurrentSeq + 2,
    mnesia:dirty_write({public_group_messages, Seq1, MessageId1,
                        <<"sender">>, <<"first">>, 1700000005001}),
    mnesia:dirty_write({public_group_messages, Seq2, MessageId2,
                        <<"sender">>, <<"second">>, 1700000005002}),
    Key = {UserId, DeviceId},
    {atomic, ok} = mnesia:transform_table(
        public_group_devices,
        fun({public_group_devices, ExistingKey, ExistingUser,
             ExistingDevice, AckedSeq}) ->
            {public_group_devices, ExistingKey, ExistingUser,
             ExistingDevice, AckedSeq, []}
        end,
        [id, user_id, device_id, acked_seq, acked_gaps]),
    mnesia:dirty_write({public_group_devices, Key, UserId, DeviceId,
                        CurrentSeq, [Seq2]}),
    ok = chat_db:start(),
    ?assertEqual([id, user_id, device_id, acked_seq],
                 mnesia:table_info(public_group_devices, attributes)),
    ?assertEqual(
        [{public_group_ack_gaps, {UserId, DeviceId, Seq2}, UserId, DeviceId, Seq2}],
        mnesia:dirty_read(public_group_ack_gaps, {UserId, DeviceId, Seq2})),
    ?assertEqual(ok, chat_db:ack_public_group_delivery(
        UserId, DeviceId, Seq1, MessageId1)),
    ?assertEqual([], mnesia:dirty_read(
        public_group_ack_gaps, {UserId, DeviceId, Seq2})),
    ?assertEqual({ok, []}, chat_db:pending_public_group_deliveries(
        UserId, DeviceId, 20, undefined)).

cursor_pagination_is_stable_case() ->
    {ok, <<"pagealice">>, _} =
        chat_db:register(<<"pagealice">>, <<"secret123">>, <<"Page Alice">>),
    {ok, <<"pagebob">>, _} =
        chat_db:register(<<"pagebob">>, <<"secret123">>, <<"Page Bob">>),
    ?assertEqual(ok, chat_db:add_friend(<<"pagealice">>, <<"pagebob">>)),
    %% Five messages share one timestamp. The binary ID is the tie-breaker.
    Ts = 1700000000000,
    lists:foreach(
        fun(N) ->
            Id = <<0:120, N:8>>,
            mnesia:dirty_write({messages, Id, <<"pagealice">>, <<"pagebob">>,
                                integer_to_binary(N), Ts}),
            mnesia:dirty_write({
                message_timeline,
                {{direct, <<"pagealice">>, <<"pagebob">>}, Ts, Id},
                Id
            })
        end, lists:seq(1, 5)),
    {ok, First} = chat_db:history_page(
        <<"pagealice">>, <<"pagebob">>, 2, undefined, undefined),
    FirstRows = maps:get(messages, First),
    ?assertEqual(2, length(FirstRows)),
    ?assert(maps:get(has_more, First)),
    Cursor1 = maps:get(next_cursor, First),
    {ok, Second} = chat_db:history_page(
        <<"pagealice">>, <<"pagebob">>, 2,
        maps:get(timestamp, Cursor1),
        base64:decode(maps:get(message_id, Cursor1))),
    SecondRows = maps:get(messages, Second),
    ?assertEqual(2, length(SecondRows)),
    ?assert(maps:get(has_more, Second)),
    Cursor2 = maps:get(next_cursor, Second),
    {ok, Third} = chat_db:history_page(
        <<"pagealice">>, <<"pagebob">>, 2,
        maps:get(timestamp, Cursor2),
        base64:decode(maps:get(message_id, Cursor2))),
    ThirdRows = maps:get(messages, Third),
    ?assertEqual(1, length(ThirdRows)),
    ?assertNot(maps:get(has_more, Third)),
    AllIds = [maps:get(message_id, M)
              || M <- FirstRows ++ SecondRows ++ ThirdRows],
    ?assertEqual(5, length(lists:usort(AllIds))),
    ?assertEqual(5, length(AllIds)),
    ?assertEqual(null, maps:get(next_cursor, Third)).

message_timeline_backfill_case() ->
    {ok, <<"migratealice">>, _} =
        chat_db:register(<<"migratealice">>, <<"secret123">>, <<"Migrate Alice">>),
    {ok, <<"migratebob">>, _} =
        chat_db:register(<<"migratebob">>, <<"secret123">>, <<"Migrate Bob">>),
    ?assertEqual(ok, chat_db:add_friend(<<"migratealice">>, <<"migratebob">>)),
    Ts = 1700000001000,
    DirectConversation = {direct, <<"migratealice">>, <<"migratebob">>},
    DirectId1 = <<1:128>>,
    DirectId2 = <<2:128>>,
    mnesia:dirty_write({messages, DirectId1, <<"migratebob">>,
                        <<"migratealice">>, <<"legacy reply">>, Ts}),
    mnesia:dirty_write({messages, DirectId2, <<"migratealice">>,
                        <<"migratebob">>, <<"legacy message">>, Ts + 1}),
    mnesia:dirty_delete(message_timeline, {DirectConversation, Ts, DirectId1}),
    mnesia:dirty_delete(message_timeline, {DirectConversation, Ts + 1, DirectId2}),
    PublicId = <<3:128>>,
    PublicTs = Ts + 2,
    mnesia:dirty_write({messages, PublicId, <<"migratealice">>,
                        <<"__group__">>, <<"legacy public">>, PublicTs}),
    mnesia:dirty_delete(
        message_timeline, {{public_lobby}, PublicTs, PublicId}),
    mnesia:dirty_delete(schema_migrations, message_timeline_v1),
    %% Re-running start simulates upgrading an existing database.
    ok = chat_db:start(),
    {ok, DirectPage} = chat_db:history_page(
        <<"migratealice">>, <<"migratebob">>, 100, undefined, undefined),
    DirectMessages = maps:get(messages, DirectPage),
    ?assertEqual(2, length(DirectMessages)),
    ?assertEqual(
        [<<"migratebob">>, <<"migratealice">>],
        [maps:get(from_id, M) || M <- DirectMessages]),
    {ok, PublicPage} = chat_db:history_page(
        <<"migratealice">>, <<"__group__">>, 100, undefined, undefined),
    ?assert(lists:any(
        fun(M) -> maps:get(message, M) =:= <<"legacy public">> end,
        maps:get(messages, PublicPage))).

attachment_index_backfill_case() ->
    {ok, <<"attachalice">>, _} =
        chat_db:register(<<"attachalice">>, <<"secret123">>, <<"Attach Alice">>),
    {ok, <<"attachbob">>, _} =
        chat_db:register(<<"attachbob">>, <<"secret123">>, <<"Attach Bob">>),
    {ok, <<"attachcarol">>, _} =
        chat_db:register(<<"attachcarol">>, <<"secret123">>, <<"Attach Carol">>),
    ?assertEqual(ok, chat_db:add_friend(<<"attachalice">>, <<"attachbob">>)),
    FileName = <<"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee.jpg">>,
    MessageId = <<999:128>>,
    Timestamp = 1700000002000,
    mnesia:dirty_write({
        messages, MessageId, <<"attachalice">>, <<"attachbob">>,
        <<"[img]/files/", FileName/binary>>, Timestamp
    }),
    %% Simulate a v1 database where attachment references were not indexed.
    mnesia:dirty_delete(message_attachments, {FileName, MessageId}),
    mnesia:dirty_delete(schema_migrations, message_attachments_v1),
    ok = chat_db:start(),
    ?assertEqual(
        [{message_attachments, {FileName, MessageId}, FileName, MessageId}],
        mnesia:dirty_index_read(message_attachments, FileName, 3)),
    ?assert(chat_db:can_access_attachment(<<"attachalice">>, FileName)),
    ?assert(chat_db:can_access_attachment(<<"attachbob">>, FileName)),
    ?assertNot(chat_db:can_access_attachment(<<"attachcarol">>, FileName)).

history_page_performance_smoke_case() ->
    {ok, <<"benchuser">>, _} =
        chat_db:register(<<"benchuser">>, <<"secret123">>, <<"Bench User">>),
    {ok, <<"benchpeer">>, _} =
        chat_db:register(<<"benchpeer">>, <<"secret123">>, <<"Bench Peer">>),
    ?assertEqual(ok, chat_db:add_friend(<<"benchuser">>, <<"benchpeer">>)),
    %% Isolated EUnit Mnesia schema only: never run this against production data.
    Count = 100000,
    lists:foreach(
        fun(N) ->
            Id = <<N:128>>,
            Timestamp = 1800000000000 + N,
            mnesia:dirty_write({
                messages, Id, <<"benchuser">>, <<"benchpeer">>,
                <<"benchmark-message">>, Timestamp
            }),
            mnesia:dirty_write({
                message_timeline,
                {{direct, <<"benchpeer">>, <<"benchuser">>}, Timestamp, Id},
                Id
            })
        end, lists:seq(1, Count)),
    {NewestMicros, {ok, NewestPage}} = timer:tc(fun() ->
        chat_db:history_page(
            <<"benchuser">>, <<"benchpeer">>, 100, undefined, undefined)
    end),
    ?assertEqual(100, length(maps:get(messages, NewestPage))),
    ?assert(maps:get(has_more, NewestPage)),
    Cursor = maps:get(next_cursor, NewestPage),
    {OlderMicros, {ok, OlderPage}} = timer:tc(fun() ->
        chat_db:history_page(
            <<"benchuser">>, <<"benchpeer">>, 100,
            maps:get(timestamp, Cursor),
            base64:decode(maps:get(message_id, Cursor)))
    end),
    ?assertEqual(100, length(maps:get(messages, OlderPage))),
    NewestIds = [maps:get(message_id, M) || M <- maps:get(messages, NewestPage)],
    OlderIds = [maps:get(message_id, M) || M <- maps:get(messages, OlderPage)],
    ?assertEqual([], ordsets:intersection(ordsets:from_list(NewestIds),
                                         ordsets:from_list(OlderIds))),
    logger:notice(
        "[BENCH] history_page rows=~p page_size=100 newest_ms=~.3f older_ms=~.3f",
        [Count, NewestMicros / 1000, OlderMicros / 1000]).

group_delivery_timeline_backfill_case() ->
    {ok, <<"timelineuser">>, _} =
        chat_db:register(<<"timelineuser">>, <<"secret123">>, <<"Timeline User">>),
    MessageId = <<16#AB:128>>,
    Timestamp = 1700000003000,
    DeliveryKey = {<<"timelineuser">>, <<"legacy_device">>, MessageId},
    mnesia:dirty_write({
        messages, MessageId, <<"timelineuser">>, <<"__group__">>,
        <<"legacy public delivery">>, Timestamp
    }),
    mnesia:dirty_write({
        group_message_deliveries, DeliveryKey, <<"timelineuser">>,
        <<"legacy_device">>, MessageId, <<"group">>, <<"__group__">>, Timestamp
    }),
    mnesia:dirty_delete(
        group_delivery_timeline,
        {<<"timelineuser">>, <<"legacy_device">>, Timestamp, MessageId}),
    mnesia:dirty_delete(schema_migrations, group_delivery_timeline_v1),
    ok = chat_db:start(),
    ?assertEqual(
        [{group_delivery_timeline,
          {<<"timelineuser">>, <<"legacy_device">>, Timestamp, MessageId},
          DeliveryKey}],
        mnesia:dirty_read(
            group_delivery_timeline,
            {<<"timelineuser">>, <<"legacy_device">>, Timestamp, MessageId})),
    ?assertMatch({ok, [_]}, chat_db:pending_group_deliveries(
        <<"timelineuser">>, <<"legacy_device">>, 10, undefined, undefined)),
    ?assertEqual(ok, chat_db:ack_group_delivery(
        <<"timelineuser">>, <<"legacy_device">>, MessageId)),
    ?assertEqual([], mnesia:dirty_read(
        group_delivery_timeline,
        {<<"timelineuser">>, <<"legacy_device">>, Timestamp, MessageId})).

secondary_indexes_exist_case() ->
    ?assertEqual(ordered_set, mnesia:table_info(message_timeline, type)),
    ?assertEqual(ordered_set, mnesia:table_info(group_delivery_timeline, type)),
    ?assertEqual(ordered_set, mnesia:table_info(public_group_messages, type)),
    ?assertEqual(ordered_set, mnesia:table_info(public_group_ack_gaps, type)),
    ?assert(lists:member(3, mnesia:table_info(public_group_ack_gaps, index))),
    MessageIndexes = mnesia:table_info(messages, index),
    FriendIndexes = mnesia:table_info(friends, index),
    GroupMemberIndexes = mnesia:table_info(group_members, index),
    AttachmentIndexes = mnesia:table_info(message_attachments, index),
    DeliveryIndexes = mnesia:table_info(message_deliveries, index),
    ?assert(lists:member(3, DeliveryIndexes)),
    ?assert(lists:member(3, AttachmentIndexes)),
    ?assert(lists:member(3, MessageIndexes)),
    ?assert(lists:member(4, MessageIndexes)),
    ?assert(lists:member(3, FriendIndexes)),
    ?assert(lists:member(4, GroupMemberIndexes)).


%% Build a database using the exact v1 table layouts, then start v2 against
%% that on-disk schema. This is intentionally separate from the fresh-schema
%% tests above: it exercises real table reuse and legacy-row backfills.
legacy_v1_database_upgrade_case() ->
    {ok, Dir} = application:get_env(mnesia, dir),
    ok = application:stop(mnesia),
    _ = mnesia:delete_schema([node()]),
    ok = file:del_dir_r(Dir),
    ok = filelib:ensure_dir(filename:join(Dir, "placeholder")),
    ok = mnesia:create_schema([node()]),
    {ok, _} = application:ensure_all_started(mnesia),

    create_v1_table(users, [id, username, password_hash, nickname]),
    create_v1_table(tokens, [token, user_id, created_at]),
    create_v1_table(friends, [id, user_id, friend_id, created_at]),
    create_v1_table(messages, [id, from_id, to_id, content, timestamp]),
    ok = mnesia:wait_for_tables([users, tokens, friends, messages], 30000),

    Alice = <<"v1alice">>,
    Bob = <<"v1bob">>,
    Password = <<"legacy-v1-password">>,
    LegacyHash = crypto:hash(sha256, Password),
    Now = erlang:system_time(millisecond),
    Token = <<"v1-existing-session-token">>,
    DirectId = <<16#A1:128>>,
    PublicId = <<16#B2:128>>,
    FileName = <<"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee.jpg">>,
    DirectAt = Now - 2000,
    PublicAt = Now - 1000,
    {atomic, ok} = mnesia:transaction(fun() ->
        mnesia:write({users, Alice, Alice, LegacyHash, <<"V1 Alice">>}),
        mnesia:write({users, Bob, Bob, crypto:hash(sha256, <<"bob-password">>),
                      <<"V1 Bob">>}),
        mnesia:write({tokens, Token, Alice, Now}),
        mnesia:write({friends, {Alice, Bob}, Alice, Bob, Now}),
        mnesia:write({friends, {Bob, Alice}, Bob, Alice, Now}),
        mnesia:write({messages, DirectId, Alice, Bob,
                      <<"[img]/files/", FileName/binary>>, DirectAt}),
        mnesia:write({messages, PublicId, Bob, <<"__group__">>,
                      <<"legacy public lobby message">>, PublicAt}),
        ok
    end),

    %% Start the current application DB layer over the v1 tables.
    ok = chat_db:start(),

    ?assertEqual({ok, Alice}, chat_db:authenticate(Token)),
    ?assert(chat_db:are_friends(Alice, Bob)),
    ?assert(chat_db:are_friends(Bob, Alice)),
    ?assert(chat_db:can_access_attachment(Alice, FileName)),
    ?assert(chat_db:can_access_attachment(Bob, FileName)),
    ?assertNot(chat_db:can_access_attachment(<<"v1outsider">>, FileName)),

    {ok, Alice, <<"V1 Alice">>, _NewToken} = chat_db:login(Alice, Password),
    [{users, Alice, Alice, UpgradedHash, <<"V1 Alice">>}] =
        mnesia:dirty_read(users, Alice),
    ?assertMatch(<<"pbkdf2_sha256$", _/binary>>, UpgradedHash),

    {ok, DirectPage} = chat_db:history_page(Alice, Bob, 20, undefined, undefined),
    ?assertEqual(1, length(maps:get(messages, DirectPage))),
    [DirectMessage] = maps:get(messages, DirectPage),
    ?assertEqual(base64:encode(DirectId), maps:get(message_id, DirectMessage)),
    {ok, PublicPage} = chat_db:history_page(
        Alice, <<"__group__">>, 20, undefined, undefined),
    ?assert(lists:any(
        fun(Message) ->
            maps:get(message, Message) =:= <<"legacy public lobby message">>
        end, maps:get(messages, PublicPage))),

    %% A second start must be idempotent and preserve the migrated rows.
    ok = chat_db:start(),
    ?assert(chat_db:are_friends(Alice, Bob)),
    ?assert(chat_db:can_access_attachment(Alice, FileName)),
    {ok, RecheckedPage} = chat_db:history_page(
        Alice, Bob, 20, undefined, undefined),
    ?assertEqual(1, length(maps:get(messages, RecheckedPage))).

create_v1_table(Table, Attributes) ->
    case mnesia:create_table(Table, [
        {attributes, Attributes},
        {disc_copies, [node()]}
    ]) of
        {atomic, ok} -> ok;
        {aborted, Reason} -> erlang:error({create_v1_fixture_table_failed, Table, Reason})
    end.
