import SwiftUI

/// Compact, touch-passthrough stream quality pill (`18ms · 4.2M · 60fps` + health dot) following `docs/design-spec.md`.
public struct StreamQualityHUDView: View {
  public let monitor: StreamQualityMonitor

  public init(monitor: StreamQualityMonitor) {
    self.monitor = monitor
  }

  public var body: some View {
    let snapshot = monitor.snapshot

    HStack(spacing: 6) {
      Circle()
        .fill(healthColor(for: snapshot.health))
        .frame(width: 6, height: 6)

      Text(snapshot.compactSummaryLine)
        .font(.system(size: 11, weight: .medium).monospacedDigit())
        .foregroundStyle(Color.white.opacity(0.90))
        .lineLimit(1)
    }
    .padding(.horizontal, 9)
    .padding(.vertical, 4.5)
    .background(Color(red: 18 / 255, green: 20 / 255, blue: 24 / 255).opacity(0.78), in: Capsule())
    .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.5))
    .animation(VeilMotion.control, value: snapshot.health)
    .allowsHitTesting(false)
    .accessibilityIdentifier("streamQualityHUD")
  }

  private func healthColor(for health: StreamQualityHealth) -> Color {
    switch health {
    case .good:
      Color(red: 0.36, green: 0.90, blue: 0.52)
    case .fair:
      Color(red: 1.0, green: 0.78, blue: 0.25)
    case .poor:
      Color(red: 1.0, green: 0.33, blue: 0.29)
    case .powerSave:
      Color(red: 0.42, green: 0.74, blue: 1.0)
    }
  }
}
