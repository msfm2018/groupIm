-module(http_api_integration_tests).

-include_lib("eunit/include/eunit.hrl").

http_register_login_logout_test_() ->
    {timeout, 30, {setup, fun setup/0, fun cleanup/1,
                   fun(State) -> fun() -> http_register_login_logout(State) end end}}.

setup() ->
    PreviousMnesiaDir = application:get_env(mnesia, dir),
    PreviousPort = application:get_env(imdemo, http_port),
    PreviousCorsOrigins = application:get_env(imdemo, cors_allowed_origins),
    PreviousUploadDir = application:get_env(imdemo, upload_dir),
    PreviousUploadQuota = application:get_env(imdemo, upload_user_quota_bytes),
    PreviousGlobalQuota = application:get_env(imdemo, global_upload_quota_bytes),
    UploadDir = filename:join(
        "/tmp",
        "groupim_http_upload_" ++ integer_to_list(erlang:unique_integer([positive]))
    ),
    ok = filelib:ensure_dir(filename:join(UploadDir, "placeholder")),
    _ = application:stop(mnesia),
    Dir = filename:join(
        "/tmp",
        "groupim_http_eunit_" ++ integer_to_list(erlang:unique_integer([positive]))
    ),
    ok = filelib:ensure_dir(filename:join(Dir, "placeholder")),
    ok = application:set_env(mnesia, dir, Dir),
    ok = application:set_env(imdemo, http_port, 0),
    ok = application:set_env(imdemo, cors_allowed_origins, [<<"https://client.example">>]),
    ok = application:set_env(imdemo, upload_dir, UploadDir),
    ok = chat_db:start(),
    {ok, StartedApps} = application:ensure_all_started(inets),
    {ok, CowboyApps} = application:ensure_all_started(cowboy),
    {ok, Sup} = imdemo_sup:start_link(),
    unlink(Sup),
    {{_, _, _, _}, Port} = ranch:get_addr(http_listener),
    #{dir => Dir, port => Port, upload_dir => UploadDir, supervisor => Sup,
      started_apps => StartedApps ++ CowboyApps,
      previous_mnesia_dir => PreviousMnesiaDir,
      previous_port => PreviousPort,
      previous_cors_origins => PreviousCorsOrigins,
      previous_upload_dir => PreviousUploadDir,
      previous_upload_quota => PreviousUploadQuota,
      previous_global_quota => PreviousGlobalQuota}.

cleanup(#{dir := Dir, supervisor := Sup, started_apps := StartedApps,
          previous_mnesia_dir := PreviousMnesiaDir,
          previous_port := PreviousPort,
          previous_cors_origins := PreviousCorsOrigins,
          upload_dir := UploadDir,
          previous_upload_dir := PreviousUploadDir,
          previous_upload_quota := PreviousUploadQuota,
          previous_global_quota := PreviousGlobalQuota}) ->
    _ = catch supervisor:terminate_child(Sup, http_listener),
    _ = catch supervisor:terminate_child(Sup, pg),
    _ = catch gen_server:stop(Sup, normal, 15000),
    lists:foreach(fun(App) -> application:stop(App) end,
                  lists:reverse(StartedApps)),
    _ = application:stop(mnesia),
    _ = mnesia:delete_schema([node()]),
    _ = file:del_dir_r(Dir),
    _ = file:del_dir_r(UploadDir),
    restore_env(mnesia, dir, PreviousMnesiaDir),
    restore_env(imdemo, http_port, PreviousPort),
    restore_env(imdemo, cors_allowed_origins, PreviousCorsOrigins),
    restore_env(imdemo, upload_dir, PreviousUploadDir),
    restore_env(imdemo, upload_user_quota_bytes, PreviousUploadQuota),
    restore_env(imdemo, global_upload_quota_bytes, PreviousGlobalQuota),
    ok.

restore_env(App, Key, {ok, Value}) -> application:set_env(App, Key, Value);
restore_env(App, Key, undefined) -> application:unset_env(App, Key).

http_register_login_logout(#{port := Port, upload_dir := UploadDir}) ->
    OversizedBody = binary:copy(<<"x">>, 16385),
    {ok, {{_, 413, _}, _, _}} =
        httpc:request(post,
            {url(Port, "/login"), [], "application/json", OversizedBody},
            [{timeout, 5000}], [{body_format, binary}]),
    {ok, {{_, 413, _}, _, _}} =
        httpc:request(post,
            {url(Port, "/register"), [], "application/json", OversizedBody},
            [{timeout, 5000}], [{body_format, binary}]),
    {ok, {{_, 204, _}, AllowedHeaders, _}} =
        httpc:request(options,
            {url(Port, "/register"), [{"origin", "https://client.example"}]},
            [{timeout, 5000}], [{body_format, binary}]),
    ?assertEqual("https://client.example",
        proplists:get_value("access-control-allow-origin", AllowedHeaders)),
    {ok, {{_, 403, _}, DeniedHeaders, _}} =
        httpc:request(options,
            {url(Port, "/register"), [{"origin", "https://attacker.example"}]},
            [{timeout, 5000}], [{body_format, binary}]),
    ?assertEqual(undefined,
        proplists:get_value("access-control-allow-origin", DeniedHeaders)),
    {ok, {{_, 403, _}, _, _}} =
        httpc:request(post,
            {url(Port, "/register"),
             [{"origin", "https://attacker.example"}],
             "application/json", <<"{}">>},
            [{timeout, 5000}], [{body_format, binary}]),
    Suffix = integer_to_binary(erlang:unique_integer([positive])),
    Username = <<"httpuser", Suffix/binary>>,
    Password = <<"integration-secret-123">>,
    RegisterBody = jsx:encode(#{
        <<"username">> => Username,
        <<"password">> => Password,
        <<"nickname">> => <<"HTTP Integration">>
    }),
    {ok, {{_, 201, _}, _, RegisterResponse}} =
        httpc:request(post,
            {url(Port, "/register"), [], "application/json", RegisterBody},
            [{timeout, 5000}], [{body_format, binary}]),
    RegisterData = jsx:decode(RegisterResponse, [return_maps]),
    ?assertEqual(0, maps:get(<<"code">>, RegisterData)),

    LoginBody = jsx:encode(#{
        <<"username">> => Username,
        <<"password">> => Password
    }),
    {ok, {{_, 200, _}, _, LoginResponse}} =
        httpc:request(post,
            {url(Port, "/login"), [], "application/json", LoginBody},
            [{timeout, 5000}], [{body_format, binary}]),
    LoginData = jsx:decode(LoginResponse, [return_maps]),
    ?assertEqual(0, maps:get(<<"code">>, LoginData)),
    Token = maps:get(<<"token">>, LoginData),
    ?assertMatch({ok, _}, chat_db:authenticate(Token)),

    %% Exercise a real multipart upload, file-system persistence, authenticated
    %% download, Range/HEAD handling, and authorization revocation.
    FileBytes = <<16#FF, 16#D8, 16#FF, 0>>,
    Boundary = <<"groupim-upload-boundary">>,
    MultipartBody = <<
        "--", Boundary/binary, "\r\n",
        "Content-Disposition: form-data; name=\"file\"; filename=\"probe.jpg\"\r\n",
        "Content-Type: image/jpeg\r\n\r\n",
        FileBytes/binary,
        "\r\n--", Boundary/binary, "--\r\n"
    >>,
    MultipartType = "multipart/form-data; boundary=" ++ binary_to_list(Boundary),
    {ok, {{_, 401, _}, _, _}} =
        httpc:request(post,
            {url(Port, "/upload"), [], MultipartType, MultipartBody},
            [{timeout, 5000}], [{body_format, binary}]),
    {ok, {{_, 200, _}, _, UploadResponse}} =
        httpc:request(post,
            {url(Port, "/upload"),
             [{"authorization", "Bearer " ++ binary_to_list(Token)}],
             MultipartType, MultipartBody},
            [{timeout, 5000}], [{body_format, binary}]),
    UploadData = jsx:decode(UploadResponse, [return_maps]),
    UploadUrl = maps:get(<<"url">>, UploadData),
    <<"/files/", FileName/binary>> = UploadUrl,
    ?assertEqual(FileBytes,
        begin
            {ok, SavedBytes} = file:read_file(
                filename:join(UploadDir, binary_to_list(FileName))),
            SavedBytes
        end),
    InvalidMultipartBody = <<
        "--", Boundary/binary, "\r\n",
        "Content-Disposition: form-data; name=\"file\"; filename=\"invalid.jpg\"\r\n",
        "Content-Type: image/jpeg\r\n\r\n",
        "not-a-jpeg",
        "\r\n--", Boundary/binary, "--\r\n"
    >>,
    {ok, {{_, 415, _}, _, _}} =
        httpc:request(post,
            {url(Port, "/upload"),
             [{"authorization", "Bearer " ++ binary_to_list(Token)}],
             MultipartType, InvalidMultipartBody},
            [{timeout, 5000}], [{body_format, binary}]),
    {ok, StoredFiles} = file:list_dir(UploadDir),
    ?assertEqual([binary_to_list(FileName)], StoredFiles),
    %% The first four-byte upload now consumes the entire test quota.
    ok = application:set_env(imdemo, upload_user_quota_bytes, 4),
    {ok, {{_, 413, _}, _, _}} =
        httpc:request(post,
            {url(Port, "/upload"),
             [{"authorization", "Bearer " ++ binary_to_list(Token)}],
             MultipartType, MultipartBody},
            [{timeout, 5000}], [{body_format, binary}]),
    {ok, FilesAfterQuotaRejection} = file:list_dir(UploadDir),
    ?assertEqual([binary_to_list(FileName)], FilesAfterQuotaRejection),
    %% A full global storage quota is distinguished from a per-user quota.
    ok = application:set_env(imdemo, upload_user_quota_bytes, 100),
    ok = application:set_env(imdemo, global_upload_quota_bytes, 4),
    {ok, {{_, 507, _}, _, _}} =
        httpc:request(post,
            {url(Port, "/upload"),
             [{"authorization", "Bearer " ++ binary_to_list(Token)}],
             MultipartType, MultipartBody},
            [{timeout, 5000}], [{body_format, binary}]),
    {ok, FilesAfterGlobalQuotaRejection} = file:list_dir(UploadDir),
    ?assertEqual([binary_to_list(FileName)], FilesAfterGlobalQuotaRejection),
    ok = application:set_env(imdemo, global_upload_quota_bytes, 100),
    FileUrl = url(Port, binary_to_list(UploadUrl)),
    {ok, {{_, 404, _}, _, _}} =
        httpc:request(get, {FileUrl, []}, [{timeout, 5000}], [{body_format, binary}]),

    RecipientUsername = <<"recipient", Suffix/binary>>,
    {ok, RecipientUsername, _} =
        chat_db:register(RecipientUsername, Password, <<"Upload Recipient">>),
    {ok, _OtherUserId, _OtherNickname, RecipientToken} =
        chat_db:login(RecipientUsername, Password),
    {ok, <<"uploadoutsider">>, _} =
        chat_db:register(<<"uploadoutsider">>, Password, <<"Upload Outsider">>),
    {ok, _OutsiderId, _OutsiderNickname, OutsiderToken} =
        chat_db:login(<<"uploadoutsider">>, Password),
    ?assertEqual(ok, chat_db:add_friend(Username, RecipientUsername)),
    {ok, _} = chat_db:save_message(
        Username, RecipientUsername, <<"[img]/files/", FileName/binary>>),

    %% A second unreferenced upload is reclaimed after the orphan TTL.
    ok = application:set_env(imdemo, upload_user_quota_bytes, 100),
    {ok, {{_, 200, _}, _, OrphanUploadResponse}} =
        httpc:request(post,
            {url(Port, "/upload"),
             [{"authorization", "Bearer " ++ binary_to_list(Token)}],
             MultipartType, MultipartBody},
            [{timeout, 5000}], [{body_format, binary}]),
    OrphanData = jsx:decode(OrphanUploadResponse, [return_maps]),
    OrphanUrl = maps:get(<<"url">>, OrphanData),
    <<"/files/", OrphanFileName/binary>> = OrphanUrl,
    OrphanPath = filename:join(UploadDir, binary_to_list(OrphanFileName)),
    ?assertMatch({ok, _}, file:read_file(OrphanPath)),
    ?assertEqual(ok, upload_handler:cleanup_orphan_uploads(0)),
    ?assertEqual({error, enoent}, file:read_file(OrphanPath)),
    {ok, FilesAfterOrphanCleanup} = file:list_dir(UploadDir),
    ?assertEqual([binary_to_list(FileName)], FilesAfterOrphanCleanup),

    %% A crash-recovery pass removes partial files and releases reservations.
    PartialFileName = <<"99999999999999999999999999999999.jpg">>,
    PartialPath = filename:join(UploadDir, binary_to_list(PartialFileName)),
    ?assertEqual(ok, chat_db:begin_upload(Username, PartialFileName)),
    ?assertEqual(ok, chat_db:reserve_upload_bytes(Username, PartialFileName, 10)),
    ?assertEqual(ok, file:write_file(PartialPath, <<"partial">>)),
    ?assertEqual(ok, upload_handler:recover_interrupted_uploads()),
    ?assertEqual({error, enoent}, file:read_file(PartialPath)),
    ?assertEqual([], mnesia:dirty_read(upload_reservations, PartialFileName)),

    AuthHeaders = [{"authorization", "Bearer " ++ binary_to_list(Token)}],
    {ok, {{_, 200, _}, _, DownloadBytes}} =
        httpc:request(get, {FileUrl, AuthHeaders},
            [{timeout, 5000}], [{body_format, binary}]),
    ?assertEqual(FileBytes, DownloadBytes),
    OutsiderHeaders = [{"authorization", "Bearer " ++ binary_to_list(OutsiderToken)}],
    {ok, {{_, 404, _}, _, _}} =
        httpc:request(get, {FileUrl, OutsiderHeaders},
            [{timeout, 5000}], [{body_format, binary}]),
    {ok, {{_, 200, _}, _, _}} =
        httpc:request(head, {FileUrl, AuthHeaders},
            [{timeout, 5000}], [{body_format, binary}]),
    {ok, {{_, 206, _}, RangeHeaders, RangeBytes}} =
        httpc:request(get,
            {FileUrl, AuthHeaders ++ [{"range", "bytes=0-1"}]},
            [{timeout, 5000}], [{body_format, binary}]),
    ?assertEqual(<<16#FF, 16#D8>>, RangeBytes),
    ?assertNotEqual(undefined, proplists:get_value("content-range", RangeHeaders)),
    {ok, {{_, 416, _}, _, _}} =
        httpc:request(get,
            {FileUrl, AuthHeaders ++ [{"range", "bytes=99-100"}]},
            [{timeout, 5000}], [{body_format, binary}]),
    OtherAuthHeaders = [{"authorization", "Bearer " ++ binary_to_list(RecipientToken)}],
    {ok, {{_, 200, _}, _, OtherDownloadBytes}} =
        httpc:request(get, {FileUrl, OtherAuthHeaders},
            [{timeout, 5000}], [{body_format, binary}]),
    ?assertEqual(FileBytes, OtherDownloadBytes),
    ?assertEqual(ok, chat_db:remove_friend(Username, RecipientUsername)),
    {ok, {{_, 404, _}, _, _}} =
        httpc:request(get, {FileUrl, OtherAuthHeaders},
            [{timeout, 5000}], [{body_format, binary}]),

    {ok, LiveSocket, WelcomeResponse} = open_authenticated_websocket(Port, Token),
    ?assertMatch({_, _}, binary:match(WelcomeResponse, <<"welcome">>)),

    {ok, {{_, 200, _}, _, LogoutResponse}} =
        httpc:request(post,
            {url(Port, "/logout"),
             [{"authorization", "Bearer " ++ binary_to_list(Token)}],
             "application/json", <<>>},
            [{timeout, 5000}], [{body_format, binary}]),
    LogoutData = jsx:decode(LogoutResponse, [return_maps]),
    ?assertEqual(0, maps:get(<<"code">>, LogoutData)),
    ?assertEqual({error, invalid_token}, chat_db:authenticate(Token)),
    %% Revoking a token must also terminate an already-authenticated socket
    %% when that socket next attempts a business frame.
    assert_websocket_connection_revoked(LiveSocket),
    ok = gen_tcp:close(LiveSocket),
    assert_websocket_auth_result(Port, Token, <<"Token">>),

    WrongLoginRequest = fun() ->
        httpc:request(post,
            {url(Port, "/login"),
             [], "application/json",
             jsx:encode(#{<<"username">> => Username,
                          <<"password">> => <<"wrong-password">>})},
            [{timeout, 5000}], [{body_format, binary}])
    end,
    lists:foreach(
        fun(_) ->
            {ok, {{_, 401, _}, _, _}} = WrongLoginRequest()
        end,
        lists:seq(1, 5)),
    {ok, {{_, 429, _}, RateHeaders, RateResponse}} = WrongLoginRequest(),
    ?assertMatch({_, _}, binary:match(RateResponse, <<"retry_after">>)),
    ?assertNotEqual(undefined, proplists:get_value("retry-after", RateHeaders)),

    %% The same account remains usable from a different source IP, and one
    %% account's failures do not lock other accounts behind the same IP.
    ?assertEqual(ok, login_rate_limiter:allow_attempt({203, 0, 113, 10}, <<"sharedname">>)),
    ?assertEqual(ok, login_rate_limiter:allow_attempt({203, 0, 113, 11}, <<"sharedname">>)),
    ?assertEqual(ok, login_rate_limiter:allow_attempt({203, 0, 113, 10}, <<"othername">>)),

    OtherUsername = << "otheruser", Suffix/binary >>,
    OtherRegisterBody = jsx:encode(#{
        <<"username">> => OtherUsername,
        <<"password">> => Password,
        <<"nickname">> => <<"Other HTTP User">>
    }),
    {ok, {{_, 201, _}, _, _}} =
        httpc:request(post,
            {url(Port, "/register"), [], "application/json", OtherRegisterBody},
            [{timeout, 5000}], [{body_format, binary}]),
    OtherLoginBody = jsx:encode(#{
        <<"username">> => OtherUsername,
        <<"password">> => Password
    }),
    {ok, {{_, 200, _}, _, _}} =
        httpc:request(post,
            {url(Port, "/login"), [], "application/json", OtherLoginBody},
            [{timeout, 5000}], [{body_format, binary}]),

    %% The oversized registration request and the two successful account
    %% creations above count toward the per-source registration window.
    InvalidRegisterBody = <<"not-json">>,
    lists:foreach(
        fun(_) ->
            {ok, {{_, 400, _}, _, _}} =
                httpc:request(post,
                    {url(Port, "/register"), [], "application/json",
                     InvalidRegisterBody},
                    [{timeout, 5000}], [{body_format, binary}])
        end,
        lists:seq(1, 2)),
    {ok, {{_, 429, _}, RegistrationRateHeaders, _}} =
        httpc:request(post,
            {url(Port, "/register"), [], "application/json", InvalidRegisterBody},
            [{timeout, 5000}], [{body_format, binary}]),
    ?assertNotEqual(undefined,
        proplists:get_value("retry-after", RegistrationRateHeaders)),

    %% Exhaust the source-IP/account upload bucket and verify the HTTP handler
    %% rejects the next upload before creating another file.
    lists:foreach(
        fun(_) ->
            ?assertEqual(ok,
                upload_rate_limiter:allow_attempt({127, 0, 0, 1}, RecipientUsername))
        end,
        lists:seq(1, 10)),
    {ok, {{_, 429, _}, UploadRateHeaders, _}} =
        httpc:request(post,
            {url(Port, "/upload"),
             [{"authorization", "Bearer " ++ binary_to_list(RecipientToken)}],
             MultipartType, MultipartBody},
            [{timeout, 5000}], [{body_format, binary}]),
    ?assertNotEqual(undefined,
        proplists:get_value("retry-after", UploadRateHeaders)),
    {ok, FilesAfterUploadRateLimit} = file:list_dir(UploadDir),
    ?assertEqual([binary_to_list(FileName)], FilesAfterUploadRateLimit),
    ?assertEqual(ok,
        upload_rate_limiter:allow_attempt({127, 0, 0, 1}, OtherUsername)),
    ?assertEqual(ok,
        upload_rate_limiter:allow_attempt({203, 0, 113, 77}, RecipientUsername)),
    assert_websocket_origin_rejected(Port),
    ok.

assert_websocket_origin_rejected(Port) ->
    {ok, Socket} = gen_tcp:connect(
        {127, 0, 0, 1}, Port, [binary, {active, false}], 5000),
    Request = [
        "GET /ws HTTP/1.1\r\n",
        "Host: 127.0.0.1:", integer_to_list(Port), "\r\n",
        "Upgrade: websocket\r\n",
        "Connection: Upgrade\r\n",
        "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n",
        "Sec-WebSocket-Version: 13\r\n",
        "Origin: https://attacker.example\r\n",
        "\r\n"
    ],
    ok = gen_tcp:send(Socket, Request),
    {ok, Response} = gen_tcp:recv(Socket, 0, 5000),
    ok = gen_tcp:close(Socket),
    ?assertMatch({match, _}, re:run(Response, <<"^HTTP/1\\.1 403">>)).

assert_websocket_auth_result(Port, Token, ExpectedText) ->
    {ok, Socket, AuthResponse} = open_authenticated_websocket(Port, Token),
    ok = gen_tcp:close(Socket),
    ?assertMatch({_, _}, binary:match(AuthResponse, ExpectedText)).

open_authenticated_websocket(Port, Token) ->
    {ok, Socket} = gen_tcp:connect(
        {127, 0, 0, 1}, Port, [binary, {active, false}], 5000),
    Request = [
        "GET /ws HTTP/1.1\r\n",
        "Host: 127.0.0.1:", integer_to_list(Port), "\r\n",
        "Upgrade: websocket\r\n",
        "Connection: Upgrade\r\n",
        "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n",
        "Sec-WebSocket-Version: 13\r\n",
        "Origin: https://client.example\r\n",
        "\r\n"
    ],
    ok = gen_tcp:send(Socket, Request),
    {ok, Handshake} = recv_until(Socket, <<>>),
    ?assertMatch({match, _},
        re:run(Handshake, <<"^HTTP/1\\.1 101">>)),
    Payload = jsx:encode(#{
        <<"type">> => <<"auth">>,
        <<"token">> => Token,
        <<"device_id">> => <<"integration-device">>
    }),
    ok = gen_tcp:send(Socket, masked_text_frame(Payload)),
    {ok, 1, AuthResponse} = recv_websocket_frame(Socket),
    {ok, Socket, AuthResponse}.

assert_websocket_connection_revoked(Socket) ->
    Ping = jsx:encode(#{<<"type">> => <<"ping">>}),
    ok = gen_tcp:send(Socket, masked_text_frame(Ping)),
    case recv_websocket_frame(Socket) of
        {ok, 8, _ClosePayload} -> ok;
        {error, closed} -> ok;
        Other -> ?assertEqual({error, closed}, Other)
    end.

recv_websocket_frame(Socket) ->
    case gen_tcp:recv(Socket, 2, 5000) of
        {ok, <<FinOpcode, Length7>>} ->
            case Length7 band 16#7F of
                126 ->
                    case gen_tcp:recv(Socket, 2, 5000) of
                        {ok, <<Length:16/big>>} ->
                            recv_websocket_payload(Socket, FinOpcode, Length);
                        Error -> Error
                    end;
                127 ->
                    case gen_tcp:recv(Socket, 8, 5000) of
                        {ok, <<Length:64/big>>} when Length =< 16#7FFFFFFF ->
                            recv_websocket_payload(Socket, FinOpcode, Length);
                        {ok, _} -> {error, invalid_frame_length};
                        Error -> Error
                    end;
                Length ->
                    recv_websocket_payload(Socket, FinOpcode, Length)
            end;
        {ok, _} ->
            {error, invalid_frame_header};
        Error ->
            Error
    end.

recv_websocket_payload(Socket, FinOpcode, Length) ->
    %% Server-to-client frames must not be masked.
    case FinOpcode band 16#0F of
        Opcode when Opcode =:= 1; Opcode =:= 8 ->
            case Length of
                0 ->
                    {ok, Opcode, <<>>};
                _ ->
                    case gen_tcp:recv(Socket, Length, 5000) of
                        {ok, Payload} when byte_size(Payload) =:= Length ->
                            {ok, Opcode, Payload};
                        {ok, _} -> {error, incomplete_frame};
                        Error -> Error
                    end
            end;
        _ ->
            {error, unexpected_frame_opcode}
    end.

recv_until(Socket, Acc) ->
    case binary:match(Acc, <<"\r\n\r\n">>) of
        {_, _} -> {ok, Acc};
        nomatch ->
            case gen_tcp:recv(Socket, 0, 5000) of
                {ok, Chunk} -> recv_until(Socket, <<Acc/binary, Chunk/binary>>);
                Error -> Error
            end
    end.

masked_text_frame(Payload) ->
    Mask = <<16#12, 16#34, 16#56, 16#78>>,
    Length = byte_size(Payload),
    LengthHeader = case Length of
        N when N < 126 -> <<(16#80 bor N)>>;
        N when N =< 65535 -> <<(16#80 bor 126), N:16/big>>;
        N -> <<(16#80 bor 127), N:64/big>>
    end,
    Masked = mask_payload(Payload, Mask, 0, []),
    <<16#81, LengthHeader/binary, Mask/binary,
      (iolist_to_binary(Masked))/binary>>.

mask_payload(<<>>, _Mask, _Index, Acc) -> lists:reverse(Acc);
mask_payload(<<Byte, Rest/binary>>, Mask, Index, Acc) ->
    MaskByte = binary:at(Mask, Index rem 4),
    mask_payload(Rest, Mask, Index + 1, [<<(Byte bxor MaskByte)>> | Acc]).

url(Port, Path) ->
    "http://127.0.0.1:" ++ integer_to_list(Port) ++ Path.
