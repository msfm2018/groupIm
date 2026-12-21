-module(http_cors).

-export([allowed/1, headers/2]).

%% Browser origins must be explicitly configured. Requests from native clients
%% without an Origin header remain supported.
allowed(Req) ->
    case cowboy_req:header(<<"origin">>, Req) of
        undefined -> true;
        Origin ->
            Allowed = application:get_env(imdemo, cors_allowed_origins, []),
            lists:member(Origin, Allowed)
    end.

headers(Req, Methods) ->
    Base = #{
        <<"vary">> => <<"Origin">>,
        <<"access-control-allow-methods">> => Methods,
        <<"access-control-allow-headers">> =>
            <<"authorization, content-type, range">>,
        <<"access-control-max-age">> => <<"600">>
    },
    case cowboy_req:header(<<"origin">>, Req) of
        undefined -> Base;
        Origin ->
            case allowed(Req) of
                true -> Base#{<<"access-control-allow-origin">> => Origin};
                false -> Base
            end
    end.
