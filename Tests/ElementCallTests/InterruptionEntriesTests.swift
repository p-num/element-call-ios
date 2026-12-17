//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

@testable import ElementCallHost
import ElementCallKit
@testable import ElementCallUI
import Foundation
import Testing

/// The core's causes grouped into the list's three entries (034 R13, R23, R29, R38).
@Suite("Interruption entries")
struct InterruptionEntriesTests {
    private let outage = MatrixRTCSignallingHealth.unreachable(since: Date(timeIntervalSince1970: 100))
    
    @Test(arguments: [true, false])
    func localCaptureRecovery(isDirect: Bool) {
        var state = ElementCallScreenViewState(roomName: "Room", isDirect: isDirect, connection: .connected)
        state.updateCaptureInterruption(microphone: .recovering, camera: .ready)
        #expect(state.captureInterruption == LetroL10n.captureResuming)
        state.updateCaptureInterruption(microphone: .recovering, camera: .unavailable)
        #expect(state.captureInterruption == LetroL10n.cameraInterrupted)
        state.updateCaptureInterruption(microphone: .unavailable, camera: .recovering)
        #expect(state.captureInterruption == LetroL10n.microphoneInterrupted)
        state.updateCaptureInterruption(microphone: .unavailable, camera: .unavailable)
        #expect(state.captureInterruption == LetroL10n.captureInterrupted)
        state.updateCaptureInterruption(isSystemInterrupted: true, microphone: .ready, camera: .ready)
        #expect(state.captureInterruption == LetroL10n.onHold)
        #expect(state.interruptionNotice?.name == nil)
        #expect(state.interruptionNotice?.status == LetroL10n.onHold)
        state.updateCaptureInterruption(isSystemInterrupted: false, microphone: .ready, camera: .ready)
        #expect(state.captureInterruption == nil)
        #expect(state.interruptionNotice == nil)
    }
    
    @Test
    func captureWarningDefersToReconnectionAndClearsOutsideLiveCalls() {
        var state = ElementCallScreenViewState(roomName: "Room", connection: .connected)
        state.isOwnMediaReconnecting = true
        state.updateCaptureInterruption(microphone: .unavailable, camera: .ready)
        #expect(state.captureInterruption == nil)
        state.isOwnMediaReconnecting = false
        state.updateCaptureInterruption(microphone: .unavailable, camera: .ready)
        #expect(state.captureInterruption == LetroL10n.microphoneInterrupted)
        state.connection = .idle
        state.updateCaptureInterruption(microphone: .unavailable, camera: .ready)
        #expect(state.captureInterruption == nil)
    }
    
    @Test
    func nothingInterruptedIsNoEntry() {
        #expect(ElementCallInterruption.entries(signalling: .reachable, record: .none).isEmpty)
        #expect(ElementCallInterruption.entries(signalling: .reachable, record: nil).isEmpty)
    }
    
    /// Before media there is no record, and the server is the one cause that can already be known.
    @Test
    func theServerEntryNeedsNoMedia() {
        #expect(ElementCallInterruption.entries(signalling: outage, record: nil)
            == [.ownServer(isMembershipLapsed: false)])
    }
    
    @Test
    func eachSideIsItsOwnEntryInOrder() {
        let record = MatrixRTCInterruptions(signalling: outage,
                                            isOwnMembershipLapsed: true,
                                            ownMedia: .reconnecting,
                                            membersUnreachable: ["@bob:x:B"],
                                            unableToDecrypt: ["@carol:x:C"],
                                            unmappable: ["PA_xyz"])
        
        #expect(ElementCallInterruption.entries(signalling: outage, record: record)
            == [.ownServer(isMembershipLapsed: true), .ownMedia, .othersMedia])
    }
    
    /// They get no tile and none of our keys, so there is nothing to tell the user, outage or not.
    @Test
    func anUnmappableParticipantAloneIsNoEntry() {
        let record = MatrixRTCInterruptions(unmappable: ["PA_xyz"])
        #expect(ElementCallInterruption.entries(signalling: .reachable, record: record).isEmpty)
    }
    
    /// Signalling back is not the republish landed: the others still cannot see us until it does.
    @Test
    func aLapseOutlivesTheOutage() {
        let record = MatrixRTCInterruptions(isOwnMembershipLapsed: true)
        #expect(ElementCallInterruption.entries(signalling: .reachable, record: record)
            == [.ownServer(isMembershipLapsed: true)])
    }
    
    @Test
    func eitherConnectionCauseIsTheOthersEntry() {
        for record in [MatrixRTCInterruptions(membersReconnecting: ["a"]),
                       MatrixRTCInterruptions(membersUnreachable: ["a"])] {
            #expect(ElementCallInterruption.entries(signalling: .reachable, record: record) == [.othersMedia])
        }
    }
    
    /// A late key, a wedged session, an untrusted device and federation lag all look alike from
    /// here, and none is a service of ours down: the member's tile says it, the indicator does not.
    @Test
    func aMissingKeyIsNoEntry() {
        let record = MatrixRTCInterruptions(unableToDecrypt: ["a"])
        #expect(ElementCallInterruption.entries(signalling: .reachable, record: record).isEmpty)
    }
    
    @Test
    func ourOwnMediaUnreachableIsStillOurEntry() {
        let record = MatrixRTCInterruptions(ownMedia: .unreachable)
        #expect(ElementCallInterruption.entries(signalling: .reachable, record: record) == [.ownMedia])
    }
    
    /// The start of the call, which the screen already says (C11).
    @Test
    func ourMediaFirstConnectingIsNoEntry() {
        let record = MatrixRTCInterruptions(ownMedia: .connecting)
        #expect(ElementCallInterruption.entries(signalling: .reachable, record: record).isEmpty)
    }
}

@Suite("Interruption notice")
@MainActor
struct InterruptionNoticeTests {
    typealias Fixtures = ElementCallPreviewFixtures
    
    @Test
    func firstInterruptedPersonTakesPrecedenceUntilAllPeersRecover() {
        var own = Fixtures.alice
        own.peerInterruption = .interrupted
        var share = Fixtures.share("Carol")
        share.peerInterruption = .unavailable
        var state = Fixtures.connected(tiles: [own, share, Fixtures.bob])
        state.updateCaptureInterruption(microphone: .unavailable, camera: .ready)
        #expect(state.interruptionNotice?.message == LetroL10n.microphoneInterrupted)
        
        var heidi = Fixtures.tile("Heidi")
        heidi.peerInterruption = .interrupted
        state.tiles.append(heidi)
        #expect(state.interruptionNotice?.message == "\u{2068}Heidi\u{2069}: Temporarily on hold")
        var carol = Fixtures.carol
        carol.peerInterruption = .resuming
        state.tiles.insert(carol, at: 2)
        #expect(state.interruptionNotice?.message == "\u{2068}Carol\u{2069}: Resuming call…")
        state.tiles[2].peerInterruption = .unavailable
        #expect(state.interruptionNotice?.message == "\u{2068}Carol\u{2069}: Media interrupted")
        state.tiles.remove(at: 2)
        #expect(state.interruptionNotice?.name == "Heidi")
        state.tiles.removeLast()
        #expect(state.interruptionNotice?.message == LetroL10n.microphoneInterrupted)
        state.updateCaptureInterruption(microphone: .ready, camera: .ready)
        #expect(state.interruptionNotice == nil)
    }
    
    private func secondDevice(userID: String, name: String) -> ElementCallTile {
        ElementCallTile(id: MatrixRTCTileID(memberID: "\(userID):second"),
                        userID: userID,
                        displayName: name,
                        avatarURL: nil,
                        isLocal: false,
                        isMicrophoneMuted: false,
                        hasVideo: false,
                        isSpeaking: false,
                        handPosition: nil,
                        isHero: false,
                        stats: nil)
    }
    
    @Test
    func missingProfileFallsBackToUserIDThenStatus() {
        var bob = Fixtures.bob
        bob.peerInterruption = .interrupted
        for name in [bob.userID, "", "  \n\t", "\u{200B}\u{202E}"] {
            bob.displayName = name
            let state = Fixtures.connected(tiles: [Fixtures.alice, bob], isDirect: true)
            #expect(state.interruptionNotice?.name == bob.userID)
            #expect(state.interruptionNotice?.status == LetroL10n.onHold)
        }
        
        var unnamed = secondDevice(userID: "", name: " ")
        unnamed.peerInterruption = .interrupted
        let state = Fixtures.connected(tiles: [Fixtures.alice, unnamed])
        #expect(state.interruptionNotice?.message == LetroL10n.onHold)
    }
    
    @Test
    func duplicateNamesAreQualifiedOnlyForDistinctRemotePeople() {
        var bob = Fixtures.bob
        bob.peerInterruption = .interrupted
        var own = Fixtures.alice
        own.displayName = "Bob"
        var share = Fixtures.share("Carol")
        share.displayName = "Bob"
        let otherDevice = secondDevice(userID: bob.userID, name: "Bob")
        let ownDevice = secondDevice(userID: own.userID, name: "Bob")
        var state = Fixtures.connected(tiles: [own, ownDevice, share, otherDevice, bob])
        #expect(state.interruptionNotice?.name == "Bob")
        
        var carol = Fixtures.carol
        carol.displayName = "  Bo\u{200B}b \n"
        state.tiles.append(carol)
        #expect(state.interruptionNotice?.name == "Bob (\(bob.userID))")
        state.tiles.removeLast()
        #expect(state.interruptionNotice?.name == "Bob")
    }
    
    @Test
    func profileNamesPreservePersianAndJoinersWithoutDirectionOverrides() {
        var bob = Fixtures.bob
        bob.peerInterruption = .interrupted
        bob.displayName = " \u{202E}سارا\u{202C}\t  می\u{200C}روم\n👩‍💻 "
        var state = Fixtures.connected(tiles: [bob])
        #expect(state.interruptionNotice?.name == "سارا می\u{200C}روم 👩‍💻")
        state.tiles[0].displayName = "  123456  "
        #expect(state.interruptionNotice?.name == "123456")
    }
    
    @Test
    func reconnectAndTeardownHideTheNoticeEvenBeforeTileCleanup() throws {
        var bob = Fixtures.bob
        bob.peerInterruption = .resuming
        bob.displayName = "  رضا\n  100% "
        var state = Fixtures.connected(tiles: [Fixtures.alice, bob], isDirect: true)
        state.isOwnMediaReconnecting = true
        #expect(state.interruptionNotice == nil)
        state.isOwnMediaReconnecting = false
        let message = try #require(state.interruptionNotice?.message)
        #expect(message.contains("\u{2068}رضا 100%\u{2069}"))
        // Foundation can add another pair of isolates around each substitution.
        let visible = message.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
        #expect(visible == "رضا 100%: Resuming call…")
        state.connection = .ended(.left)
        #expect(state.interruptionNotice == nil)
    }
}

/// What an interruption disables, and what it never does (034 R15).
@Suite("Interrupted controls")
@MainActor
struct InterruptedControlsTests {
    typealias Fixtures = ElementCallPreviewFixtures
    
    @Test
    func theHandWaitsForOurServer() {
        var state = Fixtures.connected(tiles: Fixtures.group)
        #expect(state.isHandControlEnabled)
        state.isSignallingReachable = false
        #expect(!state.isHandControlEnabled)
    }
    
    /// A share in progress can always be stopped; only starting one needs our media server.
    @Test
    func onlyStartingAShareWaitsForOurMediaServer() {
        var state = Fixtures.connected(tiles: Fixtures.group, isScreenSharingEnabled: true)
        state.isOwnMediaReconnecting = true
        #expect(!state.isScreenShareControlEnabled)
        state.isScreenSharing = true
        #expect(state.isScreenShareControlEnabled)
    }
}

/// What a tile shows while its media does not arrive (034 R23, R29, R33, R34, C6).
@Suite("Interrupted tiles")
@MainActor
struct InterruptedTileTests {
    private func tiles(_ remote: MatrixRTCTile, own: MatrixRTCTile? = nil, missingKeys: Set<String> = []) -> [ElementCallTile] {
        ElementCallScreenViewModel.tiles(roster: MatrixRTCTileRoster([remote]),
                                         own: own,
                                         profiles: [:],
                                         youLabel: "You",
                                         isLocalMicrophoneMuted: false,
                                         localHasVideo: true,
                                         missingKeys: missingKeys)
    }
    
    private func bob(connection: MatrixRTCConnectionState = .connected, unableToDecrypt: MatrixRTCUnableToDecrypt? = nil) -> MatrixRTCTile {
        MatrixRTCTile(id: MatrixRTCTileID(memberID: "@bob:x:B"), userID: "@bob:x", hasVideo: true, connection: connection, unableToDecrypt: unableToDecrypt)
    }
    
    @Test
    func eachCauseIsTheTilesState() {
        #expect(tiles(bob()).first?.mediaState == .live)
        #expect(tiles(bob(connection: .reconnecting)).first?.mediaState == .reconnecting)
        #expect(tiles(bob(connection: .unreachable)).first?.mediaState == .reconnecting)
        #expect(tiles(bob(unableToDecrypt: .missingKey)).first?.mediaState == .undecryptable)
        #expect(tiles(bob(unableToDecrypt: .badKey)).first?.mediaState == .undecryptable)
        #expect(tiles(bob(unableToDecrypt: .notEncrypted)).first?.mediaState == .notEncrypted)
    }
    
    /// Nothing decrypts over a connection that is down, so the connection is the one to say.
    @Test
    func aLostConnectionWinsOverDecryption() {
        #expect(tiles(bob(connection: .reconnecting, unableToDecrypt: .missingKey)).first?.mediaState == .reconnecting)
    }
    
    /// Past the wait the tile says whether the key is missing or does not decrypt, and only while so.
    @Test
    func aMemberMissingKeysSaysSo() {
        #expect(tiles(bob(unableToDecrypt: .missingKey), missingKeys: ["@bob:x:B"]).first?.mediaState == .keysMissing)
        #expect(tiles(bob(unableToDecrypt: .badKey), missingKeys: ["@bob:x:B"]).first?.mediaState == .keyInvalid)
        #expect(tiles(bob(), missingKeys: ["@bob:x:B"]).first?.mediaState == .live)
        #expect(tiles(bob(connection: .reconnecting, unableToDecrypt: .missingKey), missingKeys: ["@bob:x:B"]).first?.mediaState == .reconnecting)
    }
    
    /// Media sent in clear will never play, so there is nothing to wait for.
    @Test
    func mediaSentInClearSaysSoAtOnce() {
        #expect(tiles(bob(unableToDecrypt: .notEncrypted), missingKeys: ["@bob:x:B"]).first?.mediaState == .notEncrypted)
    }
    
    @Test
    func ourOwnTileConnectingIsNotReconnecting() {
        let own = MatrixRTCTile(id: MatrixRTCTileID(memberID: "@me:x:M"), userID: "@me:x", isLocal: true, hasVideo: true, connection: .connecting)
        #expect(tiles(bob(), own: own).first?.mediaState == .connecting)
    }
    
    @Test
    func ourOwnTileCarriesOurMediaServer() {
        let own = MatrixRTCTile(id: MatrixRTCTileID(memberID: "@me:x:M"), userID: "@me:x", isLocal: true, hasVideo: true, connection: .reconnecting)
        let mine = tiles(bob(), own: own).first
        #expect(mine?.isLocal == true)
        #expect(mine?.mediaState == .reconnecting)
        // Our picture is the camera in our hand, so it is never gated off.
        #expect(mine?.hasVideo == true)
    }
}

/// What the list says (034 R13, R17).
@Suite("Interruption text")
struct InterruptionTextTests {
    @Test
    func theLapseChangesTheServerEntryRatherThanAddingOne() {
        #expect(ElementCallInterruption.ownServer(isMembershipLapsed: false).text == L10n.interruptionOwnServer)
        #expect(ElementCallInterruption.ownServer(isMembershipLapsed: true).text == L10n.interruptionOwnServerLapsed)
    }
}
