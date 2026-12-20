// Modified by Veil contributors (forked from PinnaceHost v0.1.4, Apache-2.0).
import Foundation

/// Canonical macOS pointer shapes synced to clients for local low-latency vector cursor rendering.
public enum CursorShape: Int, Codable, Hashable, Sendable {
  case arrow = 0
  case iBeam = 1
  case pointingHand = 2
  case openHand = 3
  case closedHand = 4
  case crosshair = 5
  case resizeLeftRight = 6
  case resizeUpDown = 7
}
