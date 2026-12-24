-module(login_auth_gate_tests).

-include_lib("eunit/include/eunit.hrl").

bounded_fifo_admission_test() ->
    PreviousActive = application:get_env(imdemo, login_auth_max_concurrent),
    PreviousQueue = application:get_env(imdemo, login_auth_queue_max),
    ok = application:set_env(imdemo, login_auth_max_concurrent, 1),
    ok = application:set_env(imdemo, login_auth_queue_max, 1),
    try
        {ok, Gate} = login_auth_gate:start_link(),
        unlink(Gate),
        Parent = self(),
        First = spawn(fun() ->
            ok = login_auth_gate:acquire(),
            Parent ! first_acquired,
            receive release_first ->
                login_auth_gate:release(),
                receive finish_first -> ok end
            end
        end),
        receive first_acquired -> ok after 1000 -> ?assert(false) end,
        Second = spawn(fun() ->
            Result = login_auth_gate:acquire(),
            Parent ! {second_result, Result},
            case Result of ok -> login_auth_gate:release(); _ -> ok end
        end),
        wait_for_queue(Gate, 100),
        ?assertEqual(#{active => 1, queued => 1, queue_slots => 1,
                       max_active => 1, max_queue => 1,
                       admission_reserved => 2, admission_limit => 2},
                     login_auth_gate:stats()),
        ?assertEqual(overloaded, login_auth_gate:acquire()),
        First ! release_first,
        receive {second_result, ok} -> ok after 5000 -> ?assertEqual(
            #{active => 1, queued => 0, queue_slots => 0,
              max_active => 1, max_queue => 1,
              admission_reserved => 1, admission_limit => 2},
            login_auth_gate:stats())
        end,
        First ! finish_first,
        _ = Second,
        wait_for_reservations(0, 100),
        gen_server:stop(Gate)
    after
        restore_env(login_auth_max_concurrent, PreviousActive),
        restore_env(login_auth_queue_max, PreviousQueue)
    end.

wait_for_queue(_Gate, 0) ->
    ?assert(false);
wait_for_queue(Gate, Attempts) ->
    State = sys:get_state(Gate),
    case queue:len(maps:get(waiters, State)) of
        1 -> ok;
        _ -> timer:sleep(10), wait_for_queue(Gate, Attempts - 1)
    end.

wait_for_reservations(_Expected, 0) ->
    ?assertEqual(_Expected, maps:get(admission_reserved, login_auth_gate:stats()));
wait_for_reservations(Expected, Attempts) ->
    case maps:get(admission_reserved, login_auth_gate:stats()) of
        Expected -> ok;
        _ -> timer:sleep(10), wait_for_reservations(Expected, Attempts - 1)
    end.

restore_env(Key, undefined) -> application:unset_env(imdemo, Key);
restore_env(Key, {ok, Value}) -> application:set_env(imdemo, Key, Value).
