import UIKit

/// Cheap, light tactile confirmation shared by the keyboard shortcut bar
/// controls.
///
/// Generators are created lazily and `prepare()`d so the first tap is crisp.
/// Under XCTest (and in any environment without a Taptic Engine) `isEnabled`
/// stays `false`, so taps have no side effects; tests flip it on and record
/// impacts through `onImpact` instead of driving hardware.
@MainActor
final class HapticFeedback {
  enum Weight: Equatable {
    case light
    case soft
    case medium
    case selection
  }

  static let shared = HapticFeedback()

  var isEnabled: Bool
  /// Test hook: receives every impact request before hardware is touched.
  var onImpact: ((Weight) -> Void)?

  private var generators: [Weight: UIImpactFeedbackGenerator] = [:]
  private var selectionGenerator: UISelectionFeedbackGenerator?

  init(isEnabled: Bool = !HapticFeedback.runningUnderTests) {
    self.isEnabled = isEnabled
  }

  /// `true` while an XCTest bundle is hosting this process.
  static var runningUnderTests: Bool {
    let env = ProcessInfo.processInfo.environment
    if env["XCTestConfigurationFilePath"] != nil
      || env["XCTestSessionIdentifier"] != nil
      || env["XCTestBundlePath"] != nil
    {
      return true
    }
    return NSClassFromString("XCTestCase") != nil
  }

  func prepare() {
    guard isEnabled else { return }
    generator(for: .light).prepare()
    generator(for: .soft).prepare()
    generator(for: .medium).prepare()
    resolvedSelectionGenerator().prepare()
  }

  func impact(_ weight: Weight = .light) {
    onImpact?(weight)
    guard isEnabled else { return }
    if weight == .selection {
      let sel = resolvedSelectionGenerator()
      sel.selectionChanged()
      sel.prepare()
      return
    }
    let gen = generator(for: weight)
    gen.impactOccurred()
    gen.prepare()
  }

  private func resolvedSelectionGenerator() -> UISelectionFeedbackGenerator {
    if let selectionGenerator { return selectionGenerator }
    let gen = UISelectionFeedbackGenerator()
    selectionGenerator = gen
    return gen
  }

  private func generator(for weight: Weight) -> UIImpactFeedbackGenerator {
    if let existing = generators[weight] { return existing }
    let style: UIImpactFeedbackGenerator.FeedbackStyle = switch weight {
    case .light: .light
    case .soft: .soft
    case .medium: .medium
    case .selection: .light
    }
    let generator = UIImpactFeedbackGenerator(style: style)
    generators[weight] = generator
    return generator
  }
}
