-module(upload_handler).
-behaviour(cowboy_handler).

-include_lib("kernel/include/file.hrl").

%% POST /upload   Authorization: Bearer <token>，multipart/form-data，字段名 file
%% 成功返回 {"code":0,"url":"/files/xxxx.jpg","kind":"image"|"video","size":123}

-export([init/2, upload_dir/0, ext_info/1, valid_content/2,
         recover_interrupted_uploads/0, backfill_legacy_attachment_quota/0,
         cleanup_stale_uploads/1, cleanup_orphan_uploads/1]).

-define(MAX_SIZE, 104857600).   %% 100 MB

%% ------------------------------------------------------------
%% 文件保存目录（相对于启动目录的 uploads/）
%% ------------------------------------------------------------
upload_dir() ->
    UploadDir = application:get_env(imdemo, upload_dir, "uploads"),
    Dir = filename:absname(UploadDir),
    ok = filelib:ensure_dir(filename:join(Dir, "x")),
    _ = file:change_mode(Dir, 8#700),
    Dir.

recover_interrupted_uploads() ->
    case chat_db:recover_upload_reservations() of
        {ok, FileNames} ->
            delete_recovered_uploads(FileNames);
        {error, Reason} ->
            {error, {upload_recovery_failed, Reason}}
    end.

delete_recovered_uploads([]) ->
    ok;
delete_recovered_uploads([{FileName, UserId} | Rest]) ->
    Path = filename:join(upload_dir(), binary_to_list(FileName)),
    case file:delete(Path) of
        ok -> release_recovered_upload(UserId, FileName, Rest);
        {error, enoent} -> release_recovered_upload(UserId, FileName, Rest);
        {error, Reason} -> {error, {partial_upload_cleanup_failed, FileName, Reason}}
    end.

release_recovered_upload(UserId, FileName, Rest) ->
    case chat_db:release_upload(UserId, FileName) of
        ok -> delete_recovered_uploads(Rest);
        {error, Reason} -> {error, {upload_reservation_release_failed, FileName, Reason}}
    end.

backfill_legacy_attachment_quota() ->
    case chat_db:legacy_attachment_names() of
        {ok, FileNames} ->
            case collect_legacy_upload_items(FileNames, []) of
                {ok, Items} -> chat_db:backfill_legacy_uploads(Items);
                {error, Reason} -> {error, {legacy_upload_stat_failed, Reason}}
            end;
        {error, Reason} ->
            {error, {legacy_attachment_scan_failed, Reason}}
    end.

collect_legacy_upload_items([], Acc) ->
    {ok, lists:reverse(Acc)};
collect_legacy_upload_items([FileName | Rest], Acc) ->
    Path = filename:join(upload_dir(), binary_to_list(FileName)),
    case file:read_file_info(Path) of
        {ok, Info} ->
            collect_legacy_upload_items(
                Rest, [{FileName, Info#file_info.size} | Acc]);
        {error, enoent} ->
            collect_legacy_upload_items(Rest, Acc);
        {error, Reason} ->
            {error, {FileName, Reason}}
    end.

cleanup_stale_uploads(TTLms) ->
    case chat_db:recover_stale_upload_reservations(TTLms) of
        {ok, Reservations} ->
            delete_recovered_uploads(Reservations);
        {error, Reason} ->
            {error, {stale_upload_cleanup_failed, Reason}}
    end.

cleanup_orphan_uploads(TTLms) ->
    case chat_db:claim_expired_uploads(TTLms) of
        {ok, Files} ->
            lists:foreach(fun cleanup_orphan_upload/1, Files),
            ok;
        {error, Reason} ->
            {error, Reason}
    end.

cleanup_orphan_upload({FileName, _OwnerId, _Size}) ->
    Path = filename:join(upload_dir(), binary_to_list(FileName)),
    case file:delete(Path) of
        ok ->
            _ = chat_db:finish_upload_cleanup(FileName),
            ok;
        {error, enoent} ->
            _ = chat_db:finish_upload_cleanup(FileName),
            ok;
        {error, Reason} ->
            _ = chat_db:cancel_upload_cleanup(FileName),
            io:format("[UPLOAD] orphan cleanup failed ~s: ~p~n",
                      [FileName, Reason]),
            ok
    end.

%% 允许的扩展名 -> {类型, Content-Type}
%% 类型：image | video | audio | file
ext_info(Ext) ->
    case lists:keyfind(Ext, 1, types()) of
        {_, Kind, Mime} -> {Kind, Mime};
        false -> error
    end.

types() ->
    [
        %% 图片
        {<<".jpg">>,  image, <<"image/jpeg">>},
        {<<".jpeg">>, image, <<"image/jpeg">>},
        {<<".png">>,  image, <<"image/png">>},
        {<<".gif">>,  image, <<"image/gif">>},
        {<<".webp">>, image, <<"image/webp">>},
        {<<".bmp">>,  image, <<"image/bmp">>},
        %% 视频
        {<<".mp4">>,  video, <<"video/mp4">>},
        {<<".m4v">>,  video, <<"video/mp4">>},
        {<<".mov">>,  video, <<"video/quicktime">>},
        {<<".webm">>, video, <<"video/webm">>},
        {<<".mkv">>,  video, <<"video/x-matroska">>},
        {<<".avi">>,  video, <<"video/x-msvideo">>},
        %% 音频（语音消息）
        {<<".m4a">>,  audio, <<"audio/mp4">>},
        {<<".aac">>,  audio, <<"audio/aac">>},
        {<<".mp3">>,  audio, <<"audio/mpeg">>},
        {<<".wav">>,  audio, <<"audio/wav">>},
        {<<".ogg">>,  audio, <<"audio/ogg">>},
        {<<".opus">>, audio, <<"audio/ogg">>},
        %% 普通文件
        {<<".pdf">>,  file, <<"application/pdf">>},
        {<<".doc">>,  file, <<"application/msword">>},
        {<<".docx">>, file, <<"application/vnd.openxmlformats-officedocument.wordprocessingml.document">>},
        {<<".xls">>,  file, <<"application/vnd.ms-excel">>},
        {<<".xlsx">>, file, <<"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet">>},
        {<<".ppt">>,  file, <<"application/vnd.ms-powerpoint">>},
        {<<".pptx">>, file, <<"application/vnd.openxmlformats-officedocument.presentationml.presentation">>},
        {<<".txt">>,  file, <<"text/plain; charset=utf-8">>},
        {<<".csv">>,  file, <<"text/csv; charset=utf-8">>},
        {<<".zip">>,  file, <<"application/zip">>},
        {<<".rar">>,  file, <<"application/vnd.rar">>},
        {<<".7z">>,   file, <<"application/x-7z-compressed">>}
    ].

%% ------------------------------------------------------------
init(Req0, State) ->
    case http_cors:allowed(Req0) of
        true -> handle_request(Req0, State);
        false ->
            Req = cowboy_req:reply(403,
                http_cors:headers(Req0, <<"POST, OPTIONS">>),
                <<"Forbidden">>, Req0),
            {ok, Req, State}
    end.

handle_request(Req0, State) ->
    case cowboy_req:method(Req0) of
        <<"OPTIONS">> ->
            Status = case http_cors:allowed(Req0) of true -> 204; false -> 403 end,
            Req = cowboy_req:reply(Status,
                http_cors:headers(Req0, <<"POST, OPTIONS">>), <<>>, Req0),
            {ok, Req, State};
        <<"POST">> ->
            handle_upload(Req0, State);
        _ ->
            reply(Req0, 405, #{<<"code">> => 1,
                               <<"msg">> => <<"Method Not Allowed">>}, State)
    end.

handle_upload(Req0, State) ->
    Token = bearer_token(Req0),
    case chat_db:authenticate(Token) of
        {ok, UserId} ->
            try
                case upload_rate_limiter:allow_attempt(peer_ip(Req0), UserId) of
                    ok ->
                        receive_file(Req0, UserId, State);
                    {error, RetryAfter} ->
                        reply_with_headers(Req0, 429, #{
                            <<"code">> => 1,
                            <<"msg">> => <<"上传请求过于频繁，请稍后重试"/utf8>>,
                            <<"retry_after">> => RetryAfter
                        }, #{<<"retry-after">> => integer_to_binary(RetryAfter)}, State)
                end
            catch
                Class:Reason ->
                    io:format("[UPLOAD] 异常: ~p:~p~n", [Class, Reason]),
                    reply(Req0, 400, #{<<"code">> => 1,
                                       <<"msg">> => <<"上传失败"/utf8>>}, State)
            end;
        _ ->
            reply(Req0, 401, #{<<"code">> => 1,
                               <<"msg">> => <<"Token 无效，请重新登录"/utf8>>}, State)
    end.

receive_file(Req0, UserId, State) ->
    case cowboy_req:read_part(Req0) of
        {ok, Headers, Req1} ->
            case cow_multipart:form_data(Headers) of
                {file, <<"file">>, Filename, _ContentType} ->
                    save_file(Filename, Req1, UserId, State);
                _ ->
                    reply(Req1, 400, #{<<"code">> => 1,
                                       <<"msg">> => <<"缺少 file 字段"/utf8>>}, State)
            end;
        {done, Req1} ->
            reply(Req1, 400, #{<<"code">> => 1,
                               <<"msg">> => <<"没有收到文件"/utf8>>}, State)
    end.

save_file(Filename, Req1, UserId, State) ->
    Ext = string:lowercase(filename:extension(Filename)),
    case ext_info(Ext) of
        error ->
            reply(Req1, 415, #{<<"code">> => 1,
                               <<"msg">> => <<"不支持的文件类型"/utf8>>}, State);
        {Kind, _Mime} ->
            Name = <<(random_hex())/binary, Ext/binary>>,
            Path = filename:join(upload_dir(), binary_to_list(Name)),
            case file:open(Path, [write, binary, raw, exclusive]) of
                {ok, Io} ->
                    case chat_db:begin_upload(UserId, Name) of
                        ok ->
                            Result = try
                                stream_part(Req1, Io, 0, UserId, Name)
                            catch
                                Class:Reason:Stack ->
                                    _ = file:delete(Path),
                                    _ = chat_db:release_upload(UserId, Name),
                                    erlang:raise(Class, Reason, Stack)
                            after
                                _ = file:close(Io)
                            end,
                            finish_upload_result(
                                Result, Path, Name, UserId, Kind, Ext, State);
                        {error, too_many_uploads} ->
                            _ = file:close(Io),
                            _ = file:delete(Path),
                            reply(Req1, 429, #{
                                <<"code">> => 1,
                                <<"msg">> => <<"同时上传的文件过多，请稍后重试"/utf8>>
                            }, State);
                        {error, _Reason} ->
                            _ = file:close(Io),
                            _ = file:delete(Path),
                            reply(Req1, 409, #{
                                <<"code">> => 1,
                                <<"msg">> => <<"无法创建上传任务"/utf8>>
                            }, State)
                    end;
                {error, _Reason} ->
                    reply(Req1, 500, #{
                        <<"code">> => 1,
                        <<"msg">> => <<"无法创建上传文件"/utf8>>
                    }, State)
            end
    end.

finish_upload_result({ok, Size, Req2}, Path, Name, UserId, Kind, Ext, State) ->
    case Size > 0 andalso valid_content(Path, Ext) of
        true ->
            case chat_db:commit_upload(UserId, Name, Size) of
                ok ->
                    _ = file:change_mode(Path, 8#600),
                    io:format("[UPLOAD] ~s (~p bytes)~n", [Name, Size]),
                    reply(Req2, 200, #{
                        <<"code">> => 0,
                        <<"url">> => <<"/files/", Name/binary>>,
                        <<"kind">> => atom_to_binary(Kind, utf8),
                        <<"size">> => Size
                    }, State);
                {error, _Reason} ->
                    _ = file:delete(Path),
                    _ = chat_db:release_upload(UserId, Name),
                    reply(Req2, 500, #{
                        <<"code">> => 1,
                        <<"msg">> => <<"无法保存上传记录"/utf8>>
                    }, State)
            end;
        false ->
            _ = file:delete(Path),
            _ = chat_db:release_upload(UserId, Name),
            reply(Req2, 415, #{
                <<"code">> => 1,
                <<"msg">> => <<"文件内容与扩展名不匹配"/utf8>>
            }, State)
    end;
finish_upload_result({too_large, Req2}, Path, Name, UserId, _Kind, _Ext, State) ->
    _ = file:delete(Path),
    _ = chat_db:release_upload(UserId, Name),
    reply(Req2, 413, #{
        <<"code">> => 1,
        <<"msg">> => <<"文件不能超过 100MB"/utf8>>
    }, State);
finish_upload_result({quota_exceeded, Req2}, Path, Name, UserId, _Kind, _Ext, State) ->
    _ = file:delete(Path),
    _ = chat_db:release_upload(UserId, Name),
    reply(Req2, 413, #{
        <<"code">> => 1,
        <<"msg">> => <<"用户附件存储额度不足"/utf8>>
    }, State);
finish_upload_result({global_quota_exceeded, Req2}, Path, Name, UserId, _Kind, _Ext, State) ->
    _ = file:delete(Path),
    _ = chat_db:release_upload(UserId, Name),
    reply(Req2, 507, #{
        <<"code">> => 1,
        <<"msg">> => <<"服务器附件存储空间不足"/utf8>>
    }, State).
%% 流式写盘，不把整个文件放进内存
stream_part(Req0, Io, Size0, UserId, FileName) ->
    case cowboy_req:read_part_body(Req0, #{length => 1048576}) of
        {Status, Chunk, Req1} when Status =:= ok; Status =:= more ->
            Size = Size0 + byte_size(Chunk),
            if
                Size > ?MAX_SIZE ->
                    {too_large, Req1};
                true ->
                    case byte_size(Chunk) of
                        0 -> write_upload_chunk(Status, Chunk, Req1, Io, Size,
                                                UserId, FileName);
                        ChunkSize ->
                            case chat_db:reserve_upload_bytes(
                                    UserId, FileName, ChunkSize) of
                                ok ->
                                    write_upload_chunk(Status, Chunk, Req1, Io, Size,
                                                       UserId, FileName);
                                {error, quota_exceeded} ->
                                    {quota_exceeded, Req1};
                                {error, global_quota_exceeded} ->
                                    {global_quota_exceeded, Req1};
                                {error, Reason} ->
                                    erlang:error({upload_reservation_failed, Reason})
                            end
                    end
            end
    end.

write_upload_chunk(Status, Chunk, Req1, Io, Size, UserId, FileName) ->
    ok = file:write(Io, Chunk),
    case Status of
        ok -> {ok, Size, Req1};
        more -> stream_part(Req1, Io, Size, UserId, FileName)
    end.

%% Read only the header; never trust a client-supplied filename/MIME alone.
valid_content(Path, Ext) ->
    case file:open(Path, [read, binary, raw]) of
        {ok, Io} ->
            Header = case file:read(Io, 32) of
                {ok, Bin} -> Bin;
                eof -> <<>>;
                {error, _} -> <<>>
            end,
            _ = file:close(Io),
            byte_size(Header) > 0 andalso content_matches(Ext, Header);
        {error, _} ->
            false
    end.

content_matches(<<".jpg">>, <<16#FF, 16#D8, 16#FF, _/binary>>) -> true;
content_matches(<<".jpeg">>, <<16#FF, 16#D8, 16#FF, _/binary>>) -> true;
content_matches(<<".png">>, <<16#89, "PNG", 13, 10, 26, 10, _/binary>>) -> true;
content_matches(<<".gif">>, <<"GIF87a", _/binary>>) -> true;
content_matches(<<".gif">>, <<"GIF89a", _/binary>>) -> true;
content_matches(<<".webp">>, <<"RIFF", _Size:32/little, "WEBP", _/binary>>) -> true;
content_matches(<<".bmp">>, <<"BM", _/binary>>) -> true;
content_matches(<<".mp4">>, <<_:4/binary, "ftyp", _/binary>>) -> true;
content_matches(<<".m4v">>, <<_:4/binary, "ftyp", _/binary>>) -> true;
content_matches(<<".mov">>, <<_:4/binary, "ftyp", _/binary>>) -> true;
content_matches(<<".m4a">>, <<_:4/binary, "ftyp", _/binary>>) -> true;
content_matches(<<".mkv">>, <<16#1A, 16#45, 16#DF, 16#A3, _/binary>>) -> true;
content_matches(<<".webm">>, <<16#1A, 16#45, 16#DF, 16#A3, _/binary>>) -> true;
content_matches(<<".avi">>, <<"RIFF", _Size:32/little, "AVI ", _/binary>>) -> true;
content_matches(<<".wav">>, <<"RIFF", _Size:32/little, "WAVE", _/binary>>) -> true;
content_matches(<<".ogg">>, <<"OggS", _/binary>>) -> true;
content_matches(<<".opus">>, <<"OggS", _/binary>>) -> true;
content_matches(<<".mp3">>, <<"ID3", _/binary>>) -> true;
content_matches(<<".mp3">>, <<16#FF, B, _/binary>>) when (B band 16#E0) =:= 16#E0 -> true;
content_matches(<<".aac">>, <<16#FF, B, _/binary>>) when (B band 16#F6) =:= 16#F0 -> true;
content_matches(<<".pdf">>, <<"%PDF-", _/binary>>) -> true;
content_matches(Ext, <<"PK", 3, 4, _/binary>>)
        when Ext =:= <<".zip">>; Ext =:= <<".docx">>;
             Ext =:= <<".xlsx">>; Ext =:= <<".pptx">> -> true;
content_matches(<<".rar">>, <<"Rar!", 16#1A, 7, _/binary>>) -> true;
content_matches(<<".7z">>, <<"7z", 16#BC, 16#AF, 16#27, 16#1C, _/binary>>) -> true;
content_matches(Ext, <<16#D0, 16#CF, 16#11, 16#E0, 16#A1, 16#B1, 16#1A, 16#E1, _/binary>>)
        when Ext =:= <<".doc">>; Ext =:= <<".xls">>; Ext =:= <<".ppt">> -> true;
content_matches(<<".txt">>, Header) -> binary:match(Header, <<0>>) =:= nomatch;
content_matches(<<".csv">>, Header) -> binary:match(Header, <<0>>) =:= nomatch;
content_matches(_, _) -> false.

random_hex() ->
    Bin = crypto:strong_rand_bytes(16),
    list_to_binary([io_lib:format("~2.16.0b", [B]) || <<B>> <= Bin]).

bearer_token(Req) ->
    case cowboy_req:header(<<"authorization">>, Req) of
        <<"Bearer ", Token/binary>> when byte_size(Token) > 0 -> Token;
        _ -> undefined
    end.

peer_ip(Req) ->
    case cowboy_req:peer(Req) of
        {IP, _Port} -> IP;
        _ -> unknown
    end.

reply(Req, Status, Map, State) ->
    reply_with_headers(Req, Status, Map, #{}, State).

reply_with_headers(Req, Status, Map, ExtraHeaders, State) ->
    BaseHeaders = maps:merge(http_cors:headers(Req, <<"POST, OPTIONS">>), #{
        <<"content-type">> => <<"application/json; charset=utf-8">>
    }),
    Headers = maps:merge(BaseHeaders, ExtraHeaders),
    Req2 = cowboy_req:reply(Status, Headers, jsx:encode(Map), Req),
    {ok, Req2, State}.
