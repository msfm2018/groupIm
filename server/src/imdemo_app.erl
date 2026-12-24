-module(imdemo_app).
-behaviour(application).

-export([start/2, stop/1]).

start(_StartType, _StartArgs) ->
    case chat_db:start() of
        ok ->
            case upload_handler:recover_interrupted_uploads() of
                ok ->
                    case upload_handler:backfill_legacy_attachment_quota() of
                        ok ->
                            imdemo_sup:start_link();
                        {error, Reason} ->
                            {error, {legacy_upload_backfill_failed, Reason}}
                    end;
                {error, Reason} ->
                    {error, {upload_recovery_failed, Reason}}
            end;
        {error, Reason} ->
            {error, {chat_db_start_failed, Reason}}
    end.

%% The listener, pg process and online-user ETS owner are children of the
%% application supervisor, so OTP shuts them down and restarts them together.
stop(_State) ->
    ok.
