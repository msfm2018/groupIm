-module(call_registry_tests).

-include_lib("eunit/include/eunit.hrl").

call_signaling_is_session_bound_test_() ->
    {setup, fun setup/0, fun cleanup/1,
     fun(Context) -> ?_test(call_signaling_is_session_bound(Context)) end}.

setup() ->
    PgOwned = case whereis(pg) of
        undefined ->
            {ok, PgPid} = pg:start_link(),
            unlink(PgPid),
            true;
        _ ->
            false
    end,
    TableOwned = ets:info(imdemo_online_users) =:= undefined,
    chat_registry:ensure_started(),
    RegistryOwned = case whereis(call_registry) of
        undefined ->
            {ok, RegistryPid} = call_registry:start_link(),
            unlink(RegistryPid),
            true;
        _ ->
            false
    end,
    #{pg_owned => PgOwned, registry_owned => RegistryOwned,
      table_owned => TableOwned}.

cleanup(Context) ->
    case maps:get(registry_owned, Context) of
        true -> _ = catch gen_server:stop(call_registry);
        false -> ok
    end,
    case maps:get(pg_owned, Context) of
        true -> _ = catch gen_server:stop(pg);
        false -> ok
    end,
    case maps:get(table_owned, Context) of
        true -> _ = catch ets:delete(imdemo_online_users);
        false -> ok
    end,
    ok.

call_signaling_is_session_bound(_Context) ->
    CallerId = <<"call_caller">>,
    CalleeId = <<"call_callee">>,
    CallId = <<"test-call-0123456789abcdef">>,
    Parent = self(),

    ok = chat_registry:register(CallerId, <<"Caller">>),
    CalleePid = spawn(fun() ->
        ok = chat_registry:register(CalleeId, <<"Callee">>),
        Parent ! {callee_ready, self()},
        peer_loop(Parent)
    end),
    receive {callee_ready, CalleePid} -> ok after 2000 ->
        erlang:error(callee_registration_timeout)
    end,

    ?assertEqual(ok, call_registry:invite(
        CallerId, self(), CalleeId, CallId, <<"video">>)),
    receive
        {peer_message, #{<<"type">> := <<"call_invite">>,
                         <<"call_id">> := CallId}} -> ok
    after 2000 ->
        erlang:error(call_invite_not_delivered)
    end,

    ?assertMatch({ok, CallerId},
        call_registry:accept(CalleeId, CalleePid, CallId)),
    receive
        {ws_send, #{<<"type">> := <<"call_accepted">>,
                    <<"call_id">> := CallId}} -> ok
    after 2000 ->
        erlang:error(call_accept_not_delivered)
    end,

    Offer = #{<<"sdp">> => <<"offer-sdp">>, <<"type">> => <<"offer">>},
    ?assertEqual(ok, call_registry:relay(
        CallerId, self(), CallId, <<"offer">>, Offer)),
    receive
        {peer_message, #{<<"type">> := <<"call_signal">>,
                         <<"signal_type">> := <<"offer">>}} -> ok
    after 2000 ->
        erlang:error(call_offer_not_relayed)
    end,

    FakeSession = spawn(fun() -> receive stop -> ok end end),
    ?assertEqual({error, invalid_signal_or_forbidden},
        call_registry:relay(CallerId, FakeSession, CallId, <<"ice">>,
                            #{<<"candidate">> => <<"forged">>})),
    FakeSession ! stop,

    Answer = #{<<"sdp">> => <<"answer-sdp">>, <<"type">> => <<"answer">>},
    ?assertEqual(ok, call_registry:relay(
        CalleeId, CalleePid, CallId, <<"answer">>, Answer)),
    receive
        {ws_send, #{<<"type">> := <<"call_signal">>,
                    <<"signal_type">> := <<"answer">>}} -> ok
    after 2000 ->
        erlang:error(call_answer_not_relayed)
    end,

    ?assertEqual(ok, call_registry:hangup(CallerId, self(), CallId)),
    receive
        {peer_message, #{<<"type">> := <<"call_hangup">>,
                         <<"call_id">> := CallId}} -> ok
    after 2000 ->
        erlang:error(call_hangup_not_delivered)
    end,

    CalleePid ! stop_peer,
    chat_registry:unregister(CallerId),
    ok.

peer_loop(Parent) ->
    receive
        {ws_send, Data} ->
            Parent ! {peer_message, Data},
            peer_loop(Parent);
        stop_peer ->
            chat_registry:unregister(<<"call_callee">>),
            ok
    end.
