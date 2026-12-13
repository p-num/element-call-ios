// Generated using SwiftGen, from Tools/SwiftGen/Templates/Strings.stencil. Do not edit: run scripts/download-strings.sh.

import Foundation

package nonisolated enum LetroL10n {
  /// Ringing %1$@
  package static func a11yRinging(_ p1: Any) -> String {
    ElementCallLocalization.string("Letro", "element_call_a11y_ringing", String(describing: p1))
  }
  /// Video call · Calling…
  package static var videoCalling: String { ElementCallLocalization.string("Letro", "element_call_video_calling") }
  /// Video call · Ringing…
  package static var videoRinging: String { ElementCallLocalization.string("Letro", "element_call_video_ringing") }
  /// Voice call · Calling…
  package static var voiceCalling: String { ElementCallLocalization.string("Letro", "element_call_voice_calling") }
  /// Voice call · Ringing…
  package static var voiceRinging: String { ElementCallLocalization.string("Letro", "element_call_voice_ringing") }
}
