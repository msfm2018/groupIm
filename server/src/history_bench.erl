-module(history_bench).

-export([run/0, run/3]).

%% Run only in an isolated benchmark VM. This creates and deletes its own
%% temporary Mnesia schema; never point this module at a production directory.
run() ->
    run(1000000, 8, 100).

run(Count, Workers, PageSize)
        when is_integer(Count), Count > 0,
             is_integer(Workers), Workers > 0,
             is_integer(PageSize), PageSize > 0, PageSize =< 200 ->
    Dir = filename:join(
        "/tmp",
        "groupim_history_bench_" ++
            integer_to_list(erlang:unique_integer([positive]))
    ),
    ok = filelib:ensure_dir(filename:join(Dir, "placeholder")),
    ok = application:set_env(mnesia, dir, Dir),
    try
        ok = chat_db:start(),
        {ok, <<"bench_a">>, _} =
            chat_db:register(<<"bench_a">>, <<"bench-pass">>, <<"Bench A">>),
        {ok, <<"bench_b">>, _} =
            chat_db:register(<<"bench_b">>, <<"bench-pass">>, <<"Bench B">>),
        ok = chat_db:add_friend(<<"bench_a">>, <<"bench_b">>),
        Conversation = {direct, <<"bench_a">>, <<"bench_b">>},
        io:format("Starting isolated benchmark: rows=~p workers=~p page_size=~p~n",
                  [Count, Workers, PageSize]),
        WriteStarted = erlang:monotonic_time(microsecond),
        run_workers(Count, Workers),
        WriteElapsed = erlang:monotonic_time(microsecond) - WriteStarted,
        WriteSeconds = WriteElapsed / 1000000,
        io:format(
            "WRITE rows=~p workers=~p elapsed_s=~.3f throughput_msg_s=~.1f~n",
            [Count, Workers, WriteSeconds, Count / WriteSeconds]),
        report_page("newest", <<"bench_a">>, <<"bench_b">>,
                    PageSize, undefined),
        report_deep_page("middle", Conversation, <<"bench_a">>, <<"bench_b">>,
                         PageSize, Count div 2),
        report_deep_page("deep_99pct", Conversation, <<"bench_a">>, <<"bench_b">>,
                         PageSize, (Count * 99) div 100),
        ok
    after
        _ = application:stop(mnesia),
        _ = mnesia:delete_schema([node()]),
        _ = file:del_dir_r(Dir)
    end;
run(_, _, _) ->
    erlang:error(invalid_benchmark_arguments).

run_workers(Count, Workers) ->
    Parent = self(),
    Base = Count div Workers,
    Extra = Count rem Workers,
    Pids = [
        spawn_monitor(fun() ->
            N = Base + case Index =< Extra of true -> 1; false -> 0 end,
            {Micros, Errors} = timer:tc(fun() -> write_rows(N, 0) end),
            Parent ! {worker_done, self(), N, Errors, Micros}
        end)
        || Index <- lists:seq(1, Workers)
    ],
    collect_workers(Pids, 0, 0).

collect_workers([], _Written, 0) ->
    ok;
collect_workers([], Written, Errors) ->
    erlang:error({benchmark_write_errors, Written, Errors});
collect_workers(Pids, Written, Errors) ->
    receive
        {worker_done, Pid, N, WorkerErrors, _Micros} ->
            case lists:keyfind(Pid, 1, Pids) of
                {Pid, Ref} ->
                    _ = erlang:demonitor(Ref, [flush]),
                    Remaining = [Entry || Entry = {Other, _OtherRef} <- Pids,
                                           Other =/= Pid],
                    collect_workers(Remaining, Written + N,
                                    Errors + WorkerErrors);
                false ->
                    erlang:error({unknown_benchmark_worker, Pid})
            end;
        {'DOWN', _Ref, process, Pid, Reason} ->
            erlang:error({benchmark_worker_crashed, Pid, Reason})
    end.

write_rows(0, Errors) ->
    Errors;
write_rows(Remaining, Errors) ->
    NextErrors = case chat_db:save_message(
        <<"bench_a">>, <<"bench_b">>, <<"benchmark-message">>) of
        {ok, _Timestamp} -> Errors;
        _ -> Errors + 1
    end,
    write_rows(Remaining - 1, NextErrors).

report_page(Label, UserId, PeerId, PageSize, Cursor) ->
    {Micros, Result} = timer:tc(fun() ->
        case Cursor of
            undefined ->
                chat_db:history_page(UserId, PeerId, PageSize,
                                     undefined, undefined);
            #{timestamp := Ts, message_id := Id64} ->
                chat_db:history_page(UserId, PeerId, PageSize,
                                     Ts, base64:decode(Id64))
        end
    end),
    case Result of
        {ok, Page} ->
            Rows = length(maps:get(messages, Page)),
            io:format(
                "PAGE name=~s elapsed_ms=~.3f rows=~p has_more=~p~n",
                [Label, Micros / 1000, Rows, maps:get(has_more, Page)]);
        Error ->
            erlang:error({history_benchmark_page_failed, Label, Error})
    end.

report_deep_page(Label, Conversation, UserId, PeerId, PageSize, Depth) ->
    {LocateMicros, Key} = timer:tc(fun() -> locate_cursor(Conversation, Depth) end),
    case Key of
        {Conversation, Ts, Id} ->
            Cursor = #{timestamp => Ts, message_id => base64:encode(Id)},
            io:format("CURSOR name=~s locate_ms=~.3f depth=~p~n",
                      [Label, LocateMicros / 1000, Depth]),
            report_page(Label, UserId, PeerId, PageSize, Cursor);
        '$end_of_table' ->
            io:format("CURSOR name=~s unavailable depth=~p~n", [Label, Depth])
    end.

locate_cursor(Conversation, Depth) ->
    case mnesia:dirty_last(message_timeline) of
        '$end_of_table' -> '$end_of_table';
        LastKey -> walk_back(Conversation, LastKey, Depth)
    end.

walk_back(_Conversation, Key, 0) ->
    Key;
walk_back(Conversation, Key, Remaining) ->
    case mnesia:dirty_prev(message_timeline, Key) of
        {Conversation, _Ts, _Id} = Previous ->
            walk_back(Conversation, Previous, Remaining - 1);
        _ ->
            '$end_of_table'
    end.
