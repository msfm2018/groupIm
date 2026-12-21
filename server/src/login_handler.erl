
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
            try
                Data = jsx:decode(Body, [return_maps]),

                Username = maps:get(<<"username">>, Data, undefined),
                Password = maps:get(<<"password">>, Data, undefined),

                case chat_db:login(Username, Password) of
                    {ok, UserId, Nickname, Token} ->
                        reply(Req1, 200, #{
                            <<"code">> => 0,
                            <<"msg">> => <<"登录成功"/utf8>>,
                            <<"token">> => Token,
                            <<"user">> => Username,
                            <<"user_id">> => UserId,
                            <<"nickname">> => Nickname
                        }, State);

                    {error, Reason} ->
                        reply(Req1, 401, #{
                            <<"code">> => 1,
                            <<"msg">> => Reason
                        }, State)
                end

            catch
                _:_ ->
                    reply(Req1, 400, #{
                        <<"code">> => 1,
                        <<"msg">> => <<"参数错误"/utf8>>
                    }, State)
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

%% 统一 CORS 响应头
%% 统一响应
reply(Req, Status, Map, State) ->
    Body = jsx:encode(Map),

    Headers = maps:merge(http_cors:headers(Req, <<"POST, OPTIONS">>), #{
        <<"content-type">> => <<"application/json; charset=utf-8">>
    }),

    Req2 = cowboy_req:reply(Status, Headers, Body, Req),
    {ok, Req2, State}.
