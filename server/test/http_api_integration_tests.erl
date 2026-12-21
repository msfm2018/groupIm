-module(http_api_integration_tests).

-include_lib("eunit/include/eunit.hrl").

http_register_login_logout_test_() ->
    {timeout, 30, {setup, fun setup/0, fun cleanup/1,
                   fun(State) -> fun() -> http_register_login_logout(State) end end}}.

setup() ->
    PreviousMnesiaDir = application:get_env(mnesia, dir),
    PreviousPort = application:get_env(imdemo, http_port),
    _ = application:stop(mnesia),
    Dir = filename:join(
        "/tmp",
        "groupim_http_eunit_" ++ integer_to_list(erlang:unique_integer([positive]))
    ),
    ok = filelib:ensure_dir(filename:join(Dir, "placeholder")),
    ok = application:set_env(mnesia, dir, Dir),
    ok = application:set_env(imdemo, http_port, 0),
    ok = chat_db:start(),
    {ok, StartedApps} = application:ensure_all_started(inets),
    {ok, CowboyApps} = application:ensure_all_started(cowboy),
    {ok, Sup} = imdemo_sup:start_link(),
    unlink(Sup),
    {{_, _, _, _}, Port} = ranch:get_addr(http_listener),
    #{dir => Dir, port => Port, supervisor => Sup,
      started_apps => StartedApps ++ CowboyApps,
      previous_mnesia_dir => PreviousMnesiaDir,
      previous_port => PreviousPort}.

cleanup(#{dir := Dir, supervisor := Sup, started_apps := StartedApps,
          previous_mnesia_dir := PreviousMnesiaDir,
          previous_port := PreviousPort}) ->
    _ = catch supervisor:terminate_child(Sup, http_listener),
    _ = catch supervisor:terminate_child(Sup, pg),
    _ = catch gen_server:stop(Sup, normal, 15000),
    lists:foreach(fun(App) -> application:stop(App) end,
                  lists:reverse(StartedApps)),
    _ = application:stop(mnesia),
    _ = mnesia:delete_schema([node()]),
    _ = file:del_dir_r(Dir),
    restore_env(mnesia, dir, PreviousMnesiaDir),
    restore_env(imdemo, http_port, PreviousPort),
    ok.

restore_env(App, Key, {ok, Value}) -> application:set_env(App, Key, Value);
restore_env(App, Key, undefined) -> application:unset_env(App, Key).

http_register_login_logout(#{port := Port}) ->
    Suffix = integer_to_binary(erlang:unique_integer([positive])),
    Username = <<"httpuser", Suffix/binary>>,
    Password = <<"integration-secret-123">>,
    RegisterBody = jsx:encode(#{
        <<"username">> => Username,
        <<"password">> => Password,
        <<"nickname">> => <<"HTTP Integration">>
    }),
    {ok, {{_, 201, _}, _, RegisterResponse}} =
        httpc:request(post,
            {url(Port, "/register"), [], "application/json", RegisterBody},
            [{timeout, 5000}], [{body_format, binary}]),
    RegisterData = jsx:decode(RegisterResponse, [return_maps]),
    ?assertEqual(0, maps:get(<<"code">>, RegisterData)),

    LoginBody = jsx:encode(#{
        <<"username">> => Username,
        <<"password">> => Password
    }),
    {ok, {{_, 200, _}, _, LoginResponse}} =
        httpc:request(post,
            {url(Port, "/login"), [], "application/json", LoginBody},
            [{timeout, 5000}], [{body_format, binary}]),
    LoginData = jsx:decode(LoginResponse, [return_maps]),
    ?assertEqual(0, maps:get(<<"code">>, LoginData)),
    Token = maps:get(<<"token">>, LoginData),
    ?assertMatch({ok, _}, chat_db:authenticate(Token)),

    {ok, {{_, 200, _}, _, LogoutResponse}} =
        httpc:request(post,
            {url(Port, "/logout"),
             [{"authorization", "Bearer " ++ binary_to_list(Token)}],
             "application/json", <<>>},
            [{timeout, 5000}], [{body_format, binary}]),
    LogoutData = jsx:decode(LogoutResponse, [return_maps]),
    ?assertEqual(0, maps:get(<<"code">>, LogoutData)),
    ?assertEqual({error, invalid_token}, chat_db:authenticate(Token)),

    {ok, {{_, 401, _}, _, _}} =
        httpc:request(post,
            {url(Port, "/login"),
             [], "application/json",
             jsx:encode(#{<<"username">> => Username,
                          <<"password">> => <<"wrong-password">>})},
            [{timeout, 5000}], [{body_format, binary}]),
    ok.

url(Port, Path) ->
    "http://127.0.0.1:" ++ integer_to_list(Port) ++ Path.
