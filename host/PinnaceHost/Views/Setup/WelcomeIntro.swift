// Modified by Veil Contributors (forked from PinnaceHost v0.1.4, Apache-2.0).
import SwiftUI

/// Subtle angled translucent veil bands drifting softly across the welcome page.
struct VeilBackdrop: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    GeometryReader { geometry in
      TimelineView(.animation(paused: reduceMotion)) { context in
        let time = context.date.timeIntervalSinceReferenceDate
        let shift = reduceMotion ? 0 : sin(time * 2 * .pi / 18) * 14
        ZStack {
          ForEach(Self.bands.indices, id: \.self) { index in
            let band = Self.bands[index]
            let phaseShift = shift * band.driftFactor
            RoundedRectangle(cornerRadius: band.width * 0.25, style: .continuous)
              .fill(
                LinearGradient(
                  colors: [band.color.opacity(band.opacity), band.color.opacity(0)],
                  startPoint: .top,
                  endPoint: .bottom
                )
              )
              .frame(width: band.width, height: geometry.size.height * 1.45)
              .rotationEffect(.degrees(-26))
              .position(
                x: geometry.size.width * band.xFraction + phaseShift,
                y: geometry.size.height * 0.48
              )
          }

          Rectangle()
            .fill(
              LinearGradient(
                colors: [
                  Color.primary.opacity(0),
                  Color.primary.opacity(0.14),
                  Color.primary.opacity(0),
                ],
                startPoint: .top,
                endPoint: .bottom
              )
            )
            .frame(width: 2, height: geometry.size.height * 1.15)
            .rotationEffect(.degrees(-26))
            .position(
              x: geometry.size.width * 0.5 + shift * 0.4,
              y: geometry.size.height * 0.46
            )
        }
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private struct Band {
    let xFraction: Double
    let width: CGFloat
    let color: Color
    let opacity: Double
    let driftFactor: Double
  }

  private static let bands = [
    Band(xFraction: 0.28, width: 180, color: .secondary, opacity: 0.09, driftFactor: 0.35),
    Band(xFraction: 0.52, width: 120, color: .primary, opacity: 0.06, driftFactor: 0.55),
    Band(xFraction: 0.72, width: 210, color: .secondary, opacity: 0.08, driftFactor: -0.4),
  ]
}
