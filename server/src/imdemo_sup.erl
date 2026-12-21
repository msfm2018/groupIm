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
            id => http_listener,
            start => {imdemo_listener, start_link, []},
            restart => permanent,
            shutdown => infinity,
            type => supervisor,
            modules => [ranch_listener_sup]
        }
    ],
    {ok, {
        #{strategy => rest_for_one, intensity => 5, period => 10},
        Children
    }}.
