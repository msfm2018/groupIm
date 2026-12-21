-module(call_registry).
-behaviour(gen_server).

-export([
    start_link/0,
    invite/4,
    accept/2,
    reject/2,
    relay/4,
    hangup/2,
    user_disconnected/1
]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2,
         terminate/2, code_change/3]).

-define(RING_TIMEOUT_MS, 45000).
-define(MAX_SIGNAL_BYTES, 65536).

start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

invite(CallerId, CalleeId, CallId, Media) ->
    gen_server:call(?MODULE, {invite, CallerId, CalleeId, CallId, Media}).

accept(UserId, CallId) ->
    gen_server:call(?MODULE, {accept, UserId, CallId}).

reject(UserId, CallId) ->
    gen_server:call(?MODULE, {reject, UserId, CallId}).

relay(UserId, CallId, SignalType, Payload) ->
    gen_server:call(?MODULE, {relay, UserId, CallId, SignalType, Payload}).

hangup(UserId, CallId) ->
    gen_server:call(?MODULE, {hangup, UserId, CallId}).

user_disconnected(UserId) ->
    gen_server:call(?MODULE, {user_disconnected, UserId}).

init([]) ->
    {ok, #{calls => #{}, users => #{}}}.

handle_call({invite, Caller, Callee, CallId, Media}, _From, State)
        when is_binary(Caller), is_binary(Callee), is_binary(CallId),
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
                    Call = #{caller => Caller, callee => Callee,
                             media => Media, status => ringing, timer => Timer},
                    NewState = State#{
                        calls := Calls#{CallId => Call},
                        users := Users#{Caller => CallId, Callee => CallId}
                    },
                    _ = chat_registry:send_to(Callee, #{
                        <<"type">> => <<"call_invite">>,
                        <<"call_id">> => CallId,
                        <<"from_user_id">> => Caller,
                        <<"media">> => Media
                    }),
                    {reply, ok, NewState}
            end
    end;
handle_call({accept, UserId, CallId}, _From, State) ->
    with_call(CallId, State,
        fun(Call, NewState) ->
            case {maps:get(callee, Call), maps:get(status, Call)} of
                {UserId, ringing} ->
                    cancel_timer(Call),
                    Updated = Call#{status := accepted, timer := undefined},
                    Calls = maps:get(calls, NewState),
                    _ = chat_registry:send_to(maps:get(caller, Call), #{
                        <<"type">> => <<"call_accepted">>,
                        <<"call_id">> => CallId,
                        <<"from_user_id">> => UserId
                    }),
                    {reply, {ok, maps:get(caller, Call)},
                     NewState#{calls := Calls#{CallId := Updated}}};
                _ ->
                    {reply, {error, forbidden_or_invalid_state}, NewState}
            end
        end);
handle_call({reject, UserId, CallId}, _From, State) ->
    with_call(CallId, State,
        fun(Call, NewState) ->
            case maps:get(callee, Call) =:= UserId andalso
                 maps:get(status, Call) =:= ringing of
                true ->
                    Peer = maps:get(caller, Call),
                    _ = chat_registry:send_to(Peer, #{
                        <<"type">> => <<"call_rejected">>,
                        <<"call_id">> => CallId,
                        <<"from_user_id">> => UserId
                    }),
                    {reply, {ok, Peer}, remove_call(CallId, Call, NewState)};
                false ->
                    {reply, {error, forbidden_or_invalid_state}, NewState}
            end
        end);
handle_call({relay, UserId, CallId, SignalType, Payload}, _From, State)
        when is_map(Payload) ->
    with_call(CallId, State,
        fun(Call, NewState) ->
            Caller = maps:get(caller, Call),
            Callee = maps:get(callee, Call),
            IsCaller = UserId =:= Caller,
            IsParticipant = IsCaller orelse UserId =:= Callee,
            AllowedRole = case SignalType of
                <<"offer">> -> IsCaller;
                <<"answer">> -> not IsCaller andalso UserId =:= Callee;
                <<"ice">> -> IsParticipant;
                _ -> false
            end,
            EncodedSize = byte_size(jsx:encode(Payload)),
            case IsParticipant andalso AllowedRole andalso
                 maps:get(status, Call) =:= accepted andalso
                 EncodedSize > 0 andalso EncodedSize =< ?MAX_SIGNAL_BYTES of
                true ->
                    Peer = case IsCaller of true -> Callee; false -> Caller end,
                    _ = chat_registry:send_to(Peer, #{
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
handle_call({hangup, UserId, CallId}, _From, State) ->
    with_call(CallId, State,
        fun(Call, NewState) ->
            Caller = maps:get(caller, Call),
            Callee = maps:get(callee, Call),
            case UserId =:= Caller orelse UserId =:= Callee of
                true ->
                    Peer = case UserId =:= Caller of true -> Callee; false -> Caller end,
                    _ = chat_registry:send_to(Peer, #{
                        <<"type">> => <<"call_hangup">>,
                        <<"call_id">> => CallId,
                        <<"from_user_id">> => UserId
                    }),
                    {reply, {ok, Peer}, remove_call(CallId, Call, NewState)};
                false ->
                    {reply, {error, forbidden}, NewState}
            end
        end);
handle_call({user_disconnected, UserId}, _From, State) ->
    case maps:find(UserId, maps:get(users, State)) of
        error ->
            {reply, ok, State};
        {ok, CallId} ->
            Call = maps:get(CallId, maps:get(calls, State)),
            Peer = case UserId =:= maps:get(caller, Call) of
                true -> maps:get(callee, Call);
                false -> maps:get(caller, Call)
            end,
            _ = chat_registry:send_to(Peer, #{
                <<"type">> => <<"call_peer_disconnected">>,
                <<"call_id">> => CallId,
                <<"from_user_id">> => UserId
            }),
            {reply, ok, remove_call(CallId, Call, State)}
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
            _ = chat_registry:send_to(maps:get(caller, Call), Payload),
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
