-module(file_handler).
-behaviour(cowboy_handler).

%% GET /files/:name  读取已上传的图片/视频，支持 Range（视频拖动进度、iOS 播放需要）

-include_lib("kernel/include/file.hrl").

-export([init/2]).

init(Req0, State) ->
    case http_cors:allowed(Req0) of
        true -> handle_request(Req0, State);
        false ->
            Req = cowboy_req:reply(403,
                http_cors:headers(Req0, <<"GET, HEAD, OPTIONS">>),
                <<"Forbidden">>, Req0),
            {ok, Req, State}
    end.

handle_request(Req0, State) ->
    case cowboy_req:method(Req0) of
        <<"OPTIONS">> ->
            Status = case http_cors:allowed(Req0) of true -> 204; false -> 403 end,
            Req = cowboy_req:reply(Status,
                http_cors:headers(Req0, <<"GET, HEAD, OPTIONS">>), <<>>, Req0),
            {ok, Req, State};
        <<"GET">> ->
            handle_get(Req0, State);
        <<"HEAD">> ->
            handle_get(Req0, State);
        _ ->
            Headers = maps:merge(http_cors:headers(Req0, <<"GET, HEAD, OPTIONS">>),
                #{<<"allow">> => <<"GET, HEAD, OPTIONS">>}),
            Req = cowboy_req:reply(405, Headers, Req0),
            {ok, Req, State}
    end.

handle_get(Req0, State) ->
    Name = cowboy_req:binding(name, Req0),
    Token = bearer_token(Req0),
    case {safe_name(Name), chat_db:authenticate(Token)} of
        {true, {ok, UserId}} ->
            case chat_db:can_access_attachment(UserId, Name) of
                true ->
                    Ext = filename:extension(Name),
                    Path = filename:join(upload_handler:upload_dir(), binary_to_list(Name)),
                    case {upload_handler:ext_info(Ext), file:read_file_info(Path)} of
                        {{_Kind, Mime}, {ok, #file_info{type = regular, size = Size}}}
                                when Size > 0 ->
                            serve(Req0, Path, Size, Mime, State);
                        _ -> not_found(Req0, State)
                    end;
                false ->
                    not_found(Req0, State)
            end;
        _ ->
            not_found(Req0, State)
    end.

bearer_token(Req) ->
    case cowboy_req:header(<<"authorization">>, Req) of
        <<"Bearer ", Token/binary>> when byte_size(Token) > 0 -> Token;
        _ -> undefined
    end.

%% 文件名只允许 32 位 hex + 扩展名，防止路径穿越
safe_name(Name) when is_binary(Name) ->
    re:run(Name, <<"^[0-9a-f]{32}\\.[a-z0-9]{2,5}$">>, [{capture, none}]) =:= match;
safe_name(_) ->
    false.

serve(Req0, Path, Size, Mime, State) ->
    Base0 = #{
        <<"content-type">> => Mime,
        <<"accept-ranges">> => <<"bytes">>,
        <<"access-control-expose-headers">> => <<"content-range, accept-ranges">>,
        <<"cache-control">> => <<"private, max-age=0, must-revalidate">>,
        <<"x-content-type-options">> => <<"nosniff">>
    },
    Base = maps:merge(maps:merge(Base0, http_cors:headers(Req0, <<"GET, HEAD, OPTIONS">>)), disposition(Req0)),
    case parse_range(cowboy_req:header(<<"range">>, Req0), Size) of
        full ->
            Req = cowboy_req:reply(200, Base, {sendfile, 0, Size, Path}, Req0),
            {ok, Req, State};
        {Start, End} ->
            Len = End - Start + 1,
            Range = iolist_to_binary(io_lib:format("bytes ~B-~B/~B", [Start, End, Size])),
            Req = cowboy_req:reply(206, Base#{<<"content-range">> => Range},
                                   {sendfile, Start, Len, Path}, Req0),
            {ok, Req, State};
        unsatisfiable ->
            Range = iolist_to_binary(io_lib:format("bytes */~B", [Size])),
            Headers = maps:merge(http_cors:headers(Req0, <<"GET, HEAD, OPTIONS">>),
                #{<<"content-range">> => Range}),
            Req = cowboy_req:reply(416, Headers, Req0),
            {ok, Req, State}
    end.

%% 带 ?name=原文件名 时，以附件形式下载并使用原文件名
disposition(Req) ->
    case proplists:get_value(<<"name">>, cowboy_req:parse_qs(Req)) of
        N when is_binary(N), byte_size(N) > 0, byte_size(N) =< 200 ->
            #{<<"content-disposition">> =>
                  <<"attachment; filename*=UTF-8''", (cow_uri:urlencode(N))/binary>>};
        _ ->
            #{}
    end.

parse_range(undefined, _Size) ->
    full;
parse_range(<<"bytes=", Spec/binary>>, Size) ->
    try
        case binary:split(Spec, <<"-">>) of
            [<<>>, Suffix] ->
                N = binary_to_integer(Suffix),
                if N > 0 -> {max(0, Size - N), Size - 1};
                   true  -> unsatisfiable
                end;
            [S, <<>>] ->
                Start = binary_to_integer(S),
                if Start < Size -> {Start, Size - 1};
                   true         -> unsatisfiable
                end;
            [S, E] ->
                Start = binary_to_integer(S),
                End = min(binary_to_integer(E), Size - 1),
                if Start =< End -> {Start, End};
                   true         -> unsatisfiable
                end
        end
    catch
        _:_ -> full
    end;
parse_range(_, _Size) ->
    full.

not_found(Req0, State) ->
    Headers = maps:merge(http_cors:headers(Req0, <<"GET, HEAD, OPTIONS">>),
        #{<<"content-type">> => <<"text/plain">>}),
    Req = cowboy_req:reply(404, Headers, <<"Not Found">>, Req0),
    {ok, Req, State}.
