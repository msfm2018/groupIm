-module(upload_maintenance).
-behaviour(gen_server).

-export([start_link/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2,
         terminate/2, code_change/3]).

start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

init([]) ->
    Interval = positive_env(upload_cleanup_interval_ms, 300000),
    Timer = erlang:send_after(Interval, self(), cleanup_uploads),
    {ok, #{interval => Interval, timer => Timer}}.

handle_call(_Request, _From, State) ->
    {reply, {error, bad_request}, State}.

handle_cast(_Message, State) ->
    {noreply, State}.

handle_info(cleanup_uploads, State) ->
    ReservationTTL = positive_env(upload_reservation_ttl_ms, 3600000),
    OrphanTTL = positive_env(upload_orphan_ttl_ms, 86400000),
    _ = try upload_handler:cleanup_stale_uploads(ReservationTTL)
        catch _:_ -> ok
        end,
    _ = try upload_handler:cleanup_orphan_uploads(OrphanTTL)
        catch _:_ -> ok
        end,
    Interval = maps:get(interval, State),
    Timer = erlang:send_after(Interval, self(), cleanup_uploads),
    {noreply, State#{timer := Timer}};
handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, State) ->
    _ = erlang:cancel_timer(maps:get(timer, State)),
    ok.

code_change(_OldVersion, State, _Extra) ->
    {ok, State}.

positive_env(Key, Default) ->
    case application:get_env(imdemo, Key, Default) of
        Value when is_integer(Value), Value > 0 -> Value;
        _ -> Default
    end.
