# Metrics

`GET /metrics` serves health and cached message counts in Prometheus text format
0.0.4. [metrics.prom](metrics.prom) is a synthetic example of every metric, type,
label, and help text; see the [format specification](https://prometheus.io/docs/instrumenting/exposition_formats/).

## Counts

Counts come from the Messages database alone, so collecting them never launches
Messages and needs no Contacts access.

| Metric                                    | Labels                 |
| ----------------------------------------- | ---------------------- |
| `messages_chats`                          | `kind`, `service`      |
| `messages_messages`                       | `service`, `direction` |
| `messages_unread_messages`                | None                   |
| `messages_unread_chats`                   | None                   |
| `messages_attachments`                    | None                   |
| `messages_handles`                        | None                   |
| `messages_last_message_timestamp_seconds` | None                   |

`kind` is `direct` or `group`, `direction` is `sent` or `received`, and `service` is
the name Messages uses, such as `iMessage`, `SMS`, or `RCS`. Only combinations in the
history are emitted. They are gauges: deleting a conversation lowers them.

No label carries an address, a name, or a chat ID.

## Refresh

Collect at startup, then wait `MESSAGES_METRICS_INTERVAL_SECONDS` (default 300) after
each collection. Scrapes and API requests do not trigger collection. Counts remain
available during refresh and may lag by the interval plus collection time.

Before the first success or after failure, omit the database gauges and report
`messages_database_up 0`; health metrics remain. The usual cause is missing Full Disk
Access. Failures clear previous counts and retry after min(60 seconds, interval),
doubling up to the interval. The health series cover the current process; restarts
reset counters, and this collector keeps no disk cache.
