// swiftlint:disable all
// Generated using SwiftGen, from Tools/SwiftGen/Templates/Strings.stencil. Do not edit: run scripts/download-strings.sh.

import Foundation

package nonisolated enum L10n {
  /// Audio output
  package static var a11yAudioOutput: String { ElementCallLocalization.string("Localizable", "element_call_a11y_audio_output") }
  /// Back camera
  package static var a11yBackCamera: String { ElementCallLocalization.string("Localizable", "element_call_a11y_back_camera") }
  /// Calling %1$@
  package static func a11yCalling(_ p1: Any) -> String {
    ElementCallLocalization.string("Localizable", "element_call_a11y_calling", String(describing: p1))
  }
  /// Camera not allowed
  package static var a11yCameraNotAllowed: String { ElementCallLocalization.string("Localizable", "element_call_a11y_camera_not_allowed") }
  /// Camera off
  package static var a11yCameraOff: String { ElementCallLocalization.string("Localizable", "element_call_a11y_camera_off") }
  /// Camera on
  package static var a11yCameraOn: String { ElementCallLocalization.string("Localizable", "element_call_a11y_camera_on") }
  /// Bottom left
  package static var a11yCornerBottomLeft: String { ElementCallLocalization.string("Localizable", "element_call_a11y_corner_bottom_left") }
  /// Bottom right
  package static var a11yCornerBottomRight: String { ElementCallLocalization.string("Localizable", "element_call_a11y_corner_bottom_right") }
  /// Top left
  package static var a11yCornerTopLeft: String { ElementCallLocalization.string("Localizable", "element_call_a11y_corner_top_left") }
  /// Top right
  package static var a11yCornerTopRight: String { ElementCallLocalization.string("Localizable", "element_call_a11y_corner_top_right") }
  /// Full screen
  package static var a11yEnterFullscreen: String { ElementCallLocalization.string("Localizable", "element_call_a11y_enter_fullscreen") }
  /// Exit full screen
  package static var a11yExitFullscreen: String { ElementCallLocalization.string("Localizable", "element_call_a11y_exit_fullscreen") }
  /// Front camera
  package static var a11yFrontCamera: String { ElementCallLocalization.string("Localizable", "element_call_a11y_front_camera") }
  /// Hand raised, number %1$d in the queue
  package static func a11yHandRaisedPosition(_ p1: Int) -> String {
    ElementCallLocalization.string("Localizable", "element_call_a11y_hand_raised_position", p1)
  }
  /// Raised
  package static var a11yHandRaisedState: String { ElementCallLocalization.string("Localizable", "element_call_a11y_hand_raised_state") }
  /// Hang up
  package static var a11yHangUp: String { ElementCallLocalization.string("Localizable", "element_call_a11y_hang_up") }
  /// Your camera
  package static var a11yLobbyCamera: String { ElementCallLocalization.string("Localizable", "element_call_a11y_lobby_camera") }
  /// Lower hand
  package static var a11yLowerHand: String { ElementCallLocalization.string("Localizable", "element_call_a11y_lower_hand") }
  /// Connecting
  package static var a11yMediaConnecting: String { ElementCallLocalization.string("Localizable", "element_call_a11y_media_connecting") }
  /// Unable to decrypt
  package static var a11yMediaKeyInvalid: String { ElementCallLocalization.string("Localizable", "element_call_a11y_media_key_invalid") }
  /// Encryption keys missing
  package static var a11yMediaKeysMissing: String { ElementCallLocalization.string("Localizable", "element_call_a11y_media_keys_missing") }
  /// Not encrypted
  package static var a11yMediaNotEncrypted: String { ElementCallLocalization.string("Localizable", "element_call_a11y_media_not_encrypted") }
  /// Reconnecting
  package static var a11yMediaReconnecting: String { ElementCallLocalization.string("Localizable", "element_call_a11y_media_reconnecting") }
  /// Waiting for encryption keys
  package static var a11yMediaUndecryptable: String { ElementCallLocalization.string("Localizable", "element_call_a11y_media_undecryptable") }
  /// Microphone muted
  package static var a11yMicrophoneMuted: String { ElementCallLocalization.string("Localizable", "element_call_a11y_microphone_muted") }
  /// Minimize call
  package static var a11yMinimizeCall: String { ElementCallLocalization.string("Localizable", "element_call_a11y_minimize_call") }
  /// More options
  package static var a11yMoreOptions: String { ElementCallLocalization.string("Localizable", "element_call_a11y_more_options") }
  /// Move to bottom left
  package static var a11yMoveToBottomLeft: String { ElementCallLocalization.string("Localizable", "element_call_a11y_move_to_bottom_left") }
  /// Move to bottom right
  package static var a11yMoveToBottomRight: String { ElementCallLocalization.string("Localizable", "element_call_a11y_move_to_bottom_right") }
  /// Move to top left
  package static var a11yMoveToTopLeft: String { ElementCallLocalization.string("Localizable", "element_call_a11y_move_to_top_left") }
  /// Move to top right
  package static var a11yMoveToTopRight: String { ElementCallLocalization.string("Localizable", "element_call_a11y_move_to_top_right") }
  /// Mute microphone
  package static var a11yMuteMicrophone: String { ElementCallLocalization.string("Localizable", "element_call_a11y_mute_microphone") }
  /// Muted
  package static var a11yMuted: String { ElementCallLocalization.string("Localizable", "element_call_a11y_muted") }
  /// Show the next spotlight
  package static var a11yNextHero: String { ElementCallLocalization.string("Localizable", "element_call_a11y_next_hero") }
  /// Show the previous spotlight
  package static var a11yPreviousHero: String { ElementCallLocalization.string("Localizable", "element_call_a11y_previous_hero") }
  /// Raise hand
  package static var a11yRaiseHand: String { ElementCallLocalization.string("Localizable", "element_call_a11y_raise_hand") }
  /// Return to call, %1$@
  package static func a11yReturnToCallInterruptedIos(_ p1: Any) -> String {
    ElementCallLocalization.string("Localizable", "element_call_a11y_return_to_call_interrupted_ios", String(describing: p1))
  }
  /// Return to call
  package static var a11yReturnToCallIos: String { ElementCallLocalization.string("Localizable", "element_call_a11y_return_to_call_ios") }
  /// Selected
  package static var a11ySelected: String { ElementCallLocalization.string("Localizable", "element_call_a11y_selected") }
  /// Send a reaction
  package static var a11ySendReaction: String { ElementCallLocalization.string("Localizable", "element_call_a11y_send_reaction") }
  /// Send reaction %1$@
  package static func a11ySendReactionEmoji(_ p1: Any) -> String {
    ElementCallLocalization.string("Localizable", "element_call_a11y_send_reaction_emoji", String(describing: p1))
  }
  /// Settings
  package static var a11ySettings: String { ElementCallLocalization.string("Localizable", "element_call_a11y_settings") }
  /// Sharing their screen
  package static var a11ySharingScreen: String { ElementCallLocalization.string("Localizable", "element_call_a11y_sharing_screen") }
  /// Speaking
  package static var a11ySpeaking: String { ElementCallLocalization.string("Localizable", "element_call_a11y_speaking") }
  /// Share screen
  package static var a11yStartScreenShare: String { ElementCallLocalization.string("Localizable", "element_call_a11y_start_screen_share") }
  /// Stop sharing screen
  package static var a11yStopScreenShare: String { ElementCallLocalization.string("Localizable", "element_call_a11y_stop_screen_share") }
  /// Switch camera
  package static var a11ySwitchCamera: String { ElementCallLocalization.string("Localizable", "element_call_a11y_switch_camera") }
  /// Turn the camera off
  package static var a11yTurnCameraOff: String { ElementCallLocalization.string("Localizable", "element_call_a11y_turn_camera_off") }
  /// Turn the camera on
  package static var a11yTurnCameraOn: String { ElementCallLocalization.string("Localizable", "element_call_a11y_turn_camera_on") }
  /// Unavailable
  package static var a11yUnavailable: String { ElementCallLocalization.string("Localizable", "element_call_a11y_unavailable") }
  /// Unmute microphone
  package static var a11yUnmuteMicrophone: String { ElementCallLocalization.string("Localizable", "element_call_a11y_unmute_microphone") }
  /// Back
  package static var actionBack: String { ElementCallLocalization.string("Localizable", "element_call_action_back") }
  /// Cancel
  package static var actionCancel: String { ElementCallLocalization.string("Localizable", "element_call_action_cancel") }
  /// Close
  package static var actionClose: String { ElementCallLocalization.string("Localizable", "element_call_action_close") }
  /// Open settings
  package static var actionOpenSettings: String { ElementCallLocalization.string("Localizable", "element_call_action_open_settings") }
  /// Return
  package static var actionReturnIos: String { ElementCallLocalization.string("Localizable", "element_call_action_return_ios") }
  /// Stop
  package static var actionStop: String { ElementCallLocalization.string("Localizable", "element_call_action_stop") }
  /// Bluetooth
  package static var audioDeviceBluetooth: String { ElementCallLocalization.string("Localizable", "element_call_audio_device_bluetooth") }
  /// Phone
  package static var audioDeviceEarpiece: String { ElementCallLocalization.string("Localizable", "element_call_audio_device_earpiece") }
  /// Headphones
  package static var audioDeviceHeadphones: String { ElementCallLocalization.string("Localizable", "element_call_audio_device_headphones") }
  /// Speaker
  package static var audioDeviceSpeaker: String { ElementCallLocalization.string("Localizable", "element_call_audio_device_speaker") }
  /// USB device
  package static var audioDeviceUsb: String { ElementCallLocalization.string("Localizable", "element_call_audio_device_usb") }
  /// Audio output
  package static var audioOutputTitle: String { ElementCallLocalization.string("Localizable", "element_call_audio_output_title") }
  /// Call
  package static var call: String { ElementCallLocalization.string("Localizable", "element_call_call") }
  /// Call ended
  package static var callEnded: String { ElementCallLocalization.string("Localizable", "element_call_call_ended") }
  /// Call failed
  package static var callFailed: String { ElementCallLocalization.string("Localizable", "element_call_call_failed") }
  /// Call in progress
  package static var callInProgress: String { ElementCallLocalization.string("Localizable", "element_call_call_in_progress") }
  /// Calling…
  package static var calling: String { ElementCallLocalization.string("Localizable", "element_call_calling") }
  /// Connecting…
  package static var connecting: String { ElementCallLocalization.string("Localizable", "element_call_connecting") }
  /// Membership format
  package static var developerOptionsMembershipFormat: String { ElementCallLocalization.string("Localizable", "element_call_developer_options_membership_format") }
  /// MSC
  package static var developerOptionsMembershipFormatMsc: String { ElementCallLocalization.string("Localizable", "element_call_developer_options_membership_format_msc") }
  /// Room state
  package static var developerOptionsMembershipFormatRoomState: String { ElementCallLocalization.string("Localizable", "element_call_developer_options_membership_format_room_state") }
  /// Takes effect the next time you join a call.
  package static var developerOptionsNextJoin: String { ElementCallLocalization.string("Localizable", "element_call_developer_options_next_join") }
  /// Video codec
  package static var developerOptionsVideoCodec: String { ElementCallLocalization.string("Localizable", "element_call_developer_options_video_codec") }
  /// Auto (%1$@)
  package static func developerOptionsVideoCodecAuto(_ p1: Any) -> String {
    ElementCallLocalization.string("Localizable", "element_call_developer_options_video_codec_auto", String(describing: p1))
  }
  /// Takes effect the next time you join a call. Anyone whose app can’t decode it won’t see your video.
  package static var developerOptionsVideoCodecDescription: String { ElementCallLocalization.string("Localizable", "element_call_developer_options_video_codec_description") }
  /// Emoji reactions
  package static var emojiReactions: String { ElementCallLocalization.string("Localizable", "element_call_emoji_reactions") }
  /// Error
  package static var error: String { ElementCallLocalization.string("Localizable", "element_call_error") }
  /// Couldn’t connect
  package static var failureConnectionFailedTitle: String { ElementCallLocalization.string("Localizable", "element_call_failure_connection_failed_title") }
  /// Your connection to the call couldn’t be restored.
  package static var failureConnectionLost: String { ElementCallLocalization.string("Localizable", "element_call_failure_connection_lost") }
  /// Connection lost
  package static var failureConnectionLostTitle: String { ElementCallLocalization.string("Localizable", "element_call_failure_connection_lost_title") }
  /// The call’s media server couldn’t be reached.
  package static var failureConnectionNeverEstablished: String { ElementCallLocalization.string("Localizable", "element_call_failure_connection_never_established") }
  /// The call’s media server refused the connection.
  package static var failureConnectionRefused: String { ElementCallLocalization.string("Localizable", "element_call_failure_connection_refused") }
  /// Couldn’t join the call
  package static var failureJoinFailedTitle: String { ElementCallLocalization.string("Localizable", "element_call_failure_join_failed_title") }
  /// This call used the MSC membership format, which your server may not support.
  package static var failureJoinMembershipFormat: String { ElementCallLocalization.string("Localizable", "element_call_failure_join_membership_format") }
  /// Your server refused to let you join.
  package static var failureJoinRefused: String { ElementCallLocalization.string("Localizable", "element_call_failure_join_refused") }
  /// Your server didn’t respond in time.
  package static var failureJoinTimedOut: String { ElementCallLocalization.string("Localizable", "element_call_failure_join_timed_out") }
  /// Use Room state
  package static var failureUseRoomState: String { ElementCallLocalization.string("Localizable", "element_call_failure_use_room_state") }
  /// Your hand could not be lowered.
  package static var handLowerFailed: String { ElementCallLocalization.string("Localizable", "element_call_hand_lower_failed") }
  /// Your hand could not be raised.
  package static var handRaiseFailed: String { ElementCallLocalization.string("Localizable", "element_call_hand_raise_failed") }
  /// Your hand is raised
  package static var handRaisedBanner: String { ElementCallLocalization.string("Localizable", "element_call_hand_raised_banner") }
  /// %1$d of %2$d
  package static func heroPosition(_ p1: Int, _ p2: Int) -> String {
    ElementCallLocalization.string("Localizable", "element_call_hero_position", p1, p2)
  }
  /// Some participants’ audio or video isn’t reaching you
  package static var interruptionOthersMedia: String { ElementCallLocalization.string("Localizable", "element_call_interruption_others_media") }
  /// Reconnecting your audio and video
  package static var interruptionOwnMedia: String { ElementCallLocalization.string("Localizable", "element_call_interruption_own_media") }
  /// Your server is unreachable. Some services are temporarily unavailable.
  package static var interruptionOwnServer: String { ElementCallLocalization.string("Localizable", "element_call_interruption_own_server") }
  /// Your server is unreachable. Some services are temporarily unavailable.
  package static var interruptionOwnServerLapsed: String { ElementCallLocalization.string("Localizable", "element_call_interruption_own_server_lapsed") }
  /// Service interruptions
  package static var interruptions: String { ElementCallLocalization.string("Localizable", "element_call_interruptions") }
  /// Connection restored
  package static var interruptionsResolved: String { ElementCallLocalization.string("Localizable", "element_call_interruptions_resolved") }
  /// Joining…
  package static var joining: String { ElementCallLocalization.string("Localizable", "element_call_joining") }
  /// The call has ended
  package static var lobbyCallEnded: String { ElementCallLocalization.string("Localizable", "element_call_lobby_call_ended") }
  /// Group call in progress…
  package static var lobbyCallInProgress: String { ElementCallLocalization.string("Localizable", "element_call_lobby_call_in_progress") }
  /// Join call
  package static var lobbyJoin: String { ElementCallLocalization.string("Localizable", "element_call_lobby_join") }
  /// Join anyway
  package static var lobbyJoinAnyway: String { ElementCallLocalization.string("Localizable", "element_call_lobby_join_anyway") }
  /// Loading call
  package static var lobbyLoading: String { ElementCallLocalization.string("Localizable", "element_call_lobby_loading") }
  /// Plural format key: "%#@COUNT@"
  package static func lobbyMemberCount(_ p1: Int) -> String {
    ElementCallLocalization.string("Localizable", "element_call_lobby_member_count", p1)
  }
  /// Allow
  package static var lobbyMicrophoneAllow: String { ElementCallLocalization.string("Localizable", "element_call_lobby_microphone_allow") }
  /// Allow access to the microphone to join.
  package static var lobbyMicrophoneDescription: String { ElementCallLocalization.string("Localizable", "element_call_lobby_microphone_description") }
  /// Start group call
  package static var lobbyStart: String { ElementCallLocalization.string("Localizable", "element_call_lobby_start") }
  /// Lower hand
  package static var lowerHand: String { ElementCallLocalization.string("Localizable", "element_call_lower_hand") }
  /// More options
  package static var moreTitle: String { ElementCallLocalization.string("Localizable", "element_call_more_title") }
  /// OK
  package static var ok: String { ElementCallLocalization.string("Localizable", "element_call_ok") }
  /// Allow access to the camera in settings to turn it on.
  package static var permissionCameraDescription: String { ElementCallLocalization.string("Localizable", "element_call_permission_camera_description") }
  /// Camera not allowed
  package static var permissionCameraTitle: String { ElementCallLocalization.string("Localizable", "element_call_permission_camera_title") }
  /// Allow access to the microphone in settings, then start the call again.
  package static var permissionMicrophoneDescription: String { ElementCallLocalization.string("Localizable", "element_call_permission_microphone_description") }
  /// Microphone needed
  package static var permissionMicrophoneTitle: String { ElementCallLocalization.string("Localizable", "element_call_permission_microphone_title") }
  /// About
  package static var preferencesAbout: String { ElementCallLocalization.string("Localizable", "element_call_preferences_about") }
  /// matrix-rust-rtc %1$@
  package static func preferencesCoreVersion(_ p1: Any) -> String {
    ElementCallLocalization.string("Localizable", "element_call_preferences_core_version", String(describing: p1))
  }
  /// Developer options
  package static var preferencesDeveloperOptions: String { ElementCallLocalization.string("Localizable", "element_call_preferences_developer_options") }
  /// Show an animation and play a sound when anyone sends a reaction.
  package static var preferencesReactionsDescription: String { ElementCallLocalization.string("Localizable", "element_call_preferences_reactions_description") }
  /// Off
  package static var preferencesReactionsOff: String { ElementCallLocalization.string("Localizable", "element_call_preferences_reactions_off") }
  /// On
  package static var preferencesReactionsOn: String { ElementCallLocalization.string("Localizable", "element_call_preferences_reactions_on") }
  /// Show reactions
  package static var preferencesReactionsShow: String { ElementCallLocalization.string("Localizable", "element_call_preferences_reactions_show") }
  /// Show an animation when anyone sends a reaction.
  package static var preferencesReactionsShowDescription: String { ElementCallLocalization.string("Localizable", "element_call_preferences_reactions_show_description") }
  /// Silent
  package static var preferencesReactionsSilent: String { ElementCallLocalization.string("Localizable", "element_call_preferences_reactions_silent") }
  /// Play reaction sounds
  package static var preferencesReactionsSounds: String { ElementCallLocalization.string("Localizable", "element_call_preferences_reactions_sounds") }
  /// Play a sound effect when anyone sends a reaction.
  package static var preferencesReactionsSoundsDescription: String { ElementCallLocalization.string("Localizable", "element_call_preferences_reactions_sounds_description") }
  /// Reactions
  package static var preferencesReactionsTitle: String { ElementCallLocalization.string("Localizable", "element_call_preferences_reactions_title") }
  /// Sound effects
  package static var preferencesSoundEffects: String { ElementCallLocalization.string("Localizable", "element_call_preferences_sound_effects") }
  /// Sound effects volume
  package static var preferencesSoundEffectsVolume: String { ElementCallLocalization.string("Localizable", "element_call_preferences_sound_effects_volume") }
  /// Tile stats
  package static var preferencesTileStats: String { ElementCallLocalization.string("Localizable", "element_call_preferences_tile_stats") }
  /// Show each tile's media statistics.
  package static var preferencesTileStatsDescription: String { ElementCallLocalization.string("Localizable", "element_call_preferences_tile_stats_description") }
  /// Preferences
  package static var preferencesTitle: String { ElementCallLocalization.string("Localizable", "element_call_preferences_title") }
  /// Version %1$@
  package static func preferencesVersion(_ p1: Any) -> String {
    ElementCallLocalization.string("Localizable", "element_call_preferences_version", String(describing: p1))
  }
  /// Raise hand
  package static var raiseHand: String { ElementCallLocalization.string("Localizable", "element_call_raise_hand") }
  /// Reactions
  package static var reactionsTitle: String { ElementCallLocalization.string("Localizable", "element_call_reactions_title") }
  /// The other person could not be called
  package static var ringNotSent: String { ElementCallLocalization.string("Localizable", "element_call_ring_not_sent") }
  /// Could not start screen sharing
  package static var screenShareFailed: String { ElementCallLocalization.string("Localizable", "element_call_screen_share_failed") }
  /// Share screen
  package static var screenShareStart: String { ElementCallLocalization.string("Localizable", "element_call_screen_share_start") }
  /// Stop sharing screen
  package static var screenShareStop: String { ElementCallLocalization.string("Localizable", "element_call_screen_share_stop") }
  /// %1$@’s screen
  package static func sharedScreenName(_ p1: Any) -> String {
    ElementCallLocalization.string("Localizable", "element_call_shared_screen_name", String(describing: p1))
  }
  /// You’re sharing your screen
  package static var sharingYourScreen: String { ElementCallLocalization.string("Localizable", "element_call_sharing_your_screen") }
  /// You
  package static var you: String { ElementCallLocalization.string("Localizable", "element_call_you") }
}
