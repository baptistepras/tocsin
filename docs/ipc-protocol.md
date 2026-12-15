# IPC protocol

The hook and the app talk over a Unix domain stream socket, `~/Library/Application Support/Tocsin/tocsin.sock`, readable by you only (`0600`). The app listens; each hook process connects, sends one message, reads the answer if it expects one, and closes the connection.

The hook never depends on the app: with no app, or an app that does not answer in time, it falls back on its own (see [SPEC 3.2](SPEC.md)).

## Framing

Each message is one JSON object on one line, in UTF-8, ending with `\n`. A line holds at most 16 MiB; the server closes a connection whose line grows past that. Every message has:

- `v`: the protocol version, currently `1`;
- `type`: what the message is.

Other keys depend on the type. Keys are snake_case, and unknown keys are ignored, so a newer peer can add keys without breaking an older one. Dates use the [journal format](log-format.md) (`2026-12-08T14:03:12.345+01:00`).

## Messages

| `type` | From | Keys | Answer |
| --- | --- | --- | --- |
| `hello` | either | `role` (`hook` or `app`), `version` (the build, such as `0.1.0`) | the server's `hello` |
| `ping` | hook | none | `pong` |
| `pong` | app | none | none |
| `event` | hook | `entry`: a journal entry (pre, decision or post) | none: fire-and-forget |
| `decision_request` | hook | `id` (the pre event's id), `timeout_ms`, `entry` | `decision`, on the same connection |
| `decision` | app | `id`, `decision` (`allow` or `deny`), `allowed_by` (for "Always allow…": the entries created) | none |
| `error` | app | `reason`, and `id` when the message had one | none |

`entry` is a journal entry as described in [log-format.md](log-format.md). It carries everything a banner shows: the command or file, level, rules and culprits, project, session, subagent, Claude's description, the background flag and the transcript path, from which the app reads Claude's last message.

Examples:

```json
{"type":"event","v":1,"entry":{"event":"pre","level":"yellow","command":"npm run dev","tool_name":"Bash",…}}
{"entry":{…},"id":"5D1C3A8E-…","timeout_ms":120000,"type":"decision_request","v":1}
{"allowed_by":["E2B0…"],"decision":"allow","id":"5D1C3A8E-…","type":"decision","v":1}
```

## The hook's side

- **Fire-and-forget** (`event`): connect and write without blocking, within 20 ms, then close. A missing socket, nobody listening or a full socket buffer all end the attempt silently. The hook never reads an answer, so a busy app costs it nothing.
- **Red calls** (`decision_request`): connect, write, then wait for the `decision` until the blocking timeout runs out. With no app listening, the hook falls back at once (`app-unreachable`); when the time runs out, it falls back too (`timeout-fallback`). An `error` answer, or a connection closed without an answer, counts as unreachable. Lines that are not messages are skipped.
- SIGPIPE is turned off on the socket, so an app that goes away mid-write can never kill the hook.

## The app's side

- The server answers `hello`, `ping` and anything it cannot handle by itself. Another version gives `error` "unsupported protocol version N", an unknown type gives "unknown message type T", and a line that is not a message gives "not a message"; the connection stays open. Every other message goes to the app on one serial queue, in the order received.
- A `decision_request` keeps its connection. The app answers on it whenever the user decides: `decision` for Allow or Deny, or `error` ("its banner was closed") when the red banner is closed with ×, so the hook falls back to the terminal at once. If the hook goes away first (its timeout passed, or Claude Code stopped it), the server reports the closed connection, so the banner can stop waiting.
- At start, a socket file left by a crash is replaced, but a live server on the same path makes the start fail (one app at a time). Anything other than a socket at that path is left alone. Stopping removes the socket file.
