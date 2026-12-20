// Modified by VeilHost contributors (forked from PinnaceHost v0.1.4, Apache-2.0).
import Foundation

/// Filters Cloudflare TURN ICE server URLs, dropping dead UDP port 443 while keeping UDP port 3478 so older clients
/// stay compatible and the Rust core continues synthesizing TURN-over-TLS (`:5349` / `:443`) from the same credentials.
nonisolated enum TurnURLFilter {
  static func filter(_ urls: [String]) -> [String] {
    urls.filter {
      $0.hasPrefix("turn:") && $0.contains("transport=udp") && !$0.contains(":443?") && !$0.hasSuffix(":443")
    }
  }
}
