#if DEBUG
import Foundation
import PinnaceProtocol
import UIKit

/// Fixed fixture hosts and thumbnails used ONLY when `-ui-m0-fixtures` launch argument is passed for visual M0 verification.
public enum M0Fixtures {
  public static var isEnabled: Bool {
    ProcessInfo.processInfo.arguments.contains("-ui-m0-fixtures")
  }

  public static var forceLandscape: Bool {
    ProcessInfo.processInfo.arguments.contains("-ui-landscape")
  }

  static let hosts: [TrustedHost] = [
    TrustedHost(
      hostKey: "m0fixture00010000000000000000000000000000000000000000000000000001",
      name: "Demo MacBook Pro",
      addresses: [HostEndpoint(host: "demo-macbook-pro.local", port: Relay.defaultPort)],
      platform: 0,
      lastConnectedAt: .now
    ),
    TrustedHost(
      hostKey: "m0fixture00020000000000000000000000000000000000000000000000000002",
      name: "Studio MacBook Pro",
      addresses: [HostEndpoint(host: "studio-macbook-pro.local", port: Relay.defaultPort)],
      platform: 0,
      lastConnectedAt: .now.addingTimeInterval(-60)
    ),
  ]

  static func previewImage(for hostKey: String) -> UIImage {
    let isSecond = hostKey.hasSuffix("2")
    let size = CGSize(width: 320, height: 200)
    let renderer = UIGraphicsImageRenderer(size: size)
    return renderer.image { ctx in
      let cg = ctx.cgContext
      // Light macOS window canvas
      UIColor(white: 0.96, alpha: 1).setFill()
      cg.fill(CGRect(origin: .zero, size: size))

      // Top macOS title bar
      UIColor(white: 0.92, alpha: 1).setFill()
      cg.fill(CGRect(x: 0, y: 0, width: size.width, height: 22))
      UIColor(white: 0.84, alpha: 1).setFill()
      cg.fill(CGRect(x: 0, y: 22, width: size.width, height: 1))

      // Traffic lights
      let dots: [UIColor] = [.systemRed, .systemYellow, .systemGreen]
      for (idx, color) in dots.enumerated() {
        color.withAlphaComponent(0.85).setFill()
        cg.fillEllipse(in: CGRect(x: 10 + CGFloat(idx) * 11, y: 8, width: 6, height: 6))
      }

      // Left sidebar
      UIColor(white: 0.94, alpha: 1).setFill()
      cg.fill(CGRect(x: 0, y: 23, width: 68, height: size.height - 23))
      UIColor(white: 0.86, alpha: 1).setFill()
      cg.fill(CGRect(x: 68, y: 23, width: 1, height: size.height - 23))

      UIColor(white: 0.78, alpha: 1).setFill()
      for row in 0..<6 {
        cg.fill(CGRect(x: 10, y: 34 + CGFloat(row) * 16, width: row == 0 ? 40 : 48, height: 6))
      }

      // Main content cards / columns
      if isSecond {
        UIColor.white.setFill()
        cg.fill(CGRect(x: 78, y: 32, width: 146, height: 156))
        UIColor(red: 0.10, green: 0.10, blue: 0.12, alpha: 1).setFill()
        cg.fill(CGRect(x: 230, y: 32, width: 80, height: 156))
      } else {
        UIColor.white.setFill()
        cg.fill(CGRect(x: 78, y: 32, width: 232, height: 156))
      }

      for line in 0..<8 {
        let width: CGFloat = (line % 3 == 2) ? 140 : 196
        UIColor(white: 0.80, alpha: 1).setFill()
        cg.fill(CGRect(x: 90, y: 44 + CGFloat(line) * 16, width: isSecond ? min(width, 120) : width, height: 5))
        if isSecond {
          UIColor(white: 0.42, alpha: 1).setFill()
          cg.fill(CGRect(x: 240, y: 44 + CGFloat(line) * 16, width: line % 2 == 0 ? 58 : 44, height: 5))
        }
      }
    }
  }
}
#endif
