-module(logout_handler).
-behaviour(cowboy_handler).

-export([init/2]).

init(Req0, State) ->
    case cowboy_req:method(Req0) of
        <<"POST">> ->
            handle_logout(Req0, State);
        <<"OPTIONS">> ->
            Headers = #{
                <<"access-control-allow-origin">> => <<"*">>,
                <<"access-control-allow-methods">> => <<"POST, OPTIONS">>,
                <<"access-control-allow-headers">> => <<"content-type">>
            },
            Req = cowboy_req:reply(204, Headers, Req0),
            {ok, Req, State};
        _ ->
            reply(Req0, 405, #{<<"code">> => 1,
                               <<"msg">> => <<"Method Not Allowed">>}, State)
    end.

handle_logout(Req0, State) ->
    case cowboy_req:read_body(Req0) of
        {ok, Body, Req1} ->
            try jsx:decode(Body, [return_maps]) of
                Data ->
                    Token = maps:get(<<"token">>, Data, undefined),
                    case chat_db:revoke_token(Token) of
                        ok ->
                            reply(Req1, 200, #{<<"code">> => 0,
                                               <<"msg">> => <<"已退出登录"/utf8>>}, State);
                        _ ->
                            reply(Req1, 400, #{<<"code">> => 1,
                                               <<"msg">> => <<"Token 格式错误">>}, State)
                    end
            catch
                _:_ ->
                    reply(Req1, 400, #{<<"code">> => 1,
                                       <<"msg">> => <<"请求参数错误"/utf8>>}, State)
            end;
        {more, _PartialBody, Req1} ->
            reply(Req1, 413, #{<<"code">> => 1,
                               <<"msg">> => <<"请求内容过大"/utf8>>}, State)
    end.

reply(Req, Status, Map, State) ->
    Headers = #{
        <<"content-type">> => <<"application/json; charset=utf-8">>,
        <<"access-control-allow-origin">> => <<"*">>
    },
    Req1 = cowboy_req:reply(Status, Headers, jsx:encode(Map), Req),
    {ok, Req1, State}.
