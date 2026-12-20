import PinnaceProtocol
import UIKit

/// Maps UIKit hardware HID usages and Unicode characters to X11 keysyms (`Protocol/v1.md` §8).
public enum KeysymMapper {
  @MainActor
  public static func keysym(for key: UIKey) -> UInt32? {
    if let mapped = keysym(for: key.keyCode) {
      return mapped
    }
    let raw = key.charactersIgnoringModifiers.isEmpty ? key.characters : key.charactersIgnoringModifiers
    if let scalar = raw.unicodeScalars.first {
      return Keysym.forScalar(scalar)
    }
    return nil
  }

  public static func keysym(for usage: UIKeyboardHIDUsage) -> UInt32? {
    switch usage {
    case .keyboardReturnOrEnter, .keypadEnter:
      return Keysym.returnKey
    case .keyboardDeleteOrBackspace:
      return Keysym.backSpace
    case .keyboardDeleteForward:
      return Keysym.delete
    case .keyboardTab:
      return Keysym.tab
    case .keyboardEscape:
      return Keysym.escape
    case .keyboardHome:
      return Keysym.home
    case .keyboardEnd:
      return Keysym.end
    case .keyboardPageUp:
      return Keysym.pageUp
    case .keyboardPageDown:
      return Keysym.pageDown
    case .keyboardLeftArrow:
      return Keysym.left
    case .keyboardRightArrow:
      return Keysym.right
    case .keyboardUpArrow:
      return Keysym.up
    case .keyboardDownArrow:
      return Keysym.down
    case .keyboardF1:
      return Keysym.f1
    case .keyboardF2:
      return Keysym.f2
    case .keyboardF3:
      return Keysym.f3
    case .keyboardF4:
      return Keysym.f4
    case .keyboardF5:
      return Keysym.f5
    case .keyboardF6:
      return Keysym.f6
    case .keyboardF7:
      return Keysym.f7
    case .keyboardF8:
      return Keysym.f8
    case .keyboardF9:
      return Keysym.f9
    case .keyboardF10:
      return Keysym.f10
    case .keyboardF11:
      return Keysym.f11
    case .keyboardF12:
      return Keysym.f12
    case .keyboardLeftShift:
      return Keysym.shiftLeft
    case .keyboardRightShift:
      return Keysym.shiftRight
    case .keyboardLeftControl:
      return Keysym.controlLeft
    case .keyboardRightControl:
      return Keysym.controlRight
    case .keyboardLeftAlt:
      return Keysym.optionLeft
    case .keyboardRightAlt:
      return Keysym.optionRight
    case .keyboardLeftGUI:
      return Keysym.commandLeft
    case .keyboardRightGUI:
      return Keysym.commandRight
    case .keyboardCapsLock:
      return Keysym.capsLock
    default:
      return nil
    }
  }
}
