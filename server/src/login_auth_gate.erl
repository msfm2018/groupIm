-module(login_auth_gate).
-behaviour(gen_server).

-export([start_link/0, acquire/0, release/0, stats/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2,
         terminate/2, code_change/3]).

start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

%% Requests wait in a bounded FIFO queue. The caller process is monitored so
%% disconnected/timed-out HTTP requests cannot leak queue entries or permits.
acquire() ->
    gen_server:call(?MODULE, acquire, infinity).

release() ->
    gen_server:cast(?MODULE, {release, self()}).

%% Lightweight operational snapshot for load tests and node monitoring.
stats() ->
    gen_server:call(?MODULE, stats).

init([]) ->
    {ok, #{
        max_active => positive_env(login_auth_max_concurrent, 64),
        max_queue => positive_env(login_auth_queue_max, 100000),
        active => #{},
        waiters => queue:new(),
        queued => 0,
        queue_slots => 0,
        waiter_refs => #{}
    }}.

handle_call(stats, _From, State) ->
    {reply, #{active => map_size(maps:get(active, State)),
              queued => maps:get(queued, State),
              queue_slots => maps:get(queue_slots, State),
              max_active => maps:get(max_active, State),
              max_queue => maps:get(max_queue, State)}, State};
handle_call(acquire, From = {Pid, _Tag}, State) ->
    Active = maps:get(active, State),
    case map_size(Active) < maps:get(max_active, State) of
        true ->
            Ref = erlang:monitor(process, Pid),
            {reply, ok, State#{active := Active#{Pid => Ref}}};
        false ->
            Waiters = maps:get(waiters, State),
            case maps:get(queue_slots, State) < maps:get(max_queue, State) of
                true ->
                    Ref = erlang:monitor(process, Pid),
                    Entry = {Pid, From, Ref},
                    {noreply, State#{
                        waiters := queue:in(Entry, Waiters),
                        queued := maps:get(queued, State) + 1,
                        queue_slots := maps:get(queue_slots, State) + 1,
                        waiter_refs := (maps:get(waiter_refs, State))#{Ref => Pid}
                    }};
                false ->
                    {reply, overloaded, State}
            end
    end;
handle_call(_Request, _From, State) ->
    {reply, {error, bad_request}, State}.

handle_cast({release, Pid}, State) ->
    Active = maps:get(active, State),
    case maps:take(Pid, Active) of
        {Ref, Remaining} ->
            erlang:demonitor(Ref, [flush]),
            {noreply, dispatch(State#{active := Remaining})};
        error ->
            {noreply, State}
    end;
handle_cast(_Message, State) ->
    {noreply, State}.

handle_info({'DOWN', Ref, process, Pid, _Reason}, State) ->
    Active = maps:get(active, State),
    case maps:find(Pid, Active) of
        {ok, Ref} ->
            {noreply, dispatch(State#{active := maps:remove(Pid, Active)})};
        _ ->
            WaiterRefs = maps:get(waiter_refs, State),
            case maps:find(Ref, WaiterRefs) of
                {ok, Pid} ->
                    %% Leave a tombstone in the FIFO. Removing an arbitrary
                    %% queue entry would make mass disconnects O(n^2).
                    {noreply, State#{
                        queued := erlang:max(0, maps:get(queued, State) - 1),
                        waiter_refs := maps:remove(Ref, WaiterRefs)
                    }};
                _ ->
                    {noreply, State}
            end
    end;
handle_info(_Info, State) ->
    {noreply, State}.

dispatch(State) ->
    Active = maps:get(active, State),
    case map_size(Active) < maps:get(max_active, State) of
        false -> State;
        true ->
            case queue:out(maps:get(waiters, State)) of
                {empty, _} -> State;
                {{value, {Pid, From, Ref}}, RemainingQueue} ->
                    WaiterRefs = maps:get(waiter_refs, State),
                    SlotsState = State#{
                        waiters := RemainingQueue,
                        queue_slots := erlang:max(0, maps:get(queue_slots, State) - 1)
                    },
                    case maps:find(Ref, WaiterRefs) of
                        {ok, Pid} ->
                            case is_process_alive(Pid) of
                                true ->
                                    gen_server:reply(From, ok),
                                    dispatch(SlotsState#{
                                        active := Active#{Pid => Ref},
                                        queued := erlang:max(0, maps:get(queued, State) - 1),
                                        waiter_refs := maps:remove(Ref, WaiterRefs)
                                    });
                                false ->
                                    erlang:demonitor(Ref, [flush]),
                                    dispatch(SlotsState#{
                                        queued := erlang:max(0, maps:get(queued, State) - 1),
                                        waiter_refs := maps:remove(Ref, WaiterRefs)
                                    })
                            end;
                        error ->
                            %% The caller exited and its DOWN signal already
                            %% decremented the live queue count.
                            dispatch(SlotsState)
                    end
            end
    end.

positive_env(Key, Default) ->
    case application:get_env(imdemo, Key, Default) of
        Value when is_integer(Value), Value > 0 -> Value;
        _ -> Default
    end.

terminate(_Reason, _State) ->
    ok.

code_change(_OldVersion, State, _Extra) ->
    {ok, State}.
