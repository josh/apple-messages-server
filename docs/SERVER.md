# Server

Requires macOS 15+. Serves `POST /graphql`, `POST /mcp`, and `GET /metrics`.
`swift build -c release` produces `.build/release/apple-messages-server`. Building
needs the macOS 27.3 SDK.

## Setup

launchd owns the sockets and starts the server on connection, including after
exit. Direct launch is refused. Use absolute executable/socket paths (`~` is not
expanded); Unix socket paths have a 104-byte limit. Adjust this LaunchAgent to
the installed binary and user, and create its socket directory:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.github.josh.apple-messages-server</string>
  <key>ProgramArguments</key>
  <array><string>/usr/local/bin/apple-messages-server</string></array>
  <key>EnvironmentVariables</key><dict>
    <key>MESSAGES_REQUEST_ACCESS</key><string>1</string>
  </dict>
  <key>Sockets</key><dict>
    <key>Listeners</key><dict>
      <key>SockPathName</key><string>/Users/you/Library/Application Support/apple-messages-server/server.sock</string>
      <key>SockPathMode</key><integer>384</integer>
    </dict>
  </dict>
</dict></plist>
```

Save as `~/Library/LaunchAgents/com.github.josh.apple-messages-server.plist`, then load:

```sh
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.github.josh.apple-messages-server.plist
```

The executable embeds `NSContactsUsageDescription` in its `__TEXT,__info_plist`
section. Each grant belongs to the executable launchd runs. A rebuilt ad-hoc signed
binary is a new executable to macOS and loses its grants; sign with a stable identity
to keep them.

The server uses three separate grants:

| Grant               | Used for                                     | How                                                                                              |
| ------------------- | -------------------------------------------- | ------------------------------------------------------------------------------------------------ |
| Full Disk Access    | Every read of the Messages database.         | Add the executable in System Settings > Privacy & Security > Full Disk Access. macOS never asks. |
| Contacts            | Names for phone numbers and email addresses. | Asked at startup, with `MESSAGES_REQUEST_ACCESS=1`.                                              |
| Control of Messages | Marking a chat read or unread.               | Add the executable by hand; see [Read state](READSTATE.md#accessibility).                        |

Without Full Disk Access, `/graphql` and `/mcp` answer `NOT_AUTHORIZED` and
`messages_database_up` reports 0. macOS may apply the grant only to a new process, so
restart the server after giving it:

```sh
launchctl kickstart -k gui/$(id -u)/com.github.josh.apple-messages-server
```

Without Contacts access the server still answers with addresses in place of names; see
[Contacts](CONTACTS.md). It asks only when `MESSAGES_REQUEST_ACCESS=1` is set and macOS
has not granted access yet. A refusal does not exit the process, because launchd would
only start it again into the same refusal.

Without control of Messages a chat can be marked read only while someone is using the Mac; see
[Read state](READSTATE.md#accessibility).

## Sockets

At least one `Sockets` label is required; each may hold multiple sockets. Use
`SockPathName`/`SockPathMode` for Unix or `SockNodeName`/`SockServiceName` for TCP.
Only `TailscaleServe` checks grants; other labels grant fixed access. Excluded
endpoints or missing grants return 403.

| Label            | Access                                                             |
| ---------------- | ------------------------------------------------------------------ |
| `Listeners`      | All endpoints, including writes. Restrict who can connect.         |
| `Metrics`        | `/metrics` only.                                                   |
| `GraphQL`        | `/graphql`, including writes.                                      |
| `MCP`            | `/mcp`, including writes.                                          |
| `TailscaleServe` | Checks `Tailscale-App-Capabilities` for the configured capability. |

For `TailscaleServe`, a Unix socket with `SockPathName` and `SockPathMode` 384 is
recommended:

```sh
tailscale serve --bg --https=443 --accept-app-caps=example.com/cap/messages unix:/path/to/tailscale-serve.sock
```

`tailscaled` must run as root or as the socket's owner to open it. The sandboxed
Mac App Store build cannot use Unix sockets; use `SockNodeName=127.0.0.1`,
`SockServiceName=8176`, and an `http://127.0.0.1:8176` target instead. Any local
process can reach a loopback port and forge the capability header.

Capability grants are a list of objects mapping `graphql`/`mcp` to `r` or `rw`,
and `metrics` to `r`, under the configured capability key:

```json
{
  "example.com/cap/messages": [{ "graphql": "r", "mcp": "rw", "metrics": "r" }]
}
```

Combine grants using the greatest access per endpoint; omitted endpoints get none.
Unknown API names/levels, `metrics: "rw"`, malformed headers, or headers over
16 KiB deny access. Accept plain JSON or RFC 2047 UTF-8 Q-encoded header values.
Only a trusted Tailscale Serve proxy may reach this socket: the header is its
assertion of identity and access, not a credential the server verifies independently.

No built-in authentication or TLS beyond socket access: keep direct sockets private
and use Tailscale Serve remotely.

## Configuration

Configuration comes only from the plist's `EnvironmentVariables`. Invalid values
prevent startup; other environment variables are ignored.

| Variable                            | Default      | Value                                                                        |
| ----------------------------------- | ------------ | ---------------------------------------------------------------------------- |
| `MESSAGES_TAILSCALE_APP_CAPABILITY` | None         | `domain/path`; required for `TailscaleServe`.                                |
| `MESSAGES_ALLOWED_ORIGINS`          | None         | Space-separated `http(s)://host[:port]` origins.                             |
| `MESSAGES_EXIT_WHEN_IDLE_SECONDS`   | Stay running | 1–86400 seconds without open connections.                                    |
| `MESSAGES_LOG_LEVEL`                | `info`       | Minimum: `trace`, `debug`, `info`, `notice`, `warning`, `error`, `critical`. |
| `MESSAGES_METRICS_INTERVAL_SECONDS` | `300`        | Delay after collection, 1–604800 seconds.                                    |
| `MESSAGES_REQUEST_ACCESS`           | Off          | `1` to ask macOS for Contacts access at startup when it is not granted.      |

## HTTP

HTTP/1.1 supports concurrent requests, keep-alive, and chunked bodies. JSON POSTs
require `Content-Type: application/json` (415 otherwise). Bodies over 1 MiB,
including chunked uploads, receive 413.

Host is not validated. An unlisted `Origin` receives 403; allowed origins receive
CORS headers and OPTIONS preflight support. Configured origins cannot contain
paths, queries, fragments, or credentials; default ports are removed.
Repeated `Origin`, `Content-Type`, or `Tailscale-App-Capabilities` headers return
400 rather than choosing a value.

## Deadlines and recovery

GraphQL/MCP handlers have a 60-second deadline after the body is collected.
Expiry cancels their task and returns 504 without waiting for it to finish.
Cancellation cannot interrupt a database read, so later requests wait for it.
A read state change may also finish after the timeout; read the chat again before retrying.

An independent watchdog checks the main actor every 10 seconds and exits with
status 1 after more than 120 seconds without a heartbeat, so launchd can start a fresh
process. Database and Contacts reads run on their own queues and do not hold the actor.
Idle exit counts open connections, including keep-alive connections, rather than
time since the last request.

## Errors

| Code               | Meaning                                                                          |
| ------------------ | -------------------------------------------------------------------------------- |
| `INVALID_ARGUMENT` | Invalid input.                                                                   |
| `NOT_AUTHORIZED`   | A grant is missing or still pending; the message says which and how to allow it. |
| `NOT_FOUND`        | No such chat to update.                                                          |
| `WRITE_FAILED`     | Messages did not open the chat or did not change its state.                      |
| `INTERNAL`         | Unexpected failure, including a version of Messages whose database differs.      |

## Limits

Each API call reads the database in one transaction, one call at a time. Most reads
take under 0.2 seconds on a history of 240,000 messages; a text search without other
filters reads every message and takes up to two seconds there. Narrow it with a chat,
a sender, or dates.
