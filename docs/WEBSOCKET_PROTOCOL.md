# groupIm WebSocket Protocol (v2.0)

Endpoint: `ws://<host>:8080/ws`

The WebSocket handshake URL must not contain credentials. Immediately after the socket opens, the client must send the first text frame:

```json
{"type":"auth","token":"<login-token>","device_id":"<stable-device-id>"}
```

The client should persist a stable `device_id` (8–128 bytes) and send it in this frame. Older clients may omit it and are assigned the compatibility ID `legacy_device`. Only after a `welcome` response may the client send business messages. The server validates the token on each inbound business frame and before server-pushed messages. Tokens expire after seven days and can be revoked by logout.

## Common messages

- `{"type":"ping"}` — heartbeat; response: `pong`.
- `{"type":"online_list"}` — returns online friends only.
- `{"type":"history","room":"group"}` — retrieves the newest page of public-lobby history (100 messages by default).
- `{"type":"history","friend_id":"<user-id>"}` — retrieves the newest page of direct history; both users must still be friends.
- `{"type":"chat","message":"..."}` — sends to the public lobby.
- `{"type":"chat","to":"<user-id>","message":"..."}` — sends a direct message; the server checks the bidirectional friend relationship and atomically stores a pending-delivery record.
- `{"type":"message_ack","room":"direct","message_id":"<base64-message-id>"}` — acknowledges a direct message. Use `room: "group"` or `room: "private_group"` for group messages. ACKs are scoped to the authenticated user and device; repeated ACKs are safe.
- `{"type":"message_acked","message_id":"..."}` — server acknowledgement that the delivery record has been cleared.
- `chat_sent` and `chat_queued` responses include the stable `message_id`. These indicate server persistence/online handoff, not recipient acknowledgement.

### Durable direct-message delivery

Each new direct message and one pending-delivery row per registered recipient device are committed in the same Mnesia transaction. The server pushes the message immediately when the recipient is online; otherwise it returns `chat_queued`. Pending direct messages are replayed only to the authenticated device whose `device_id` owns the pending row. The client deduplicates messages by stable `message_id` and sends `message_ack`; the server removes only that device's pending row. An ACK from device A does not clear device B's pending copy. If an ACK is lost, the message may be delivered again, so this is **at-least-once**, not exactly-once, delivery.

If no device has registered yet, a direct message is queued to the compatibility device `legacy_device`. Existing account-level pending rows are moved to the first device that registers after the upgrade. Independent per-device read receipts are not implemented.


### Durable public and private group delivery

Private-group messages are persisted with per-device pending-delivery rows in the same Mnesia transaction as the message and timeline entry. They fan out only to members checked inside the transaction. On WebSocket authentication, the server replays these rows in cursor-based batches of 500, scoped to the authenticated device. If a recipient has no registered device, delivery is queued to `legacy_device` and moved to its first device at registration. Leaving or being removed from a private group purges that user's queued group messages; replay also rechecks membership. Private-group delivery is at-least-once, so clients deduplicate by `message_id`.

Public-lobby messages use a different scalable path: each message is stored once in an ordered shared log, not copied into one delivery row per account/device. Each device stores its highest contiguous acknowledged sequence; out-of-order ACKs are recorded in `public_group_ack_gaps`. When a missing earlier ACK arrives, the contiguous cursor advances through any now-contiguous gaps. New public messages include `delivery_seq`; clients should return it in `message_ack`. Older clients that omit it remain supported through message-ID lookup. The sending device automatically ACKs its own public message. Newly registered devices start at the appropriate cutover/current sequence and do not receive pre-registration history; first-device migration preserves the legacy device cursor and its ACK gaps. Public-group delivery is at-least-once, so clients deduplicate by `message_id`.

### History pagination

History responses contain `message_id` on each message, plus `has_more` and `next_cursor`. The first request omits `cursor` and returns the newest page (100 messages). To fetch an older page, send the exact `next_cursor` object from the previous response:

```json
{"type":"history","friend_id":"alice","cursor":{"timestamp":1700000000000,"message_id":"<base64-message-id>"}}
```

The same cursor field works with `room: "group"` and `room: "private_group"` requests. The cursor is an exclusive `(timestamp, message_id)` boundary; the unique message ID breaks timestamp ties so messages sharing a millisecond are not skipped or repeated. Continue while `has_more` is true. `next_cursor` is `null` when there are no older messages. The server caps page size at 200 (the current WebSocket endpoint uses 100).

## One-to-one audio and video calls

Call signaling is carried by the authenticated WebSocket. The Erlang server validates friend relationships and relays signaling only; it does not relay the audio/video media stream.

| Client message | Meaning |
|---|---|
| {"type":"call_invite","call_id":"<random-id>","callee_id":"alice","media":"audio"} | Start an audio call. Use media "video" for video. |
| {"type":"call_accept","call_id":"<random-id>"} | Accept an incoming call. |
| {"type":"call_reject","call_id":"<random-id>"} | Reject an incoming call. |
| {"type":"call_signal","call_id":"<random-id>","signal_type":"offer","payload":{"sdp":"...","type":"offer"}} | Relay the caller's SDP offer. |
| {"type":"call_signal","call_id":"<random-id>","signal_type":"answer","payload":{"sdp":"...","type":"answer"}} | Relay the callee's SDP answer. |
| {"type":"call_signal","call_id":"<random-id>","signal_type":"ice","payload":{"candidate":"...","sdp_mid":"0","sdp_mline_index":0}} | Relay an ICE candidate. |
| {"type":"call_hangup","call_id":"<random-id>"} | End or cancel the call. |

The server responds with call_invite_sent, call_accept_ok, call_reject_ok, call_signal_sent, and call_hangup_ok. Invalid, offline, busy, or unauthorized call operations return call_failed with a user-facing msg. Peer notifications include call_invite, call_accepted, call_rejected, call_signal, call_hangup, call_timeout, call_peer_disconnected, call_taken (another device accepted), and call_rejected_elsewhere (another device rejected).

Security and lifecycle rules:

- Only existing friends can call each other; self-calls are rejected. The callee must be online.
- Only one active call per account is allowed. The ringing timeout is 45 seconds.
- call_id must be a random, unguessable identifier. The server derives the sender ID from the authenticated WebSocket state; it never trusts a sender ID supplied in the JSON body.
- Once a callee device accepts, the call is bound to the exact caller and callee WebSocket sessions. Other devices logged into the same account dismiss the duplicate incoming-call UI and cannot inject SDP/ICE or hang up that session's call.
- SDP/ICE payloads are limited to 64 KiB. Only the caller session may send an offer, only the accepted callee session may send an answer, and either participant session may send ICE.
- Calls are cleared on reject, hangup, timeout, or participant-session disconnect.

Media uses WebRTC peer connections with DTLS-SRTP. STUN is configured by default; TURN relay settings may be supplied using the Flutter build defines GROUPIM_TURN_URL, GROUPIM_TURN_USERNAME, and GROUPIM_TURN_CREDENTIAL. Production deployments should issue short-lived TURN credentials. The signaling channel remains ws:// in the current LAN deployment, so signaling metadata is not encrypted in transit even though WebRTC media is encrypted.

## Private groups

Private group IDs are generated by the server and use the `grp_` prefix. The public `__group__` lobby is a separate room and has no private-group membership model.

| Client message | Meaning |
|---|---|
| `{"type":"group_create","name":"Project"}` | Create a private group; creator becomes owner. |
| `{"type":"group_list"}` | List groups where the current user is a member. |
| `{"type":"group_invite","group_id":"grp_...","user_id":"alice"}` | Owner/admin invites a registered user. |
| `{"type":"group_invite_list"}` | List invitations addressed to the current user. |
| `{"type":"group_invite_accept","group_id":"grp_..."}` | Accept an invitation and join. |
| `{"type":"group_members","group_id":"grp_..."}` | List members and roles; requester must be a member. |
| `{"type":"group_kick","group_id":"grp_...","user_id":"alice"}` | Owner removes any non-owner; admin may remove ordinary members only. |
| `{"type":"group_set_role","group_id":"grp_...","user_id":"alice","role":"admin"}` | Owner promotes/demotes a non-owner to `admin` or `member`. |
| `{"type":"group_transfer_owner","group_id":"grp_...","user_id":"alice"}` | Owner transfers ownership to an existing member; previous owner becomes admin. |
| `{"type":"group_leave","group_id":"grp_..."}` | Leave a group. An owner must transfer ownership first unless they are the only member. |

Send a private-group message using the normal chat envelope with the group ID as `to`:

```json
{"type":"chat","to":"grp_<group-id>","message":"Hello group"}
```

The server emits messages with `room: "private_group"` and the `group_id`. The client requests private-group history with:

```json
{"type":"history","room":"private_group","group_id":"grp_<group-id>"}
```

The server checks membership before sending, reading history, listing members, and retrieving private-group attachments. Removed members lose access immediately on subsequent requests. Private-group offline delivery uses per-device fan-out; public-lobby offline delivery uses the shared message log and per-device ACK cursors.

## HTTP bearer authentication

Upload, logout, and file download use the HTTP header:

```
Authorization: Bearer <login-token>
```

Do not put tokens in query parameters or URLs.

## Transport security warning

The current deployment intentionally uses HTTP and `ws://`. Traffic, including credentials and tokens, is not encrypted in transit. Application-level authentication and authorization do not replace TLS. Use only on a trusted LAN/private network.
