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
        {{_, _, _, _}, ListenerPort} = ranch:get_addr(http_listener),
        ?assert(is_integer(ListenerPort)),
        %% Stop children explicitly first. This isolates Ranch listener
        %% shutdown from the supervisor's own system-message termination path.
        ok = supervisor:terminate_child(Sup, http_listener),
        ok = supervisor:terminate_child(Sup, pg),
        Monitor = erlang:monitor(process, Sup),
        ok = gen_server:stop(Sup, normal, 15000),
        receive
            {'DOWN', Monitor, process, Sup, _} -> ok
        after 1000 ->
            erlang:error(supervisor_shutdown_timeout)
        end,
        ?assertEqual(undefined, whereis(pg)),
        ?assertEqual(undefined, ets:info(imdemo_online_users)),
        ok
    after
        lists:foreach(fun(App) -> application:stop(App) end,
                      lists:reverse(StartedApps)),
        case PreviousPort of
            {ok, Port} -> application:set_env(imdemo, http_port, Port);
            undefined -> application:unset_env(imdemo, http_port)
        end
    end.
