-module(register_handler).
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
        <<"OPTIONS">> -> handle_options(Req0, State);
        <<"POST">> -> rate_limited_register(Req0, State);
        _ -> reply(Req0, 405, #{
            <<"code">> => 1,
            <<"msg">> => <<"Method Not Allowed">>
        }, State)
    end.

rate_limited_register(Req0, State) ->
    case login_rate_limiter:allow_registration(peer_ip(Req0)) of
        ok ->
            handle_register(Req0, State);
        {error, RetryAfter} ->
            reply_with_headers(Req0, 429, #{
                <<"code">> => 1,
                <<"msg">> => <<"注册请求过于频繁，请稍后重试"/utf8>>,
                <<"retry_after">> => RetryAfter
            }, #{<<"retry-after">> => integer_to_binary(RetryAfter)}, State)
    end.

handle_register(Req0, State) ->
    case cowboy_req:read_body(Req0, #{length => 16384}) of
        {ok, Body, Req1} when byte_size(Body) =< 16384 ->
            try
                Data = jsx:decode(Body, [return_maps]),
                Username = maps:get(<<"username">>, Data, undefined),
                Password = maps:get(<<"password">>, Data, undefined),
                Nickname = maps:get(<<"nickname">>, Data, Username),
                case chat_db:register(Username, Password, Nickname) of
                    {ok, UserId, SavedNickname} ->
                        reply(Req1, 201, #{
                            <<"code">> => 0,
                            <<"msg">> => <<"注册成功，请登录 succ"/utf8>>,
                            <<"user_id">> => UserId,
                            <<"nickname">> => SavedNickname
                        }, State);
                    {error, Reason} ->
                        reply(Req1, 400, #{
                            <<"code">> => 10,
                            <<"msg">> => Reason
                        }, State)
                end
            catch
                _->
            
                    reply(Req1, 400, #{
                        <<"code">> => 1,
                        <<"msg">> => <<"注册参数错误 wrong"/utf8>>
                    }, State)
            end;
        {ok, _OversizedBody, Req1} ->
            reply(Req1, 413, #{
                <<"code">> => 1,
                <<"msg">> => <<"请求内容过大"/utf8>>
            }, State);
        {more, _PartialBody, Req1} ->
            reply(Req1, 413, #{
                <<"code">> => 11,
                <<"msg">> => <<"请求内容过大 big"/utf8>>
            }, State)
    end.

handle_options(Req0, State) ->
    Status = case http_cors:allowed(Req0) of true -> 204; false -> 403 end,
    Req1 = cowboy_req:reply(Status,
        http_cors:headers(Req0, <<"POST, OPTIONS">>), <<>>, Req0),
    {ok, Req1, State}.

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
