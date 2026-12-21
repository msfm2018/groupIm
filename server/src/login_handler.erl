
-module(login_handler).
-behaviour(cowboy_handler).

-export([init/2]).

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
            handle_options(Req0, State);

        <<"POST">> ->
            handle_login(Req0, State);

        _ ->
            reply(Req0, 405, #{
                <<"code">> => 1,
                <<"msg">> => <<"Method Not Allowed">>
            }, State)
    end.

%% CORS 预检请求
handle_options(Req0, State) ->
    Status = case http_cors:allowed(Req0) of true -> 204; false -> 403 end,
    Req1 = cowboy_req:reply(Status,
        http_cors:headers(Req0, <<"POST, OPTIONS">>), <<>>, Req0),
    {ok, Req1, State}.

%% 登录请求
handle_login(Req0, State) ->
    case cowboy_req:read_body(Req0, #{length => 16384}) of
        {ok, Body, Req1} when byte_size(Body) =< 16384 ->
            IP = peer_ip(Req1),
            %% Bound JSON decoding as well as rate limiting and password work.
            %% Read the capped body first so slow request bodies do not occupy
            %% authentication permits.
            case login_auth_gate:acquire() of
                ok ->
                    try
                        try
                            Data = jsx:decode(Body, [return_maps]),

                            Username = maps:get(<<"username">>, Data, undefined),
                            Password = maps:get(<<"password">>, Data, undefined),

                            case login_rate_limiter:allow_attempt(IP, Username) of
                                ok ->
                                    case chat_db:login(Username, Password) of
                                        {ok, UserId, Nickname, Token} ->
                                            ok = login_rate_limiter:reset_account(IP, Username),
                                            reply(Req1, 200, #{
                                                <<"code">> => 0,
                                                <<"msg">> => <<"登录成功"/utf8>>,
                                                <<"token">> => Token,
                                                <<"user">> => Username,
                                                <<"user_id">> => UserId,
                                                <<"nickname">> => Nickname
                                            }, State);
                                        {error, Reason} ->
                                            ok = login_rate_limiter:record_failure(IP, Username),
                                            reply(Req1, 401, #{
                                                <<"code">> => 1,
                                                <<"msg">> => Reason
                                            }, State)
                                    end;
                                {error, RetryAfter} ->
                                    reply_with_headers(Req1, 429, #{
                                        <<"code">> => 1,
                                        <<"msg">> => <<"登录尝试过于频繁，请稍后重试"/utf8>>,
                                        <<"retry_after">> => RetryAfter
                                    }, #{<<"retry-after">> => integer_to_binary(RetryAfter)}, State)
                            end
                        catch
                            _:_ ->
                                reply(Req1, 400, #{
                                    <<"code">> => 1,
                                    <<"msg">> => <<"参数错误"/utf8>>
                                }, State)
                        end
                    after
                        login_auth_gate:release()
                    end;
                overloaded ->
                    reply_with_headers(Req1, 503, #{
                        <<"code">> => 1,
                        <<"msg">> => <<"登录请求繁忙，请稍后重试"/utf8>>
                    }, #{<<"retry-after">> => <<"1">>}, State)
            end;
        {ok, _OversizedBody, Req1} ->
            reply(Req1, 413, #{
                <<"code">> => 1,
                <<"msg">> => <<"请求内容过大"/utf8>>
            }, State);
        {more, _PartialBody, Req1} ->
            reply(Req1, 413, #{
                <<"code">> => 1,
                <<"msg">> => <<"请求内容过大"/utf8>>
            }, State)
    end.

peer_ip(Req) ->
    case cowboy_req:peer(Req) of
        {IP, _Port} -> IP;
        _ -> unknown
    end.

%% 统一 CORS 响应头
%% 统一响应
reply(Req, Status, Map, State) ->
    reply_with_headers(Req, Status, Map, #{}, State).

reply_with_headers(Req, Status, Map, ExtraHeaders, State) ->
    Body = jsx:encode(Map),
    BaseHeaders = maps:merge(http_cors:headers(Req, <<"POST, OPTIONS">>), #{
        <<"content-type">> => <<"application/json; charset=utf-8">>
    }),
    Headers = maps:merge(BaseHeaders, ExtraHeaders),
    Req2 = cowboy_req:reply(Status, Headers, Body, Req),
    {ok, Req2, State}.
