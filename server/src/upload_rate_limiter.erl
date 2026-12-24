-module(upload_rate_limiter).
-behaviour(gen_server).

-export([start_link/0, allow_attempt/2]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2,
         terminate/2, code_change/3]).

-define(CLEANUP_MESSAGE, cleanup).

start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

allow_attempt(IP, UserId) ->
    gen_server:call(?MODULE, {allow_attempt, IP, account_key(UserId)}).

init([]) ->
    WindowMs = positive_env(upload_rate_limit_window_ms, 60000),
    PairLimit = positive_env(upload_rate_limit_pair_max, 10),
    IpLimit = positive_env(upload_rate_limit_ip_max, 60),
    CleanupRef = erlang:send_after(WindowMs, self(), ?CLEANUP_MESSAGE),
    {ok, #{window_ms => WindowMs,
           pair_limit => PairLimit,
           ip_limit => IpLimit,
           pair_attempts => #{},
           ip_attempts => #{},
           cleanup_ref => CleanupRef}}.

handle_call({allow_attempt, IP, AccountKey}, _From, State) ->
    Now = erlang:monotonic_time(millisecond),
    WindowMs = maps:get(window_ms, State),
    Cutoff = Now - WindowMs,
    PairAttempts0 = maps:get(pair_attempts, State),
    IpAttempts0 = maps:get(ip_attempts, State),
    {PairRecent, PairRetry} = bucket_status(
        maps:get({IP, AccountKey}, PairAttempts0, []),
        maps:get(pair_limit, State), Cutoff, Now, WindowMs),
    {IpRecent, IpRetry} = bucket_status(
        maps:get(IP, IpAttempts0, []),
        maps:get(ip_limit, State), Cutoff, Now, WindowMs),
    PairAttempts = put_or_remove({IP, AccountKey}, PairRecent, PairAttempts0),
    IpAttempts = put_or_remove(IP, IpRecent, IpAttempts0),
    case {PairRetry, IpRetry} of
        {0, 0} ->
            {reply, ok,
             State#{pair_attempts := PairAttempts#{{IP, AccountKey} => [Now | PairRecent]},
                    ip_attempts := IpAttempts#{IP => [Now | IpRecent]}}};
        _ ->
            RetryMs = erlang:max(PairRetry, IpRetry),
            RetrySeconds = erlang:max(1, (RetryMs + 999) div 1000),
            {reply, {error, RetrySeconds},
             State#{pair_attempts := PairAttempts, ip_attempts := IpAttempts}}
    end;
handle_call(_Request, _From, State) ->
    {reply, {error, bad_request}, State}.

handle_cast(_Message, State) ->
    {noreply, State}.

handle_info(?CLEANUP_MESSAGE, State) ->
    Now = erlang:monotonic_time(millisecond),
    Cutoff = Now - maps:get(window_ms, State),
    PairAttempts = prune_map(maps:get(pair_attempts, State), Cutoff),
    IpAttempts = prune_map(maps:get(ip_attempts, State), Cutoff),
    WindowMs = maps:get(window_ms, State),
    CleanupRef = erlang:send_after(WindowMs, self(), ?CLEANUP_MESSAGE),
    {noreply, State#{pair_attempts := PairAttempts,
                     ip_attempts := IpAttempts,
                     cleanup_ref := CleanupRef}};
handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, State) ->
    _ = erlang:cancel_timer(maps:get(cleanup_ref, State)),
    ok.

code_change(_OldVersion, State, _Extra) ->
    {ok, State}.

account_key(Value) when is_binary(Value), byte_size(Value) =< 64 ->
    Value;
account_key(Value) when is_binary(Value) ->
    binary:part(Value, 0, 64);
account_key(_) ->
    <<>>.

positive_env(Key, Default) ->
    case application:get_env(imdemo, Key, Default) of
        Value when is_integer(Value), Value > 0 -> Value;
        _ -> Default
    end.

bucket_status(Attempts, Limit, Cutoff, Now, WindowMs) ->
    Recent = [Timestamp || Timestamp <- Attempts, Timestamp > Cutoff],
    case length(Recent) >= Limit of
        true ->
            Oldest = lists:last(Recent),
            {Recent, erlang:max(1, Oldest + WindowMs - Now)};
        false ->
            {Recent, 0}
    end.

put_or_remove(Key, [], Map) ->
    maps:remove(Key, Map);
put_or_remove(Key, Values, Map) ->
    Map#{Key => Values}.

prune_map(Map, Cutoff) ->
    maps:fold(
        fun(Key, Attempts, Acc) ->
            case [Timestamp || Timestamp <- Attempts, Timestamp > Cutoff] of
                [] -> Acc;
                Recent -> Acc#{Key => Recent}
            end
        end,
        #{},
        Map).
