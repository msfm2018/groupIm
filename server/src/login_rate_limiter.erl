-module(login_rate_limiter).
-behaviour(gen_server).

-export([start_link/0, allow_attempt/2, record_failure/2, reset_account/2, allow_registration/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2,
         terminate/2, code_change/3]).

-define(CLEANUP_MESSAGE, cleanup).
-define(OVERFLOW_PAIR, '$overflow_pair').
-define(OVERFLOW_IP, '$overflow_ip').
-define(OVERFLOW_REGISTRATION, '$overflow_registration').

start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

%% Check whether a source/account pair is currently blocked. Successful
%% attempts do not consume failure-rate budget.
allow_attempt(IP, Username) ->
    gen_server:call(?MODULE, {allow_attempt, IP, account_key(Username)}).

%% Record only an actual authentication failure. There is deliberately no
%% account-only bucket: one attacker must not lock a victim out from every
%% other network.
record_failure(IP, Username) ->
    gen_server:call(?MODULE, {record_failure, IP, account_key(Username)}).

%% Clear only the successful account pair. Keep the IP bucket so a client
%% cannot evade the source-wide limit by rotating account names.
reset_account(IP, Username) ->
    gen_server:call(?MODULE, {reset_account, IP, account_key(Username)}).

allow_registration(IP) ->
    gen_server:call(?MODULE, {allow_registration, IP}).

init([]) ->
    WindowMs = positive_env(login_rate_limit_window_ms, 60000),
    PairLimit = positive_env(login_rate_limit_pair_max, 5),
    IpLimit = positive_env(login_rate_limit_ip_max, 30),
    RegistrationWindowMs = positive_env(registration_rate_limit_window_ms, 60000),
    RegistrationIpLimit = positive_env(registration_rate_limit_ip_max, 5),
    CleanupRef = erlang:send_after(WindowMs, self(), ?CLEANUP_MESSAGE),
    {ok, #{window_ms => WindowMs,
           pair_limit => PairLimit,
           ip_limit => IpLimit,
           pair_attempts => #{},
           ip_attempts => #{},
           max_pair_keys => positive_env(login_rate_limit_pair_max_keys, 150000),
           max_ip_keys => positive_env(login_rate_limit_ip_max_keys, 50000),
           registration_window_ms => RegistrationWindowMs,
           registration_ip_limit => RegistrationIpLimit,
           registration_attempts => #{},
           max_registration_keys => positive_env(registration_rate_limit_ip_max_keys, 5000),
           cleanup_ref => CleanupRef}}.

handle_call({allow_attempt, IP, AccountKey}, _From, State) ->
    Now = erlang:monotonic_time(millisecond),
    Cutoff = Now - maps:get(window_ms, State),
    PairAttempts = maps:get(pair_attempts, State),
    IpAttempts = maps:get(ip_attempts, State),
    PairKey = bounded_key({IP, AccountKey}, PairAttempts,
        maps:get(max_pair_keys, State), ?OVERFLOW_PAIR),
    IpKey = bounded_key(IP, IpAttempts,
        maps:get(max_ip_keys, State), ?OVERFLOW_IP),
    {_PairRecent, PairRetry} = bucket_status(
        maps:get(PairKey, PairAttempts, []),
        maps:get(pair_limit, State), Cutoff, Now, maps:get(window_ms, State)),
    {_IpRecent, IpRetry} = bucket_status(
        maps:get(IpKey, IpAttempts, []),
        maps:get(ip_limit, State), Cutoff, Now, maps:get(window_ms, State)),
    case {PairRetry, IpRetry} of
        {0, 0} -> {reply, ok, State};
        _ ->
            RetrySeconds = erlang:max(1,
                (erlang:max(PairRetry, IpRetry) + 999) div 1000),
            {reply, {error, RetrySeconds}, State}
    end;
handle_call({record_failure, IP, AccountKey}, _From, State) ->
    Now = erlang:monotonic_time(millisecond),
    Cutoff = Now - maps:get(window_ms, State),
    WindowMs = maps:get(window_ms, State),
    PairAttempts0 = maps:get(pair_attempts, State),
    IpAttempts0 = maps:get(ip_attempts, State),
    PairKey = bounded_key({IP, AccountKey}, PairAttempts0,
        maps:get(max_pair_keys, State), ?OVERFLOW_PAIR),
    IpKey = bounded_key(IP, IpAttempts0,
        maps:get(max_ip_keys, State), ?OVERFLOW_IP),
    {PairRecent, _} = bucket_status(maps:get(PairKey, PairAttempts0, []),
        maps:get(pair_limit, State), Cutoff, Now, WindowMs),
    {IpRecent, _} = bucket_status(maps:get(IpKey, IpAttempts0, []),
        maps:get(ip_limit, State), Cutoff, Now, WindowMs),
    {reply, ok, State#{
        pair_attempts := PairAttempts0#{PairKey => [Now | PairRecent]},
        ip_attempts := IpAttempts0#{IpKey => [Now | IpRecent]}}};
handle_call({reset_account, IP, AccountKey}, _From, State) ->
    PairAttempts = maps:remove({IP, AccountKey}, maps:get(pair_attempts, State)),
    {reply, ok, State#{pair_attempts := PairAttempts}};
handle_call({allow_registration, IP}, _From, State) ->
    Now = erlang:monotonic_time(millisecond),
    WindowMs = maps:get(registration_window_ms, State),
    Cutoff = Now - WindowMs,
    Attempts0 = maps:get(registration_attempts, State),
    RegistrationBucketKey = bounded_key(IP, Attempts0,
        maps:get(max_registration_keys, State), ?OVERFLOW_REGISTRATION),
    {Recent, RetryMs} = bucket_status(
        maps:get(RegistrationBucketKey, Attempts0, []),
        maps:get(registration_ip_limit, State), Cutoff, Now, WindowMs),
    Attempts = put_or_remove(RegistrationBucketKey, Recent, Attempts0),
    case RetryMs of
        0 ->
            {reply, ok,
             State#{registration_attempts := Attempts#{RegistrationBucketKey => [Now | Recent]}}};
        _ ->
            RetrySeconds = erlang:max(1, (RetryMs + 999) div 1000),
            {reply, {error, RetrySeconds},
             State#{registration_attempts := Attempts}}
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
    RegistrationCutoff = Now - maps:get(registration_window_ms, State),
    RegistrationAttempts = prune_map(
        maps:get(registration_attempts, State), RegistrationCutoff),
    WindowMs = maps:get(window_ms, State),
    CleanupRef = erlang:send_after(WindowMs, self(), ?CLEANUP_MESSAGE),
    {noreply, State#{pair_attempts := PairAttempts,
                     ip_attempts := IpAttempts,
                     registration_attempts := RegistrationAttempts,
                     cleanup_ref := CleanupRef}};
handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, State) ->
    _ = erlang:cancel_timer(maps:get(cleanup_ref, State)),
    ok.

code_change(_OldVersion, State, _Extra) ->
    {ok, State}.

account_key(Username) when is_binary(Username), byte_size(Username) =< 64 ->
    Username;
account_key(Username) when is_binary(Username) ->
    binary:part(Username, 0, 64);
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

bounded_key(Key, Map, MaxKeys, OverflowKey) ->
    case maps:is_key(Key, Map) orelse maps:size(Map) < MaxKeys of
        true -> Key;
        false -> OverflowKey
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
