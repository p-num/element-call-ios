// Generated using SwiftGen, from Tools/SwiftGen/Templates/Strings.stencil. Do not edit: run scripts/download-strings.sh.

import Foundation

package nonisolated enum LetroL10n {
  /// Ringing %1$@
  package static func a11yRinging(_ p1: Any) -> String {
    ElementCallLocalization.string("Letro", "element_call_a11y_ringing", String(describing: p1))
  }
  /// Swap video tiles
  package static var a11ySwapTiles: String { ElementCallLocalization.string("Letro", "element_call_a11y_swap_tiles") }
  /// Camera interrupted
  package static var cameraInterrupted: String { ElementCallLocalization.string("Letro", "element_call_camera_interrupted") }
  /// Microphone and camera interrupted
  package static var captureInterrupted: String { ElementCallLocalization.string("Letro", "element_call_capture_interrupted") }
  /// Resuming call…
  package static var captureResuming: String { ElementCallLocalization.string("Letro", "element_call_capture_resuming") }
  /// Media interrupted
  package static var mediaInterrupted: String { ElementCallLocalization.string("Letro", "element_call_media_interrupted") }
  /// Microphone interrupted
  package static var microphoneInterrupted: String { ElementCallLocalization.string("Letro", "element_call_microphone_interrupted") }
  /// Temporarily on hold
  package static var onHold: String { ElementCallLocalization.string("Letro", "element_call_on_hold") }
  /// Resume
  package static var resumeHold: String { ElementCallLocalization.string("Letro", "element_call_resume_hold") }
  /// %1$@: %2$@
  package static func peerInterruption(_ p1: Any, _ p2: Any) -> String {
    ElementCallLocalization.string("Letro", "element_call_peer_interruption", String(describing: p1), String(describing: p2))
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
