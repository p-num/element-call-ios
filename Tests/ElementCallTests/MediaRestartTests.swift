//
// Copyright 2026 Letro.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import AVFoundation
@testable import ElementCallHost
@testable import ElementCallKit
import Testing

@MainActor
struct MediaRestartTests {
    @Test
    func resumeReportsTheFirstAttemptEvenWithoutARetry() {
        var resuming = MediaRestart(state: .recovering)
        #expect(resuming.state == .recovering)
        resuming.stopRetrying()
        #expect(resuming.state == .unavailable)
        resuming = MediaRestart(state: .recovering)
        let scheduled = resuming.schedule()
        #expect(scheduled?.delayMilliseconds == 300)
    }
    
    @Test
    func aLateDeviceStartCannotRenewAnExpiredDeadline() throws {
        var device = MediaRestart(state: .recovering)
        let frame = try #require(device.frameAttempt)
        device.expire()
        #expect(device.reportedState == .unavailable)
        // startRunning returns while this attempt still owes the first frame.
        device.beginRetry()
        #expect(device.reportedState == .unavailable)
        #expect(device.frameAttempt == frame)
        device.confirmFrame(frame)
        #expect(device.reportedState == .ready)
    }
    
    @Test
    func aLatePublicationStillRequiresItsOwnFirstFrame() throws {
        for status in [MatrixRTCMediaRecoveryState.recovering, .unavailable] {
            var late = MediaRestart(continuing: status)
            let frame = try #require(late.frameAttempt)
            #expect(late.reportedState == status)
            late.confirmFrame(frame)
            #expect(late.reportedState == .ready)
        }
    }
    
    @Test
    func retryNeedsItsOwnFrameAndCanFailAgain() throws {
        var recovery = MediaRestart(state: .unavailable)
        #expect(recovery.frameAttempt == nil)
        recovery.beginRetry()
        let first = try #require(recovery.frameAttempt)
        #expect(recovery.state == .recovering)
        recovery.stopRetrying()
        #expect(recovery.state == .unavailable)
        recovery.beginRetry()
        let next = try #require(recovery.frameAttempt)
        recovery.confirmFrame(first)
        #expect(recovery.state == .recovering)
        recovery.confirmFrame(next)
        #expect(recovery.state == .ready)
        #expect(recovery.frameAttempt == nil)
    }
    
    @Test
    func aDelayedFrameCannotConfirmAScheduledRetry() throws {
        var recovery = MediaRestart(state: .recovering)
        let first = try #require(recovery.frameAttempt)
        let scheduled = recovery.schedule()
        let ticket = try #require(scheduled)
        #expect(recovery.frameAttempt == nil)
        let accepted = recovery.claim(ticket)
        #expect(accepted)
        recovery.confirmFrame(first)
        #expect(recovery.state == .recovering)
        let current = try #require(recovery.frameAttempt)
        recovery.confirmFrame(current)
        #expect(recovery.state == .ready)
    }
    
    @Test
    func onlyOneRetryCanRunAndTheBudgetIsBounded() throws {
        var recovery = MediaRestart()
        #expect(recovery.state == .ready)
        for delay in [300, 900, 1800] {
            let scheduled = recovery.schedule()
            let ticket = try #require(scheduled)
            #expect(ticket.delayMilliseconds == delay)
            let overlapping = recovery.schedule()
            #expect(overlapping == nil)
            #expect(recovery.state == .recovering)
            let accepted = recovery.claim(ticket)
            #expect(accepted)
            let duplicate = recovery.claim(ticket)
            #expect(!duplicate)
        }
        let exhausted = recovery.schedule()
        #expect(exhausted == nil)
        #expect(recovery.state == .unavailable)
        recovery = MediaRestart()
        #expect(recovery.state == .ready)
    }
    
    @Test
    func permanentFailureOnlyEndsAnActiveRetry() throws {
        var recovery = MediaRestart()
        recovery.stopRetrying()
        #expect(recovery.state == .ready)
        let scheduled = recovery.schedule()
        let ticket = try #require(scheduled)
        recovery.stopRetrying()
        #expect(recovery.state == .recovering)
        let accepted = recovery.claim(ticket)
        #expect(accepted)
        recovery.stopRetrying()
        #expect(recovery.state == .unavailable)
    }
    
    @Test
    func anotherHoldOrOffRetiresPendingWorkEvenAtTheSameDelay() throws {
        var recovery = MediaRestart()
        let old = recovery.schedule()
        let retired = try #require(old)
        recovery = MediaRestart()
        let fresh = recovery.schedule()
        let current = try #require(fresh)
        let staleAccepted = recovery.claim(retired)
        #expect(!staleAccepted)
        let accepted = recovery.claim(current)
        #expect(accepted)
    }
    
    @Test
    func retryBusyAudioDevicesOnly() {
        let busy = NSError(domain: NSOSStatusErrorDomain, code: Int(AVAudioSession.ErrorCode.isBusy.rawValue))
        #expect(CallAudioEngine.isTemporaryStartFailure(busy))
        let permanent = NSError(domain: NSOSStatusErrorDomain, code: -50)
        #expect(!CallAudioEngine.isTemporaryStartFailure(permanent))
    }
    
    @Test
    func voiceAndVideoRestoreAnExplicitRouteAfterInterruption() {
        let outputs: [CallAudioOutput] = [.speaker, .receiver]
        #expect(ElementCallController.routeToRestore(preference: .speaker, current: .receiver, outputs: outputs, video: false) == .speaker)
        #expect(ElementCallController.routeToRestore(preference: .receiver, current: .speaker, outputs: outputs, video: true) == .receiver)
        #expect(ElementCallController.routeToRestore(preference: nil, current: .receiver, outputs: outputs, video: true) == .speaker)
        #expect(ElementCallController.routeToRestore(preference: nil, current: .receiver, outputs: outputs, video: false) == nil)
    }
    
    @Test
    func preserveExternalDeviceAndSkipUnavailableOrAlreadySelectedOutputs() {
        let headset = CallAudioOutput(kind: .bluetooth, id: "bluetooth", name: "Headset")
        let outputs: [CallAudioOutput] = [.speaker, headset]
        #expect(ElementCallController.routeToRestore(preference: .speaker, current: headset, outputs: outputs, video: true) == nil)
        #expect(ElementCallController.routeToRestore(preference: .receiver, current: .speaker, outputs: outputs, video: true) == nil)
        #expect(ElementCallController.routeToRestore(preference: .speaker, current: .speaker, outputs: outputs, video: false) == nil)
    }
}
