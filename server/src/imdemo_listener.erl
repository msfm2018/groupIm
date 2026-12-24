-module(imdemo_listener).

-export([start_link/0]).

start_link() ->
    Dispatch = cowboy_router:compile([
        {'_', [
            {"/register", register_handler, []},
            {"/login", login_handler, []},
            {"/logout", logout_handler, []},
            {"/upload", upload_handler, []},
            {"/files/:name", file_handler, []},
            {"/ws", ws_handler, []}
        ]}
    ]),
    Port = application:get_env(imdemo, http_port, 8080),
    cowboy:start_clear(
        http_listener,
        [{port, Port}],
        #{
            env => #{dispatch => Dispatch},
            max_connections => infinity
        }
    ).
