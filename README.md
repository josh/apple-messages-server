# apple-messages-server

A Swift HTTP server for reading the chats and messages of macOS Messages through
GraphQL and MCP, with Prometheus metrics for message counts. It reads the Messages
database directly, read-only, and takes names from the Contacts framework. Reads never
launch Messages and never mark anything as read. The one change it can make is to mark a
chat [read or unread](docs/READSTATE.md), by opening it in Messages.

| Endpoint        | Documentation                                               |
| --------------- | ----------------------------------------------------------- |
| `POST /graphql` | [GraphQL](docs/GRAPHQL.md), [schema](docs/messages.graphql) |
| `POST /mcp`     | [MCP](docs/MCP.md), [tool catalog](docs/mcp-tools.json)     |
| `GET /metrics`  | [Metrics](docs/METRICS.md), [example](docs/metrics.prom)    |

## Running

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.github.josh.apple-messages-server</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/local/bin/apple-messages-server</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>MESSAGES_REQUEST_ACCESS</key>
    <string>1</string>
  </dict>
  <key>Sockets</key>
  <dict>
    <key>Listeners</key>
    <dict>
      <key>SockPathName</key>
      <string>/Users/you/Library/Application Support/apple-messages-server/server.sock</string>
      <key>SockPathMode</key>
      <integer>384</integer>
    </dict>
  </dict>
</dict>
</plist>
```

The server needs Full Disk Access, which you give it in System Settings, and Contacts
access for names. Marking a chat read or unread also needs
permission to control Messages. See [Server](docs/SERVER.md) for setup, sockets, and configuration,
and [Database](docs/DATABASE.md) for what Messages stores and what is left out.
