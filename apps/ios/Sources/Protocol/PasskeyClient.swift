import Foundation
import PinnaceProtocol

public enum PasskeyError: Error, Equatable, LocalizedError {
  case invalidCodeFormat
  case hostCommitmentMismatch(round: Int)
  case unexpectedResponse(String)

  public var errorDescription: String? {
    switch self {
    case .invalidCodeFormat:
      "配对码必须是 6 位数字。"
    case .hostCommitmentMismatch(let round):
      "主机在第 \(round + 1) 轮配对校验失败（验证码不一致或链路异常）。"
    case .unexpectedResponse(let detail):
      "配对过程中收到意外响应：\(detail)"
    }
  }
}

public enum PasskeyStepResult: Sendable, Equatable {
  case send(ControlRequest)
  case passed
  case codeRejected(CodeRejection)
  case authenticationFailed(AuthenticationFailure)
}

/// Deterministic 20-round Bluetooth-style passkey commitment/reveal state machine (`Protocol/v1.md` §6).
public struct PasskeyExchange: Sendable {
  public let code: String
  public let ownKey: String
  public let peerKey: String

  public private(set) var round: Int = 0
  private var currentNonce: Data
  private var hostCommitment: Data?

  public init(code: String, ownKey: String, peerKey: String) throws {
    let digits = code.filter(\.isNumber)
    guard digits.count == 6, Passkey.bit(0, of: digits) != nil else {
      throw PasskeyError.invalidCodeFormat
    }
    self.code = digits
    self.ownKey = ownKey
    self.peerKey = peerKey
    self.currentNonce = Pairing.random(count: Passkey.nonceLength)
  }

  public func startRequest() throws -> ControlRequest {
    try commitRequest(for: 0)
  }

  public mutating func handle(_ response: ControlResponse) throws -> PasskeyStepResult {
    switch response {
    case .passkeyCommit(let incomingRound, let commitment):
      guard incomingRound == round, hostCommitment == nil else {
        throw PasskeyError.unexpectedResponse("passkeyCommit(round: \(incomingRound)) while at round \(round)")
      }
      guard commitment.count == Passkey.commitmentLength else {
        throw PasskeyError.hostCommitmentMismatch(round: round)
      }
      hostCommitment = commitment
      return .send(.passkeyReveal(round: round, nonce: currentNonce))

    case .passkeyReveal(let incomingRound, let hostNonce):
      guard incomingRound == round, let hostCommitment else {
        throw PasskeyError.unexpectedResponse("passkeyReveal(round: \(incomingRound)) without host commitment")
      }
      guard let bit = Passkey.bit(round, of: code),
            hostNonce.count == Passkey.nonceLength,
            Passkey.opens(
              hostCommitment,
              by: Passkey.Role.host,
              ownKey: ownKey,
              peerKey: peerKey,
              round: round,
              nonce: hostNonce,
              bit: bit
            )
      else {
        throw PasskeyError.hostCommitmentMismatch(round: round)
      }
      if round + 1 >= Passkey.rounds {
        return .passed
      }
      round += 1
      self.hostCommitment = nil
      self.currentNonce = Pairing.random(count: Passkey.nonceLength)
      return .send(try commitRequest(for: round))

    case .codeRejected(let reason):
      return .codeRejected(reason)

    case .authenticationFailed(let reason):
      return .authenticationFailed(reason)

    default:
      throw PasskeyError.unexpectedResponse(String(describing: response))
    }
  }

  private func commitRequest(for targetRound: Int) throws -> ControlRequest {
    guard let bit = Passkey.bit(targetRound, of: code) else {
      throw PasskeyError.invalidCodeFormat
    }
    let commitment = Passkey.commitment(
      role: Passkey.Role.phone,
      ownKey: ownKey,
      peerKey: peerKey,
      round: targetRound,
      nonce: currentNonce,
      bit: bit
    )
    return .passkeyCommit(round: targetRound, commitment: commitment)
  }
}
