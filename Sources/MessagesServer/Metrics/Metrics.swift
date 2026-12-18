import Foundation

import struct os.OSAllocatedUnfairLock

private let processStart = Date()
private struct RequestKey: Hashable { let route: String, code: Int }
private let requestCounts = OSAllocatedUnfairLock<[RequestKey: Int]>(initialState: [:])

func recordRequest(route: String, code: Int) {
  requestCounts.withLock { $0[RequestKey(route: route, code: code), default: 0] += 1 }
}

// Prometheus metric types the exposition uses.
enum MetricType: String { case counter, gauge }
private func familyHeader(_ name: String, _ type: MetricType, _ help: String) -> [String] {
  ["# HELP \(name) \(help)", "# TYPE \(name) \(type.rawValue)"]
}

// Served even when the database gauges are not: a failed read must not blank the request
// and liveness series that explain it.
func runtimeMetrics(databaseUp: Bool, authorizing: Bool) -> String {
  var lines: [String] = []
  lines += familyHeader(
    "process_start_time_seconds", .gauge,
    "Start time of the process since the Unix epoch; a change is a restart.")
  lines.append("process_start_time_seconds \(Int(processStart.timeIntervalSince1970))")
  lines += familyHeader(
    "messages_http_requests_total", .counter, "HTTP requests answered, by route and status code.")
  let counts = requestCounts.withLock { $0 }
  for (key, count) in counts.sorted(by: {
    ($0.key.route, $0.key.code) < ($1.key.route, $1.key.code)
  }) {
    lines.append(
      "messages_http_requests_total{route=\"\(metricEscape(key.route))\",code=\"\(key.code)\"} \(count)"
    )
  }
  lines += familyHeader(
    "messages_main_actor_heartbeat_age_seconds", .gauge,
    "Seconds since the main actor last ran a watchdog heartbeat; the process exits past \(mainActorWatchdogLimit.components.seconds)."
  )
  lines.append(
    "messages_main_actor_heartbeat_age_seconds \(mainActorHeartbeatAge() / .seconds(1))")
  lines += familyHeader(
    "messages_authorization_pending", .gauge,
    "1 while the startup Contacts access request has not been answered; names are unavailable meanwhile."
  )
  lines.append("messages_authorization_pending \(authorizing ? 1 : 0)")
  lines += familyHeader(
    "messages_contacts_access_granted", .gauge,
    "1 when macOS grants this process access to Contacts; without it handles have no names."
  )
  lines.append("messages_contacts_access_granted \(hasContactsAccess ? 1 : 0)")
  lines += familyHeader(
    "messages_accessibility_granted", .gauge,
    "1 when macOS lets this process use the Messages menus; without it chats cannot be marked read or unread reliably."
  )
  lines.append("messages_accessibility_granted \(hasMessagesControl() ? 1 : 0)")
  lines += familyHeader(
    "messages_database_up", .gauge,
    "1 when the last background read of the Messages database succeeded and its gauges follow; 0 usually means Full Disk Access is missing."
  )
  lines.append("messages_database_up \(databaseUp ? 1 : 0)")
  return lines.joined(separator: "\n") + "\n"
}

func metricEscape(_ text: String) -> String {
  text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n")
    .replacingOccurrences(of: "\"", with: "\\\"")
}
actor MetricsCollector {
  private(set) var exposition: String?

  func run(interval: Duration) async {
    var failed = false
    var delay = interval
    while !Task.isCancelled {
      do {
        exposition = try await collectMetrics()
        if failed { serverLogger.info("Metrics collection recovered") }
        failed = false
        delay = interval
      } catch {
        logFailure("Metrics collection failed", error: error)
        exposition = nil
        // Retry after a minute, doubling toward the interval so a lasting failure stays quiet.
        delay = failed ? min(delay * 2, interval) : min(.seconds(60), interval)
        failed = true
      }
      do { try await Task.sleep(for: delay) } catch { return }
    }
  }
}

// Database gauges come from SQL alone, so collecting them never launches Messages. No
// label carries an address, a name, or a chat ID.
func collectMetrics() async throws -> String {
  let now = Date()
  let counts = try await readDatabase { try $0.metricCounts() }
  var lines: [String] = []
  func family(_ name: String, _ help: String) { lines += familyHeader(name, .gauge, help) }
  func gauge(_ name: String, _ help: String, _ value: Int) {
    family(name, help)
    lines.append("\(name) \(value)")
  }
  gauge(
    "messages_observation_timestamp_seconds",
    "When the database gauges were read, since the Unix epoch.", Int(now.timeIntervalSince1970))
  family("messages_chats", "Chats in the history, by kind and the service they last used.")
  for row in counts.chats {
    lines.append(
      "messages_chats{kind=\"\(row.kind.rawValue.lowercased())\",service=\"\(metricEscape(row.service))\"} \(row.count)"
    )
  }
  family("messages_messages", "Messages in the history, by service and direction.")
  for row in counts.messages {
    lines.append(
      "messages_messages{service=\"\(metricEscape(row.service))\",direction=\"\(row.isFromMe ? "sent" : "received")\"} \(row.count)"
    )
  }
  gauge(
    "messages_unread_messages", "Received messages and tapbacks the user has not read.",
    counts.summary.unreadMessages)
  gauge("messages_unread_chats", "Chats with anything unread.", counts.summary.unreadChats)
  gauge("messages_attachments", "Attachments shown in the history.", counts.attachments)
  gauge("messages_handles", "Distinct addresses in the history.", counts.handles)
  if let last = counts.lastMessage {
    gauge(
      "messages_last_message_timestamp_seconds",
      "When the newest message was sent, since the Unix epoch.", Int(last.timeIntervalSince1970))
  }
  return lines.joined(separator: "\n") + "\n"
}
