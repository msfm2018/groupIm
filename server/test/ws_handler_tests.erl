-module(ws_handler_tests).

-include_lib("eunit/include/eunit.hrl").

private_group_protocol_authorization_test_() ->
    {setup,
     fun setup/0,
     fun cleanup/1,
     fun(_Dir) ->
         [?_test(non_member_cannot_send_or_read_private_group_case())]
     end}.

setup() ->
    _ = application:stop(mnesia),
    Dir = filename:join(
        "/tmp",
        "groupim_ws_eunit_" ++ integer_to_list(erlang:unique_integer([positive]))
    ),
    ok = filelib:ensure_dir(filename:join(Dir, "placeholder")),
    ok = application:set_env(mnesia, dir, Dir),
    ok = chat_db:start(),
    Dir.

cleanup(Dir) ->
    _ = application:stop(mnesia),
    _ = mnesia:delete_schema([node()]),
    _ = file:del_dir_r(Dir),
    ok.

non_member_cannot_send_or_read_private_group_case() ->
    {ok, <<"ownerws">>, _} =
        chat_db:register(<<"ownerws">>, <<"secret123">>, <<"Owner">>),
    {ok, <<"outsiderws">>, _} =
        chat_db:register(<<"outsiderws">>, <<"secret123">>, <<"Outsider">>),
    {ok, GroupId} = chat_db:create_group(<<"ownerws">>, <<"Private Room">>),
    {ok, <<"outsiderws">>, _, Token} =
        chat_db:login(<<"outsiderws">>, <<"secret123">>),
    State = #{
        authenticated => true,
        token => Token,
        user_id => <<"outsiderws">>,
        nickname => <<"Outsider">>
    },

    Send = #{
        <<"type">> => <<"chat">>,
        <<"to">> => GroupId,
        <<"message">> => <<"unauthorized">>
    },
    {reply, {text, SendReply}, _} =
        ws_handler:websocket_handle({text, jsx:encode(Send)}, State),
    SendData = jsx:decode(SendReply, [return_maps]),
    ?assertEqual(<<"error">>, maps:get(<<"type">>, SendData)),

    History = #{
        <<"type">> => <<"history">>,
        <<"room">> => <<"private_group">>,
        <<"group_id">> => GroupId
    },
    {reply, {text, HistoryReply}, _} =
        ws_handler:websocket_handle({text, jsx:encode(History)}, State),
    HistoryData = jsx:decode(HistoryReply, [return_maps]),
    ?assertEqual(<<"error">>, maps:get(<<"type">>, HistoryData)),
    ?assertEqual([], mnesia:dirty_index_read(messages, GroupId, 4)).
