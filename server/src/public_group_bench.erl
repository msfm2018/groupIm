-module(public_group_bench).

-export([run/0, run/4]).

%% Run only in an isolated benchmark VM. This creates and deletes its own
%% temporary Mnesia schema; never point this module at a production directory.
run() ->
    run(1000000, 8, 8, 500).

run(Count, Writers, Readers, PageSize)
        when is_integer(Count), Count > 0,
             is_integer(Writers), Writers > 0, Writers =< 64,
             is_integer(Readers), Readers > 0, Readers =< 128,
             is_integer(PageSize), PageSize > 0, PageSize =< 500 ->
    Dir = filename:join(
        "/tmp",
        "groupim_public_group_bench_" ++
            integer_to_list(erlang:unique_integer([positive]))
    ),
    ok = filelib:ensure_dir(filename:join(Dir, "placeholder")),
    ok = application:set_env(mnesia, dir, Dir),
    try
        ok = chat_db:start(),
        WriterDevices = prepare_writer_devices(Writers),
        ReaderDevices = prepare_reader_devices(Readers),
        io:format(
            "Starting isolated public-group benchmark: messages=~p writers=~p reader_accounts=~p reader_devices=~p page_size=~p~n",
            [Count, Writers, Readers, length(ReaderDevices), PageSize]),
        WriteStarted = erlang:monotonic_time(microsecond),
        run_writers(Count, WriterDevices),
        WriteElapsed = erlang:monotonic_time(microsecond) - WriteStarted,
        WriteSeconds = WriteElapsed / 1000000,
        Stored = mnesia:table_info(public_group_messages, size),
        io:format(
            "PUBLIC_WRITE rows=~p stored=~p workers=~p elapsed_s=~.3f throughput_msg_s=~.1f ack_gap_rows=~p~n",
            [Count, Stored, Writers, WriteSeconds,
             Count / WriteSeconds, mnesia:table_info(public_group_ack_gaps, size)]),
        case Stored =:= Count of
            true -> ok;
            false -> erlang:error({public_group_row_count_mismatch, Count, Stored})
        end,
        %% Every sender device catches up through every other sender's messages.
        %% Its own interleaved messages are represented by ACK-gap rows and
        %% must be consumed as the contiguous cursor advances.
        verify_all_writer_gap_catch_up(WriterDevices, PageSize),
        Pages = read_first_pages(ReaderDevices, PageSize, Count),
        verify_and_ack_pages(Pages, PageSize, Count),
        ok
    after
        _ = application:stop(mnesia),
        _ = mnesia:delete_schema([node()]),
        _ = file:del_dir_r(Dir)
    end;
run(_, _, _, _) ->
    erlang:error(invalid_benchmark_arguments).

prepare_writer_devices(Count) ->
    [
        begin
            UserId = <<"pg_writer_", (integer_to_binary(Index))/binary>>,
            DeviceId = <<"pg-writer-device-", (integer_to_binary(Index))/binary>>,
            register_benchmark_account(UserId),
            ok = chat_db:register_device(UserId, DeviceId),
            {UserId, DeviceId}
        end
        || Index <- lists:seq(1, Count)
    ].

prepare_reader_devices(Count) ->
    lists:append([
        begin
            UserId = <<"pg_reader_", (integer_to_binary(Index))/binary>>,
            DeviceA = <<"pg-reader-device-a-", (integer_to_binary(Index))/binary>>,
            DeviceB = <<"pg-reader-device-b-", (integer_to_binary(Index))/binary>>,
            register_benchmark_account(UserId),
            ok = chat_db:register_device(UserId, DeviceA),
            ok = chat_db:register_device(UserId, DeviceB),
            [{UserId, DeviceA}, {UserId, DeviceB}]
        end
        || Index <- lists:seq(1, Count)
    ]).

register_benchmark_account(UserId) ->
    {ok, UserId, _Nickname} =
        chat_db:register(UserId, <<"benchmark-secret-123">>, <<"Benchmark">>),
    ok.

run_writers(Count, WriterDevices) ->
    WorkerCount = length(WriterDevices),
    Base = Count div WorkerCount,
    Extra = Count rem WorkerCount,
    Tasks = [
        {UserId, DeviceId,
         Base + case Index =< Extra of true -> 1; false -> 0 end}
        || {{UserId, DeviceId}, Index} <-
               lists:zip(WriterDevices, lists:seq(1, WorkerCount))
    ],
    Parent = self(),
    Workers = [
        spawn_monitor(fun() ->
            Errors = write_public_rows(N, UserId, DeviceId, 0),
            Parent ! {public_writer_done, self(), N, Errors}
        end)
        || {UserId, DeviceId, N} <- Tasks
    ],
    collect_writers(Workers, 0, 0).

collect_writers([], _Written, 0) ->
    ok;
collect_writers([], Written, Errors) ->
    erlang:error({public_group_benchmark_write_errors, Written, Errors});
collect_writers(Workers, Written, Errors) ->
    receive
        {public_writer_done, Pid, N, WorkerErrors} ->
            case lists:keytake(Pid, 1, Workers) of
                {value, {Pid, Ref}, Remaining} ->
                    _ = erlang:demonitor(Ref, [flush]),
                    collect_writers(Remaining, Written + N, Errors + WorkerErrors);
                false ->
                    erlang:error({unknown_public_writer, Pid})
            end;
        {'DOWN', Ref, process, Pid, Reason} ->
            case lists:keymember(Pid, 1, Workers) of
                true -> erlang:error({public_writer_crashed, Ref, Pid, Reason});
                false -> collect_writers(Workers, Written, Errors)
            end
    end.

write_public_rows(0, _UserId, _DeviceId, Errors) ->
    Errors;
write_public_rows(Remaining, UserId, DeviceId, Errors) ->
    NextErrors = case chat_db:save_group_message(
        UserId, DeviceId, <<"__group__">>, <<"public-group-benchmark">>) of
        {ok, _Timestamp, _MessageId, _DeliverySeq} -> Errors;
        _ -> Errors + 1
    end,
    write_public_rows(Remaining - 1, UserId, DeviceId, NextErrors).

verify_all_writer_gap_catch_up(WriterDevices, PageSize) ->
    lists:foreach(
        fun(Device) -> verify_writer_gap_catch_up(Device, PageSize) end,
        WriterDevices),
    RemainingGaps = mnesia:table_info(public_group_ack_gaps, size),
    case RemainingGaps of
        0 -> ok;
        _ -> erlang:error({public_group_gap_rows_remain_after_all_catch_up,
                           RemainingGaps})
    end,
    io:format(
        "PUBLIC_GAP_CATCHUP_COMPLETE devices=~p remaining_gap_rows=~p~n",
        [length(WriterDevices), RemainingGaps]).

verify_writer_gap_catch_up({UserId, DeviceId}, PageSize) ->
    Started = erlang:monotonic_time(microsecond),
    Acknowledged = catch_up_writer(UserId, DeviceId, PageSize, 0),
    Elapsed = erlang:monotonic_time(microsecond) - Started,
    [{public_group_devices, {UserId, DeviceId}, UserId, DeviceId, AckedSeq}] =
        mnesia:dirty_read(public_group_devices, {UserId, DeviceId}),
    [{schema_migrations, public_group_sequence, CurrentSeq}] =
        mnesia:dirty_read(schema_migrations, public_group_sequence),
    GapRows = mnesia:dirty_index_read(public_group_ack_gaps, UserId, 3),
    DeviceGapRows = length([
        Row || Row = {public_group_ack_gaps, _Key, UserId0, DeviceId0, _Seq}
                   <- GapRows,
               UserId0 =:= UserId, DeviceId0 =:= DeviceId
    ]),
    case {AckedSeq =:= CurrentSeq, DeviceGapRows} of
        {true, 0} -> ok;
        Other -> erlang:error({public_group_gap_catch_up_incomplete,
                               UserId, DeviceId, CurrentSeq, AckedSeq,
                               DeviceGapRows, Other})
    end,
    Seconds = Elapsed / 1000000,
    Rate = Acknowledged / max(0.000001, Seconds),
    io:format(
        "PUBLIC_GAP_CATCHUP user=~s device=~s acked_messages=~p elapsed_s=~.3f ack_msg_s=~.1f cursor=~p device_gap_rows=~p all_gap_rows_remaining=~p~n",
        [UserId, DeviceId, Acknowledged, Seconds, Rate, AckedSeq,
         DeviceGapRows, mnesia:table_info(public_group_ack_gaps, size)]).

catch_up_writer(UserId, DeviceId, PageSize, TotalAcked) ->
    case chat_db:pending_public_group_deliveries(
            UserId, DeviceId, PageSize, undefined) of
        {ok, []} ->
            TotalAcked;
        {ok, Messages} ->
            ok = acknowledge_page(UserId, DeviceId, Messages),
            catch_up_writer(
                UserId, DeviceId, PageSize, TotalAcked + length(Messages));
        {error, Reason} ->
            erlang:error({public_group_writer_catch_up_failed, Reason})
    end.

read_first_pages(ReaderDevices, PageSize, Count) ->
    Expected = min(PageSize, Count),
    lists:map(
        fun({UserId, DeviceId}) ->
            {Micros, Result} = timer:tc(fun() ->
                chat_db:pending_public_group_deliveries(
                    UserId, DeviceId, PageSize, undefined)
            end),
            case Result of
                {ok, Messages} when length(Messages) =:= Expected ->
                    FirstSeq = maps:get(delivery_seq, hd(Messages)),
                    case FirstSeq of
                        1 -> ok;
                        _ -> erlang:error({unexpected_first_public_sequence,
                                           UserId, DeviceId, FirstSeq})
                    end,
                    io:format(
                        "PUBLIC_READ user=~s device=~s elapsed_ms=~.3f rows=~p~n",
                        [UserId, DeviceId, Micros / 1000, length(Messages)]),
                    {UserId, DeviceId, Messages};
                Other ->
                    erlang:error({public_group_page_failed, UserId, DeviceId, Other})
            end
        end,
        ReaderDevices).

verify_and_ack_pages(
        [{UserId, DeviceA, PageA}, {UserId, DeviceB, PageB} | Rest],
        PageSize, Count) ->
    {AckMicrosA, ok} = timer:tc(fun() -> acknowledge_page(UserId, DeviceA, PageA) end),
    {ok, StillPendingB} = chat_db:pending_public_group_deliveries(
        UserId, DeviceB, PageSize, undefined),
    assert_same_message_ids(PageB, StillPendingB),
    {AckMicrosB, ok} = timer:tc(fun() -> acknowledge_page(UserId, DeviceB, PageB) end),
    {ok, NextPageA} = chat_db:pending_public_group_deliveries(
        UserId, DeviceA, PageSize, undefined),
    ExpectedNext = case Count > PageSize of
        true -> PageSize + 1;
        false -> none
    end,
    case {ExpectedNext, NextPageA} of
        {none, []} -> ok;
        {Seq, [First | _]} when is_integer(Seq) ->
            case maps:get(delivery_seq, First) of
                Seq -> ok;
                Actual -> erlang:error({unexpected_next_public_sequence, Seq, Actual})
            end;
        Other -> erlang:error({unexpected_next_public_page, Other})
    end,
    RemainingAckMicros = acknowledge_remaining_pages(Rest),
    TotalAckMicros = AckMicrosA + AckMicrosB + RemainingAckMicros,
    TotalDevices = length(Rest) + 2,
    io:format(
        "PUBLIC_ACK devices=~p acknowledged_per_device=~p total_elapsed_s=~.3f aggregate_ack_msg_s=~.1f~n",
        [TotalDevices, min(PageSize, Count), TotalAckMicros / 1000000,
         (TotalDevices * min(PageSize, Count)) / max(0.000001, TotalAckMicros / 1000000)]),
    io:format(
        "PUBLIC_CURSOR independent_device_ack=verified next_seq_after_ack=~p~n",
        [ExpectedNext]),
    ok;
verify_and_ack_pages(Pages, _PageSize, _Count) ->
    erlang:error({insufficient_reader_devices, length(Pages)}).

acknowledge_remaining_pages(Pages) ->
    lists:sum([
        begin
            {Micros, ok} = timer:tc(fun() -> acknowledge_page(UserId, DeviceId, Messages) end),
            Micros
        end
        || {UserId, DeviceId, Messages} <- Pages
    ]).

acknowledge_page(_UserId, _DeviceId, []) ->
    ok;
acknowledge_page(UserId, DeviceId, [Only]) ->
    acknowledge_one(UserId, DeviceId, Only);
acknowledge_page(UserId, DeviceId, Messages) ->
    Last = lists:last(Messages),
    ok = acknowledge_one(UserId, DeviceId, Last),
    lists:foreach(
        fun(Message) -> acknowledge_one(UserId, DeviceId, Message) end,
        lists:sublist(Messages, length(Messages) - 1)),
    ok.

acknowledge_one(UserId, DeviceId, Message) ->
    ok = chat_db:ack_public_group_delivery(
        UserId, DeviceId,
        maps:get(delivery_seq, Message),
        base64:decode(maps:get(message_id, Message))).

assert_same_message_ids(Expected, Actual) ->
    ExpectedIds = [maps:get(message_id, Message) || Message <- Expected],
    ActualIds = [maps:get(message_id, Message) || Message <- Actual],
    case ExpectedIds =:= ActualIds of
        true -> ok;
        false -> erlang:error({device_ack_leaked_across_cursors,
                               ExpectedIds, ActualIds})
    end.
