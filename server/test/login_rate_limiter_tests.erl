-module(login_rate_limiter_tests).

-include_lib("eunit/include/eunit.hrl").

bounded_key_cardinality_test() ->
    Keys = [
        {login_rate_limit_window_ms, 60000},
        {login_rate_limit_pair_max, 1},
        {login_rate_limit_ip_max, 1},
        {login_rate_limit_pair_max_keys, 1},
        {login_rate_limit_ip_max_keys, 1},
        {registration_rate_limit_window_ms, 60000},
        {registration_rate_limit_ip_max, 1},
        {registration_rate_limit_ip_max_keys, 1}
    ],
    Previous = [{Key, application:get_env(imdemo, Key)} || {Key, _} <- Keys],
    lists:foreach(
        fun({Key, Value}) -> application:set_env(imdemo, Key, Value) end,
        Keys),
    try
        {ok, Pid} = login_rate_limiter:start_link(),
        try
            Ip1 = {10, 0, 0, 1},
            Ip2 = {10, 0, 0, 2},
            Ip3 = {10, 0, 0, 3},
            %% A burst of successful authentication checks must not consume
            %% failure-rate budget, even when key cardinality reaches overflow.
            ?assertEqual(ok, login_rate_limiter:allow_attempt(Ip1, <<"alice">>)),
            ?assertEqual(ok, login_rate_limiter:allow_attempt(Ip1, <<"alice">>)),
            ?assertEqual(ok, login_rate_limiter:allow_attempt(Ip2, <<"bob">>)),
            ok = login_rate_limiter:record_failure(Ip1, <<"alice">>),
            ok = login_rate_limiter:record_failure(Ip2, <<"bob">>),
            ?assertMatch({error, _},
                login_rate_limiter:allow_attempt(Ip3, <<"carol">>)),
            ok = login_rate_limiter:record_failure(Ip3, <<"carol">>),
            State = sys:get_state(Pid),
            PairAttempts = maps:get(pair_attempts, State),
            IpAttempts = maps:get(ip_attempts, State),
            ?assert(maps:size(PairAttempts) =< 2),
            ?assert(maps:size(IpAttempts) =< 2),
            ?assert(maps:is_key('$overflow_pair', PairAttempts)),
            ?assert(maps:is_key('$overflow_ip', IpAttempts)),

            ?assertMatch({error, _},
                login_rate_limiter:allow_attempt({10, 0, 0, 4}, <<"dave">>)),

            ?assertEqual(ok, login_rate_limiter:allow_registration(Ip1)),
            ?assertEqual(ok, login_rate_limiter:allow_registration(Ip2)),
            ?assertMatch({error, _},
                login_rate_limiter:allow_registration(Ip3)),
            RegistrationAttempts = maps:get(
                registration_attempts, sys:get_state(Pid)),
            ?assert(maps:size(RegistrationAttempts) =< 2),
            ?assert(maps:is_key('$overflow_registration', RegistrationAttempts))
        after
            gen_server:stop(Pid)
        end
    after
        lists:foreach(
            fun({Key, undefined}) -> application:unset_env(imdemo, Key);
               ({Key, {ok, Value}}) -> application:set_env(imdemo, Key, Value)
            end,
            Previous)
    end.
