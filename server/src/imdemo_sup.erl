-module(imdemo_sup).
-behaviour(supervisor).

-export([start_link/0, init/1]).

start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

init([]) ->
    %% The supervisor owns the online-user ETS table. It remains alive for the
    %% application lifetime and recreates the table if the supervisor restarts.
    chat_registry:ensure_started(),
    Children = [
        #{
            id => pg,
            start => {pg, start_link, []},
            restart => permanent,
            shutdown => 5000,
            type => worker,
            modules => [pg]
        },
        #{
            id => call_registry,
            start => {call_registry, start_link, []},
            restart => permanent,
            shutdown => 5000,
            type => worker,
            modules => [call_registry]
        },
        #{
            id => login_auth_gate,
            start => {login_auth_gate, start_link, []},
            restart => permanent,
            shutdown => 5000,
            type => worker,
            modules => [login_auth_gate]
        },
        #{
            id => login_rate_limiter,
            start => {login_rate_limiter, start_link, []},
            restart => permanent,
            shutdown => 5000,
            type => worker,
            modules => [login_rate_limiter]
        },
        #{
            id => upload_rate_limiter,
            start => {upload_rate_limiter, start_link, []},
            restart => permanent,
            shutdown => 5000,
            type => worker,
            modules => [upload_rate_limiter]
        },
        #{
            id => upload_maintenance,
            start => {upload_maintenance, start_link, []},
            restart => permanent,
            shutdown => 5000,
            type => worker,
            modules => [upload_maintenance]
        },
        #{
            id => http_listener,
            start => {imdemo_listener, start_link, []},
            restart => permanent,
            shutdown => 5000,
            type => supervisor,
            modules => [ranch_listener_sup]
        }
    ],
    {ok, {
        #{strategy => rest_for_one, intensity => 5, period => 10},
        Children
    }}.
