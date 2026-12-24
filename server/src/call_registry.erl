-module(call_registry).
-behaviour(gen_server).

-export([
    start_link/0,
    invite/5,
    accept/3,
    reject/3,
    relay/5,
    hangup/3,
    session_disconnected/2
]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2,
         terminate/2, code_change/3]).

-define(RING_TIMEOUT_MS, 45000).
-define(MAX_SIGNAL_BYTES, 65536).

start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

invite(CallerId, CallerPid, CalleeId, CallId, Media) ->
    gen_server:call(?MODULE,
        {invite, CallerId, CallerPid, CalleeId, CallId, Media}).

accept(UserId, SessionPid, CallId) ->
    gen_server:call(?MODULE, {accept, UserId, SessionPid, CallId}).

reject(UserId, SessionPid, CallId) ->
    gen_server:call(?MODULE, {reject, UserId, SessionPid, CallId}).

relay(UserId, SessionPid, CallId, SignalType, Payload) ->
    gen_server:call(?MODULE,
        {relay, UserId, SessionPid, CallId, SignalType, Payload}).

hangup(UserId, SessionPid, CallId) ->
    gen_server:call(?MODULE, {hangup, UserId, SessionPid, CallId}).

session_disconnected(UserId, SessionPid) ->
    gen_server:call(?MODULE, {session_disconnected, UserId, SessionPid}).

init([]) ->
    {ok, #{calls => #{}, users => #{}}}.

handle_call({invite, Caller, CallerPid, Callee, CallId, Media}, _From, State)
        when is_binary(Caller), is_pid(CallerPid), is_binary(Callee),
             is_binary(CallId),
             (Media =:= <<"audio">> orelse Media =:= <<"video">>) ->
    Users = maps:get(users, State),
    Calls = maps:get(calls, State),
    Valid = Caller =/= Callee andalso byte_size(CallId) >= 16
            andalso byte_size(CallId) =< 128
            andalso not maps:is_key(Caller, Users)
            andalso not maps:is_key(Callee, Users)
            andalso not maps:is_key(CallId, Calls),
    case Valid of
        false ->
            {reply, {error, busy_or_invalid}, State};
        true ->
            case chat_registry:is_online(Callee) of
                false ->
                    {reply, {error, offline}, State};
                true ->
                    Timer = erlang:send_after(?RING_TIMEOUT_MS, self(),
                                              {ring_timeout, CallId}),
                    Call = #{caller => Caller, caller_pid => CallerPid,
                             callee => Callee, callee_pid => undefined,
                             media => Media, status => ringing, timer => Timer},
                    NewState = State#{
                        calls := Calls#{CallId => Call},
                        users := Users#{Caller => CallId, Callee => CallId}
                    },
                    case chat_registry:send_to(Callee, #{
                        <<"type">> => <<"call_invite">>,
                        <<"call_id">> => CallId,
                        <<"from_user_id">> => Caller,
                        <<"media">> => Media
                    }) of
                        true ->
                            {reply, ok, NewState};
                        false ->
                            cancel_timer(Call),
                            {reply, {error, offline}, State}
                    end
            end
    end;

handle_call({accept, UserId, SessionPid, CallId}, _From, State) ->
    with_call(CallId, State,
        fun(Call, NewState) ->
            case {maps:get(callee, Call), maps:get(status, Call)} of
                {UserId, ringing} ->
                    cancel_timer(Call),
                    Updated = Call#{status := accepted,
                                    callee_pid := SessionPid,
                                    timer := undefined},
                    Calls = maps:get(calls, NewState),
                    send_pid(maps:get(caller_pid, Call), #{
                        <<"type">> => <<"call_accepted">>,
                        <<"call_id">> => CallId,
                        <<"from_user_id">> => UserId
                    }),
                    %% Other devices ringing for the same account must dismiss
                    %% their incoming-call UI after one device accepts.
                    _ = chat_registry:send_to_except(UserId, SessionPid, #{
                        <<"type">> => <<"call_taken">>,
                        <<"call_id">> => CallId
                    }),
                    {reply, {ok, maps:get(caller, Call)},
                     NewState#{calls := Calls#{CallId := Updated}}};
                _ ->
                    {reply, {error, forbidden_or_invalid_state}, NewState}
            end
        end);

handle_call({reject, UserId, SessionPid, CallId}, _From, State) ->
    with_call(CallId, State,
        fun(Call, NewState) ->
            case maps:get(callee, Call) =:= UserId andalso
                 maps:get(status, Call) =:= ringing of
                true ->
                    send_pid(maps:get(caller_pid, Call), #{
                        <<"type">> => <<"call_rejected">>,
                        <<"call_id">> => CallId,
                        <<"from_user_id">> => UserId
                    }),
                    _ = chat_registry:send_to_except(UserId, SessionPid, #{
                        <<"type">> => <<"call_rejected_elsewhere">>,
                        <<"call_id">> => CallId
                    }),
                    {reply, {ok, maps:get(caller, Call)},
                     remove_call(CallId, Call, NewState)};
                false ->
                    {reply, {error, forbidden_or_invalid_state}, NewState}
            end
        end);

handle_call({relay, UserId, SessionPid, CallId, SignalType, Payload}, _From, State)
        when is_map(Payload) ->
    with_call(CallId, State,
        fun(Call, NewState) ->
            CallerSession = SessionPid =:= maps:get(caller_pid, Call),
            CalleeSession = SessionPid =:= maps:get(callee_pid, Call),
            IsParticipant = (UserId =:= maps:get(caller, Call) andalso CallerSession)
                            orelse
                            (UserId =:= maps:get(callee, Call) andalso CalleeSession),
            AllowedRole = case SignalType of
                <<"offer">> -> UserId =:= maps:get(caller, Call) andalso CallerSession;
                <<"answer">> -> UserId =:= maps:get(callee, Call) andalso CalleeSession;
                <<"ice">> -> IsParticipant;
                _ -> false
            end,
            EncodedSize = byte_size(jsx:encode(Payload)),
            case IsParticipant andalso AllowedRole andalso
                 maps:get(status, Call) =:= accepted andalso
                 EncodedSize > 0 andalso EncodedSize =< ?MAX_SIGNAL_BYTES of
                true ->
                    PeerPid = case CallerSession of
                        true -> maps:get(callee_pid, Call);
                        false -> maps:get(caller_pid, Call)
                    end,
                    send_pid(PeerPid, #{
                        <<"type">> => <<"call_signal">>,
                        <<"call_id">> => CallId,
                        <<"from_user_id">> => UserId,
                        <<"signal_type">> => SignalType,
                        <<"payload">> => Payload
                    }),
                    {reply, ok, NewState};
                false ->
                    {reply, {error, invalid_signal_or_forbidden}, NewState}
            end
        end);

handle_call({hangup, UserId, SessionPid, CallId}, _From, State) ->
    with_call(CallId, State,
        fun(Call, NewState) ->
            CallerSession = UserId =:= maps:get(caller, Call) andalso
                            SessionPid =:= maps:get(caller_pid, Call),
            CalleeSession = UserId =:= maps:get(callee, Call) andalso
                            SessionPid =:= maps:get(callee_pid, Call),
            case CallerSession orelse CalleeSession of
                true ->
                    PeerPid = case CallerSession of
                        true -> maps:get(callee_pid, Call);
                        false -> maps:get(caller_pid, Call)
                    end,
                    HangupPayload = #{
                        <<"type">> => <<"call_hangup">>,
                        <<"call_id">> => CallId,
                        <<"from_user_id">> => UserId
                    },
                    case {CallerSession, maps:get(callee_pid, Call)} of
                        {true, undefined} ->
                            _ = chat_registry:send_to(maps:get(callee, Call),
                                                       HangupPayload);
                        _ ->
                            send_pid(PeerPid, HangupPayload)
                    end,
                    {reply, ok, remove_call(CallId, Call, NewState)};
                false ->
                    {reply, {error, forbidden}, NewState}
            end
        end);

handle_call({session_disconnected, UserId, SessionPid}, _From, State) ->
    case maps:find(UserId, maps:get(users, State)) of
        error ->
            {reply, ok, State};
        {ok, CallId} ->
            Call = maps:get(CallId, maps:get(calls, State)),
            CallerSession = UserId =:= maps:get(caller, Call) andalso
                            SessionPid =:= maps:get(caller_pid, Call),
            CalleeSession = UserId =:= maps:get(callee, Call) andalso
                            SessionPid =:= maps:get(callee_pid, Call),
            case CallerSession orelse CalleeSession of
                false ->
                    {reply, ok, State};
                true ->
                    PeerPid = case CallerSession of
                        true -> case maps:get(callee_pid, Call) of
                            undefined -> undefined;
                            Pid -> Pid
                        end;
                        false -> maps:get(caller_pid, Call)
                    end,
                    DisconnectPayload = #{
                        <<"type">> => <<"call_peer_disconnected">>,
                        <<"call_id">> => CallId,
                        <<"from_user_id">> => UserId
                    },
                    case {CallerSession, maps:get(callee_pid, Call)} of
                        {true, undefined} ->
                            _ = chat_registry:send_to(maps:get(callee, Call),
                                                       DisconnectPayload);
                        _ ->
                            send_pid(PeerPid, DisconnectPayload)
                    end,
                    {reply, ok, remove_call(CallId, Call, State)}
            end
    end;

handle_call(_Request, _From, State) ->
    {reply, {error, invalid_request}, State}.

handle_cast(_Message, State) ->
    {noreply, State}.

handle_info({ring_timeout, CallId}, State) ->
    case maps:find(CallId, maps:get(calls, State)) of
        {ok, Call} when map_get(status, Call) =:= ringing ->
            Payload = #{<<"type">> => <<"call_timeout">>,
                        <<"call_id">> => CallId},
            send_pid(maps:get(caller_pid, Call), Payload),
            _ = chat_registry:send_to(maps:get(callee, Call), Payload),
            {noreply, remove_call(CallId, Call, State)};
        _ ->
            {noreply, State}
    end;
handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, _State) -> ok.
code_change(_OldVersion, State, _Extra) -> {ok, State}.

with_call(CallId, State, Fun) ->
    case maps:find(CallId, maps:get(calls, State)) of
        {ok, Call} -> Fun(Call, State);
        error -> {reply, {error, not_found}, State}
    end.

remove_call(CallId, Call, State) ->
    cancel_timer(Call),
    Calls = maps:remove(CallId, maps:get(calls, State)),
    Users0 = maps:get(users, State),
    Users = maps:remove(maps:get(callee, Call),
                        maps:remove(maps:get(caller, Call), Users0)),
    State#{calls := Calls, users := Users}.

cancel_timer(#{timer := Timer}) when is_reference(Timer) ->
    _ = erlang:cancel_timer(Timer),
    ok;
cancel_timer(_) -> ok.

send_pid(Pid, Data) when is_pid(Pid), is_map(Data) ->
    Pid ! {ws_send, Data},
    ok;
send_pid(_, _) ->
    ok.
