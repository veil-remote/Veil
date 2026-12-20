import SwiftUI

/// Displays OCR-recognized Mac screen text with native iOS selection and one-tap full copy.
public struct ScreenTextSheetView: View {
  public let session: PinnaceSessionClient
  public let result: ScreenTextRecognitionResult

  @State private var copiedCharacterCount: Int?

  public init(session: PinnaceSessionClient, result: ScreenTextRecognitionResult) {
    self.session = session
    self.result = result
  }

  public var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        Text(result.fullText)
          .font(.body)
          .foregroundStyle(.primary)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(16)
          .background(VeilSurface.sheetCardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
          .padding(.horizontal, 16)
          .padding(.top, 12)
          .padding(.bottom, 12)
          .accessibilityIdentifier("screenTextContent")
      }

      VStack(spacing: 8) {
        if let copiedCharacterCount {
          Text("已复制全部文字（共 \(copiedCharacterCount) 字）")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .transition(.opacity)
            .accessibilityIdentifier("screenTextCopiedBanner")
        }

        Button {
          copyAllText()
        } label: {
          Label("复制全部文字", systemImage: "doc.on.doc")
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity)
            .frame(minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .accessibilityIdentifier("copyAllScreenTextButton")
      }
      .padding(.horizontal, 16)
      .padding(.top, 10)
      .padding(.bottom, 12)
      .animation(VeilMotion.control, value: copiedCharacterCount)
    }
    .navigationTitle("屏幕文字")
    .navigationBarTitleDisplayMode(.inline)
    .veilLiquidGlassSheetCanvas()
    #if DEBUG
    .onReceive(NotificationCenter.default.publisher(for: .veilDebugCommand)) { note in
      guard ProcessInfo.processInfo.arguments.contains("-ui-test-hooks"),
            let cmd = note.object as? String
      else { return }
      if cmd == "copyAllScreenText" {
        copyAllText()
      }
    }
    #endif
  }

  private func copyAllText() {
    let count = ScreenTextClipboardActions.copyAll(
      result.fullText,
      monitor: session.clipboardMonitor
    )
    HapticFeedback.shared.impact(.light)
    copiedCharacterCount = count
  }
}
