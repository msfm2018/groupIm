-module(logout_handler).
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
        <<"POST">> ->
            Token = bearer_token(Req0),
            case chat_db:authenticate(Token) of
                {ok, _UserId} ->
                    case chat_db:revoke_token(Token) of
                        ok -> reply(Req0, 200, #{<<"code">> => 0,
                                                <<"msg">> => <<"已退出登录"/utf8>>}, State);
                        _ -> reply(Req0, 400, #{<<"code">> => 1,
                                                <<"msg">> => <<"注销失败"/utf8>>}, State)
                    end;
                _ -> reply(Req0, 401, #{<<"code">> => 1,
                                        <<"msg">> => <<"Token 无效或已过期"/utf8>>}, State)
            end;
        <<"OPTIONS">> ->
            Status = case http_cors:allowed(Req0) of true -> 204; false -> 403 end,
            Req = cowboy_req:reply(Status,
                http_cors:headers(Req0, <<"POST, OPTIONS">>), <<>>, Req0),
            {ok, Req, State};
        _ ->
            reply(Req0, 405, #{<<"code">> => 1,
                               <<"msg">> => <<"Method Not Allowed">>}, State)
    end.

bearer_token(Req) ->
    case cowboy_req:header(<<"authorization">>, Req) of
        <<"Bearer ", Token/binary>> when byte_size(Token) > 0 -> Token;
        _ -> undefined
    end.

reply(Req, Status, Map, State) ->
    Headers = maps:merge(http_cors:headers(Req, <<"POST, OPTIONS">>), #{
        <<"content-type">> => <<"application/json; charset=utf-8">>
    }),
    Req1 = cowboy_req:reply(Status, Headers, jsx:encode(Map), Req),
    {ok, Req1, State}.
