-module(imdemo_sup_tests).

-include_lib("eunit/include/eunit.hrl").

supervised_runtime_lifecycle_test_() ->
    {timeout, 30, fun supervised_runtime_lifecycle/0}.

supervised_runtime_lifecycle() ->
    PreviousPort = application:get_env(imdemo, http_port),
    ok = application:set_env(imdemo, http_port, 0),
    {ok, StartedApps} = application:ensure_all_started(cowboy),
    try
        {ok, Sup} = imdemo_sup:start_link(),
        unlink(Sup),
        ?assert(is_pid(whereis(pg))),
        ?assert(ets:info(imdemo_online_users) =/= undefined),
        ?assertMatch({{_, _, _, _}, Port} when is_integer(Port),
                     ranch:get_addr(http_listener)),
        Monitor = erlang:monitor(process, Sup),
        exit(Sup, shutdown),
        receive
            {'DOWN', Monitor, process, Sup, _} -> ok
        after 5000 ->
            erlang:error(supervisor_shutdown_timeout)
        end,
        ?assertEqual(undefined, whereis(pg)),
        ?assertEqual(undefined, ets:info(imdemo_online_users)),
        ?assertEqual({error, not_found}, ranch:get_addr(http_listener))
    after
        lists:foreach(fun(App) -> application:stop(App) end,
                      lists:reverse(StartedApps)),
        case PreviousPort of
            {ok, Port} -> application:set_env(imdemo, http_port, Port);
            undefined -> application:unset_env(imdemo, http_port)
        end
    end.
