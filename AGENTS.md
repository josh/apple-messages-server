# Agents

- Never write to `~/Library/Messages/chat.db`. Messages and its daemon own it, and a change made behind them would not sync.
- Reads and metrics collection must not launch Messages.
- The database is private correspondence. Do not print, log, or commit message text, names, addresses, or chat IDs; compare counts when checking a change. Examples in the docs are synthetic.
- Never test anything that marks a chat read or unread except on a chat the user named: a read receipt cannot be taken back.
- Client input reaches SQL only as a bound parameter.
- The decoder in `Shared/AttributedBody.swift` was checked against `NSUnarchiver` on a whole database. Repeat that after changing it.
- A rebuilt binary is ad-hoc signed, and macOS forgets its grants. Sign each dev build with a stable identity, such as `codesign --force --sign "Apple Development" --identifier com.github.josh.apple-messages-server .build/debug/apple-messages-server`, to keep them.
- Prefer existing dependencies. Do not add permanent unit/integration tests unless requested.

Regenerate the GraphQL schema and MCP tool catalog after changing either:

```sh
swift run apple-messages-server --dump-graphql-schema >docs/messages.graphql
swift run apple-messages-server --dump-mcp-tools >docs/mcp-tools.json
prettier --write docs/messages.graphql docs/mcp-tools.json
```
