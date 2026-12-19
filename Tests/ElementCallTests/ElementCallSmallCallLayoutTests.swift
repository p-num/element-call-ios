//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

@testable import ElementCallHost
@testable import ElementCallKit
@testable import ElementCallUI
import Foundation
import Testing

/// The small-call layout's rules (spec 019), as arithmetic with no view.
@MainActor
struct ElementCallSmallCallLayoutTests {
    private typealias Fixtures = ElementCallPreviewFixtures
    private typealias Layout = ElementCallSmallCallLayout
    
    private let me = Fixtures.tile("Me", isLocal: true, hasVideo: true)
    
    /// The phones `ios.md` works its figures out on, so a test failing here and the plan's tables
    /// can be compared number for number. An iPhone 17: 370 of card width and a 626 band.
    private static let iPhone17 = ElementCallStageLayout.Metrics(area: CGSize(width: 402, height: 756), bottomInset: 34, controlsClearance: 84, topBleed: 120)
    /// An iPhone SE (3rd generation): 343 of card width and a 495 band, with no home indicator.
    private static let iPhoneSE = ElementCallStageLayout.Metrics(area: CGSize(width: 375, height: 591), bottomInset: 0, controlsClearance: 84, topBleed: 80)
    /// An iPhone 17 on its side, the stage running under the sensor housing on the leading edge.
    private static let landscape = ElementCallStageLayout.Metrics(area: CGSize(width: 874, height: 402), bottomInset: 21, leadingInset: 62, trailingInset: 62, controlsClearance: 84)
    /// The two portrait phones, for parameterised tests: arguments are built off the main actor,
    /// where the metrics cannot be.
    enum Phone: CaseIterable {
        case iPhone17, iPhoneSE
        
        var metrics: ElementCallStageLayout.Metrics {
            self == .iPhone17 ? ElementCallSmallCallLayoutTests.iPhone17 : ElementCallSmallCallLayoutTests.iPhoneSE
        }
    }
    
    /// The floating tile above a shown control bar.
    private static let chromeShown = Layout.FloatingInsets(top: 0, bottom: 84)
    
    private static func people(_ names: [String], speaking: String? = nil, video: Set<String> = []) -> [ElementCallTile] {
        names.map { Fixtures.tile($0, hasVideo: video.contains($0), isSpeaking: $0 == speaking) }
    }
    
    /// Remote tiles in the core's order, which below the ranking threshold is join order.
    private func arrange(_ remote: [ElementCallTile],
                         own: Bool = true,
                         speaker: MatrixRTCTileID? = nil,
                         corner: ElementCallOwnTileCorner = .bottomRight,
                         insets: Layout.FloatingInsets = chromeShown,
                         metrics: ElementCallStageLayout.Metrics = iPhone17) -> ElementCallStageLayout {
        let tiles = (own ? [me] : []) + remote
        let viewport = CGRect(origin: .zero, size: metrics.area)
        return Layout.arrange(.init(tiles: tiles,
                                    metrics: metrics,
                                    speakerID: speaker,
                                    floatingPosition: .init(corner),
                                    floatingInsets: insets),
                              viewport: viewport)
    }
    
    private func frame(of tile: ElementCallTile, in layout: ElementCallStageLayout) throws -> CGRect {
        try #require(layout.placements.first { $0.id == tile.id }).frame
    }
    
    private func placement(of tile: ElementCallTile, in layout: ElementCallStageLayout) throws -> ElementCallTilePlacement {
        try #require(layout.placements.first { $0.id == tile.id })
    }
    
    /// Points compared to a tenth: the arithmetic divides, and the plan's tables are rounded.
    private func close(_ lhs: CGFloat, _ rhs: CGFloat, within tolerance: CGFloat = 0.5) -> Bool {
        abs(lhs - rhs) <= tolerance
    }
    
    // MARK: - Selection (R1, R8, R33)
    
    @Test
    func appliesUpToFiveTilesAndNotSixInEitherDirection() {
        let five = [me] + Self.people(["B", "C", "D", "E"])
        let six = five + Self.people(["F"])
        #expect(Layout.applies(to: five))
        #expect(!Layout.applies(to: six))
        #expect(Layout.applies(to: Array(six.dropLast())))
    }
    
    /// R8: a remote share sends even a two-person call to the grid, and is not what is counted.
    @Test
    func aRemoteShareSelectsTheGrid() {
        #expect(!Layout.applies(to: [me, Fixtures.share("Bob"), Fixtures.tile("Bob")]))
    }
    
    /// R1: a participant with their camera off is still a tile.
    @Test
    func aCameraOffParticipantCounts() {
        #expect(!Layout.applies(to: [me] + Self.people(["B", "C", "D", "E", "F"])))
    }
    
    // MARK: - Alone and one to one (R3, R4)
    
    /// R3: alone, our tile floats in its corner as in any other small call, in both orientations.
    @Test
    func aloneOurTileFloatsInItsCorner() throws {
        for metrics in [Self.iPhone17, Self.landscape] {
            let layout = arrange([], metrics: metrics)
            let own = try placement(of: me, in: layout)
            #expect(own.appearance == .floating)
            #expect(own.frame == Layout.floatingFrame(position: .init(.bottomRight), size: own.frame.size, metrics: metrics, insets: Self.chromeShown))
            #expect(layout.placements.count == 1)
            #expect(layout.isStatic)
            #expect(layout.readingOrder == [me.id])
        }
        #expect(!Layout.isFullBleed([me]))
        #expect(Layout.isFullBleed([me, Fixtures.tile("Bob")]))
    }
    
    /// R4: the other person runs behind both bars, and is shown whole only for a landscape picture
    /// on a portrait stage; we float over them.
    @Test
    func oneToOneTheOtherPersonFillsTheScreenAndWeFloat() throws {
        let bob = Fixtures.tile("Bob", hasVideo: true)
        let portrait = arrange([bob])
        let remote = try placement(of: bob, in: portrait)
        #expect(remote.appearance == .fullBleed)
        #expect(remote.contentFit == .fitWhenLandscape)
        #expect(remote.frame.minY == -120)
        #expect(remote.frame.maxY == 756)
        #expect(try placement(of: me, in: portrait).appearance == .floating)
        
        let landscape = arrange([bob], metrics: Self.landscape)
        #expect(try placement(of: bob, in: landscape).contentFit == .standard)
        #expect(try frame(of: bob, in: landscape) == CGRect(x: 0, y: 0, width: 874, height: 402))
        #expect(try placement(of: me, in: landscape).appearance == .floating)
    }
    
    // MARK: - Portrait (R2, R5, R6, R11)
    
    /// R2, R5: with three tiles or more our tile is inline and first, the same size as the others.
    @Test(arguments: [2, 3, 4])
    func fromThreeTilesOurTileIsInlineAndFirst(remoteCount: Int) throws {
        let remote = Self.people(Array(["Bob", "Carol", "Dan", "Erin"].prefix(remoteCount)))
        let layout = arrange(remote)
        let own = try placement(of: me, in: layout)
        #expect(own.appearance == .card)
        #expect(try own.frame.size == frame(of: remote[0], in: layout).size)
        #expect(try own.frame.minY == 0 && own.frame.minX <= frame(of: remote[0], in: layout).minX)
        #expect(layout.readingOrder == [me.id] + remote.map(\.id))
    }
    
    /// R5: three tiles, one per row, 4:3, as wide as fits above the controls and centred: the full
    /// width only on a stage tall enough for three full-width rows.
    @Test(arguments: Phone.allCases)
    func threeTilesAreStackedRows(phone: Phone) throws {
        let metrics = phone.metrics
        let remote = Self.people(["Bob", "Carol"])
        let layout = arrange(remote, metrics: metrics)
        let frames = try ([me] + remote).map { try frame(of: $0, in: layout) }
        let height = min(metrics.cardsWidth * 3 / 4, (metrics.cardsBottom - 24) / 3)
        #expect(frames.allSatisfy { close($0.height, height) && close($0.width, height * 4 / 3) })
        #expect(frames[0].minY == 0)
        #expect(close(frames[1].minY - frames[0].maxY, 12) && close(frames[2].minY - frames[1].maxY, 12))
        #expect(frames[2].maxY <= metrics.cardsBottom + 0.5)
        #expect(frames.allSatisfy { close($0.midX, (metrics.cardsLeading + metrics.cardsTrailing) / 2) })
    }
    
    /// R6: four tiles, a 2×2 from the top.
    @Test(arguments: Phone.allCases)
    func fourTilesAreATwoByTwo(phone: Phone) throws {
        let metrics = phone.metrics
        let remote = Self.people(["Bob", "Carol", "Dan"])
        let layout = arrange(remote, metrics: metrics)
        let frames = try ([me] + remote).map { try frame(of: $0, in: layout) }
        #expect(frames[0].origin == CGPoint(x: metrics.cardsLeading, y: 0))
        #expect(frames[1].minY == 0 && frames[1].maxX == metrics.cardsTrailing)
        #expect(frames[2].minX == metrics.cardsLeading && frames[2].minY == frames[0].maxY + 12)
        #expect(frames[3].minY == frames[2].minY && frames[3].maxX == metrics.cardsTrailing)
        #expect(frames.allSatisfy { close($0.width / $0.height, 4.0 / 3.0, within: 0.001) })
    }
    
    /// R11: five tiles, 2+2+1, the fifth the same size and centred under the others.
    @Test(arguments: Phone.allCases)
    func fiveTilesAreTwoRowsOfTwoAndOneCentred(phone: Phone) throws {
        let metrics = phone.metrics
        let remote = Self.people(["Bob", "Carol", "Dan", "Erin"])
        let layout = arrange(remote, metrics: metrics)
        let frames = try ([me] + remote).map { try frame(of: $0, in: layout) }
        #expect(Set(frames.map(\.size)).count == 1)
        #expect(frames[4].minY == frames[2].maxY + 12)
        #expect(close(frames[4].midX, (metrics.cardsLeading + metrics.cardsTrailing) / 2))
        #expect(frames[4].maxY <= metrics.cardsBottom)
    }
    
    /// R9: a speaker is shown by the ring alone. No arrangement moves, grows or raises a tile for
    /// whoever talks.
    @Test(arguments: [1, 2, 3, 4])
    func theSpeakerMovesNothing(remoteCount: Int) {
        let remote = Self.people(Array(["Bob", "Carol", "Dan", "Erin"].prefix(remoteCount)))
        #expect(arrange(remote).placements == arrange(remote, speaker: remote[0].id).placements)
    }
    
    // MARK: - Landscape (R2, R16)
    
    /// R16: ourselves inline and first, then by arrival; same-size 4:3 tiles in centred rows.
    @Test(arguments: [2, 3, 4])
    func landscapeOurTileIsInlineFirstInCentredRows(remoteCount: Int) throws {
        let remote = Self.people(Array(["Bob", "Carol", "Dan", "Erin"].prefix(remoteCount)))
        let metrics = Self.landscape
        let layout = arrange(remote, metrics: metrics)
        let own = try placement(of: me, in: layout)
        #expect(own.appearance == .card)
        let frames = try ([me] + remote).map { try frame(of: $0, in: layout) }
        #expect(Set(frames.map(\.size)).count == 1)
        #expect(close(frames[0].width / frames[0].height, 4.0 / 3.0, within: 0.001))
        #expect(frames[0].minX < frames[1].minX)
        // Each row centred across the cards, and the block on the screen.
        for row in Dictionary(grouping: frames, by: \.minY).values {
            let span = row.reduce(CGRect.null) { $0.union($1) }
            #expect(close(span.minX - metrics.cardsLeading, metrics.cardsTrailing - span.maxX))
        }
        let block = frames.reduce(CGRect.null) { $0.union($1) }
        #expect(close(block.midY, metrics.area.height / 2), "centred on the screen's height")
        #expect(layout.readingOrder == ([me] + remote).map(\.id))
    }
    
    /// R16: the lone tile of the second row is the size of the others.
    @Test
    func landscapeFiveIsARowOfFourAndARowOfOne() throws {
        let remote = Self.people(["Bob", "Carol", "Dan", "Erin"])
        let layout = arrange(remote, metrics: Self.landscape)
        let frames = try ([me] + remote).map { try frame(of: $0, in: layout) }
        #expect(Set(frames.prefix(4).map(\.minY)).count == 1)
        #expect(frames[4].minY > frames[0].maxY)
        #expect(frames[4].size == frames[0].size)
        #expect(close(frames[4].midX, (Self.landscape.cardsLeading + Self.landscape.cardsTrailing) / 2))
        // Wide enough that four fill the row: shrinking is only for two rows that do not fit.
        #expect(close(frames[0].width, (Self.landscape.cardsWidth - 36) / 4))
    }
    
    // MARK: - Order (R7, R13, R27)
    
    /// R7: the order given is the order placed and read. Below the ranking threshold that is the
    /// core's join order, which is what makes it arrival.
    @Test
    func theCoresOrderIsTheOrderPlacedAndRead() throws {
        let bob = Fixtures.tile("Bob")
        let carol = Fixtures.tile("Carol")
        let dan = Fixtures.tile("Dan")
        let layout = arrange([bob, carol, dan])
        let frames = try [me, bob, carol, dan].map { try frame(of: $0, in: layout) }
        #expect(frames == frames.sorted { ($0.minY, $0.minX) < ($1.minY, $1.minX) })
        #expect(layout.readingOrder == [me.id, bob.id, carol.id, dan.id])
        // Everyone in the small layout is below the threshold the core is given.
        #expect(Layout.rankingThreshold == Layout.maximumTiles - 1)
    }
    
    /// Each placement carries its rank, for the detail window, which covers every remote tile.
    @Test
    func placementsCarryRanksAndEverythingIsLive() throws {
        let bob = Fixtures.tile("Bob")
        let carol = Fixtures.tile("Carol")
        let layout = arrange([carol, bob])
        #expect(try placement(of: carol, in: layout).orderIndex == 0)
        #expect(try placement(of: bob, in: layout).orderIndex == 1)
        #expect(try placement(of: me, in: layout).orderIndex == nil)
        #expect(layout.detailWindow.ranks == 0..<2)
        #expect(layout.placements.allSatisfy { $0.visibility == .live })
        #expect(layout.hiddenTileIDs.isEmpty)
        #expect(layout.contentHeight == Self.iPhone17.area.height)
    }
    
    // MARK: - Our floating tile (R10, R17, R19, R21, R28)
    
    @Test
    func theFloatingTileOnlyTurnsWideOnALandscapeStage() {
        #expect(Layout.floatingSize(hasVideo: false, videoAspect: 16.0 / 9.0, isLandscape: false) == Layout.floatingAvatarSize)
        #expect(Layout.floatingSize(hasVideo: true, videoAspect: 9.0 / 16.0, isLandscape: true) == Layout.floatingPortraitSize)
        #expect(Layout.floatingSize(hasVideo: true, videoAspect: 4.0 / 3.0, isLandscape: false) == Layout.floatingPortraitSize)
        #expect(Layout.floatingSize(hasVideo: true, videoAspect: 4.0 / 3.0, isLandscape: true) == Layout.floatingLandscapeSize)
        // Before the first frame, the stage's orientation.
        #expect(Layout.floatingSize(hasVideo: true, videoAspect: nil, isLandscape: false) == Layout.floatingPortraitSize)
        #expect(Layout.floatingSize(hasVideo: true, videoAspect: nil, isLandscape: true) == Layout.floatingLandscapeSize)
        // A portrait shape and its landscape turn, and a square: whatever the sizes are tuned to.
        #expect(Layout.floatingPortraitSize.width == Layout.floatingLandscapeSize.height)
        #expect(Layout.floatingAvatarSize.width == Layout.floatingAvatarSize.height)
    }
    
    @Test
    func wideFramesKeepThePortraitInsetInPlaceAcrossCameraFlipsAndSwaps() throws {
        let peer = Fixtures.tile("Bob", hasVideo: true)
        // A portrait window can have a wider content area once the top bar is subtracted.
        let compact = ElementCallStageLayout.Metrics(area: CGSize(width: 400, height: 370), bottomInset: 0, controlsClearance: 84, topBleed: 80)
        for metrics in [Self.iPhone17, Self.iPhoneSE, compact] {
            var input = ElementCallStageLayout.Input(tiles: [me, peer], metrics: metrics,
                                                     floatingPosition: .init(x: 0.38, y: 0.62), floatingInsets: Self.chromeShown)
            let initial = try frame(of: me, in: ElementCallStageLayout.compute(input))
            #expect(initial.size == Layout.floatingPortraitSize)
            for aspect: CGFloat in [4.0 / 3.0, 3.0 / 4.0, 16.0 / 9.0] {
                input.ownVideoAspect = aspect
                #expect(try frame(of: me, in: ElementCallStageLayout.compute(input)) == initial)
                input.swappedPeerID = peer.id
                #expect(try frame(of: peer, in: ElementCallStageLayout.compute(input)) == initial)
                input.swappedPeerID = nil
            }
        }
    }
    
    /// R19: bottom right over a shown bar ends 16 pt inside the cards' trailing edge and 16 pt above
    /// the bar, which on an iPhone 17 is x 386, y 622.
    @Test
    func theFloatingTileSitsInItsCornerClearOfTheChrome() {
        let size = Layout.floatingPortraitSize
        let metrics = Self.iPhone17
        let bottomRight = Layout.floatingFrame(position: .init(.bottomRight), size: size, metrics: metrics, insets: Self.chromeShown)
        #expect(bottomRight.maxX == 386 && bottomRight.maxY == 622)
        #expect(bottomRight.size == size)
        #expect(Layout.floatingFrame(position: .init(.bottomRight), size: size, metrics: metrics, insets: .zero).maxY == metrics.safeBottom - 16)
        #expect(Layout.floatingFrame(position: .init(.topLeft), size: size, metrics: metrics, insets: .init(top: 60, bottom: 84)).origin == CGPoint(x: 16, y: 76))
    }
    
    @Test
    func aDragStopsAtTheEdge() {
        let bounds = CGRect(x: 16, y: 16, width: 370, height: 600)
        let frame = CGRect(x: 246, y: 406, width: 140, height: 210)
        #expect(Layout.clampedDrag(CGSize(width: 500, height: 500), from: frame, in: bounds) == .zero)
        #expect(Layout.clampedDrag(CGSize(width: -1000, height: -1000), from: frame, in: bounds) == CGSize(width: -230, height: -390))
        #expect(Layout.clampedDrag(CGSize(width: -10, height: 0), from: frame, in: bounds) == CGSize(width: -10, height: 0))
    }
    
    private func drop(_ x: CGFloat, _ y: CGFloat, velocityX: CGFloat = 0, velocityY: CGFloat = 0) -> ElementCallFloatingPosition {
        Layout.releasePosition(frame: CGRect(x: x, y: y, width: 100, height: 150),
                               velocity: CGSize(width: velocityX, height: velocityY),
                               in: CGRect(x: 16, y: 60, width: 400, height: 750))
    }
    
    @Test
    func deliberateDropsStayFreeExceptWithinTwentyFourPointsOfEachEdge() {
        #expect(drop(166, 360, velocityX: 50, velocityY: -20) == .init(x: 0.5, y: 0.5))
        #expect(drop(40, 360) == .init(x: 0, y: 0.5))
        #expect(drop(292, 360) == .init(x: 1, y: 0.5))
        #expect(drop(116, 84) == .init(x: 1.0 / 3, y: 0))
        #expect(drop(166, 636) == .init(x: 0.5, y: 1))
        #expect(drop(41, 85).x > 0 && drop(41, 85).y > 0)
        #expect(drop(26, 648).corner == .bottomLeft)
        #expect(drop(-100, 2000).corner == .bottomLeft)
        #expect(drop(166, 360).corner == nil)
    }
    
    @Test
    func flicksUseSpeedThenEachAxisAndProjectTheOtherAxisFor160Milliseconds() {
        #expect(drop(166, 360, velocityX: 449) == .init(x: 0.5, y: 0.5))
        #expect(drop(166, 360, velocityX: 450) == .init(x: 1, y: 0.5))
        #expect(drop(166, 360, velocityX: -360, velocityY: -270).corner == .topLeft)
        #expect(drop(166, 360, velocityX: -400, velocityY: -250).corner == .topLeft)
        #expect(drop(166, 360, velocityX: 450, velocityY: 150) == .init(x: 1, y: 0.54))
        #expect(drop(166, 100, velocityX: -700, velocityY: -100).corner == .topLeft)
        #expect(drop(166, 360, velocityX: -800, velocityY: 600).corner == .bottomLeft)
    }
    
    @Test
    func positionSurvivesChangesInSafeAreaChromeAndOrientation() {
        let position = ElementCallFloatingPosition(x: 0.25, y: 0.7)
        for metrics in [Self.iPhone17, Self.landscape] {
            let size = Layout.floatingSize(hasVideo: true, videoAspect: nil, isLandscape: metrics.isLandscape)
            for insets in [Self.chromeShown, .zero, .init(top: 64, bottom: 84)] {
                let frame = Layout.floatingFrame(position: position, size: size, metrics: metrics, insets: insets)
                let bounds = Layout.floatingBounds(metrics: metrics, insets: insets)
                #expect(bounds.contains(frame))
                #expect(close(frame.minX, bounds.minX + 0.25 * (bounds.width - frame.width)))
                #expect(close(frame.minY, bounds.minY + 0.7 * (bounds.height - frame.height)))
            }
        }
    }
    
    @Test
    func theFloatingTileClearsTheSharingBannerEvenWhenTheTopBarHides() {
        let barHeight: CGFloat = 44
        let bannerHeight: CGFloat = 36
        let spacing = ElementCallView.topChromeSpacing
        for metrics in [Self.iPhone17, Self.landscape] {
            let contentTop = ElementCallView.topClearance(isLandscape: metrics.isLandscape, isFullscreen: false, topBarHeight: barHeight, bannerHeight: bannerHeight)
            for visible in [true, false] {
                let insets = ElementCallView.floatingInsets(isLandscape: metrics.isLandscape,
                                                            isFullBleed: true,
                                                            isVisible: visible,
                                                            topBarHeight: barHeight,
                                                            bannerHeight: bannerHeight,
                                                            controlsHeight: ElementCallView.controlsClearance)
                let frame = Layout.floatingFrame(position: .init(x: 0.5, y: 0), size: Layout.floatingPortraitSize, metrics: metrics, insets: insets)
                let bannerBottom = (visible ? barHeight + spacing : 0) + bannerHeight
                #expect(contentTop + frame.minY == bannerBottom + spacing + Layout.floatingMargin)
            }
        }
    }
    
    @Test
    func aBottomCenterDropClearsOnlyAVisibleRaisedHandBanner() {
        var state = Fixtures.connected(tiles: [me, Fixtures.tile("Bob"), Fixtures.carol])
        state.isHandRaised = true
        state.tiles.removeLast()
        func bottomGap(height: CGFloat, visible: Bool = true) -> CGFloat {
            let controls = ElementCallFloatingControls.floatingClearance(in: state, raisedHandHeight: height)
            let insets = ElementCallView.floatingInsets(isLandscape: false, isFullBleed: true, isVisible: visible, topBarHeight: 44, bannerHeight: nil, controlsHeight: controls)
            let frame = Layout.floatingFrame(position: .init(x: 0.5, y: 1), size: Layout.floatingPortraitSize, metrics: Self.iPhone17, insets: insets)
            return Self.iPhone17.safeBottom - frame.maxY
        }
        let ordinaryGap = ElementCallView.controlsClearance + Layout.floatingMargin
        #expect(bottomGap(height: 40) == ordinaryGap + 8 + 40)
        #expect(bottomGap(height: 64) == ordinaryGap + 8 + 64)
        #expect(bottomGap(height: 64, visible: false) == Layout.floatingMargin)
        state.presentedSheet = .reactions
        #expect(bottomGap(height: 64) == ordinaryGap)
        state.presentedSheet = nil
        state.isHandRaised = false
        #expect(bottomGap(height: 64) == ordinaryGap)
    }
    
    @Test
    func collapsedTravelHasAFiniteFallbackAndTheTileFitsATinyStage() {
        let frame = CGRect(x: 16, y: 60, width: 100, height: 150)
        #expect(Layout.releasePosition(frame: frame, velocity: .zero, in: frame).corner == .bottomRight)
        let narrow = CGRect(x: 16, y: 60, width: 124, height: 750)
        let flick = CGSize(width: 200, height: 500)
        #expect(Layout.releasePosition(frame: frame, velocity: flick, in: narrow).corner == .bottomLeft)
        let metrics = ElementCallStageLayout.Metrics(area: CGSize(width: 96, height: 200), bottomInset: 20, controlsClearance: 84)
        let tiny = Layout.floatingFrame(position: .init(.bottomRight), size: frame.size, metrics: metrics, insets: Self.chromeShown)
        #expect(Layout.floatingBounds(metrics: metrics, insets: Self.chromeShown).contains(tiny))
        #expect(tiny.width > 0 && tiny.height > 0)
    }
    
    @Test
    func tappingTheFloatingTileExchangesFramesWithoutChangingIdentityPositionOrChrome() throws {
        let peer = Fixtures.tile("Bob")
        var state = Fixtures.connected(tiles: [me, peer], isDirect: true)
        state.isCameraEnabled = true
        state.canSwitchCamera = true
        let context = ElementCallScreenContext.preview(state: state)
        #expect(!context.showsCameraSwitchInHeader)
        let position = ElementCallFloatingPosition(x: 0.38, y: 0.62)
        context.floatingPosition = position
        let chrome = context.stageChrome.isVisible
        func layout() -> ElementCallStageLayout {
            ElementCallStageLayout.compute(.init(tiles: state.tiles, metrics: Self.iPhone17,
                                                 floatingPosition: context.floatingPosition, swappedPeerID: context.swappedPeerID))
        }
        let initial = layout()
        context.tapFloatingTile(me.id)
        let swapped = layout()
        #expect(context.showsCameraSwitchInHeader)
        let floating = try frame(of: me, in: initial)
        let main = try frame(of: peer, in: initial)
        #expect(try frame(of: peer, in: swapped) == floating)
        #expect(try frame(of: me, in: swapped) == main)
        #expect(try placement(of: peer, in: swapped).appearance == .floating)
        #expect(try placement(of: peer, in: swapped).orderIndex == 0)
        #expect(try placement(of: me, in: swapped).appearance == .fullBleed)
        #expect(swapped.readingOrder == [me.id, peer.id])
        #expect(swapped.pictureInPictureTileID == peer.id)
        context.tapFloatingTile(me.id)
        #expect(context.swappedPeerID == peer.id)
        context.tapFloatingTile(peer.id)
        #expect(layout() == initial)
        #expect(!context.showsCameraSwitchInHeader)
        #expect(context.floatingPosition == position)
        #expect(context.stageChrome.isVisible == chrome)
    }
    
    @Test
    func turningTheCameraOffForgetsTheSwapButKeepsTheDrop() {
        let peer = Fixtures.tile("Bob")
        var state = Fixtures.connected(tiles: [me, peer])
        state.isCameraEnabled = true
        let context = ElementCallScreenContext.harness(state: state)
        context.floatingPosition = .init(x: 0.3, y: 0.4)
        context.tapFloatingTile(me.id)
        #expect(context.swappedPeerID == peer.id)
        context.send(viewAction: .toggleCamera)
        #expect(context.swappedPeerID == nil)
        context.tapFloatingTile(me.id)
        #expect(context.swappedPeerID == nil)
        context.send(viewAction: .toggleCamera)
        #expect(context.swappedPeerID == nil)
        #expect(context.floatingPosition == .init(x: 0.3, y: 0.4))
    }
    
    @Test
    func startingALocalShareClearsTheSwapAndBlocksTapsUntilSharingStops() {
        let peer = Fixtures.tile("Bob")
        var state = Fixtures.connected(tiles: [me, peer], isScreenSharingEnabled: true)
        state.isCameraEnabled = true
        let context = ElementCallScreenContext.harness(state: state)
        context.floatingPosition = .init(x: 0.3, y: 0.4)
        context.tapFloatingTile(me.id)
        #expect(context.swappedPeerID == peer.id)
        context.send(viewAction: .toggleScreenShare)
        #expect(context.swappedPeerID == nil)
        context.tapFloatingTile(me.id)
        #expect(context.swappedPeerID == nil)
        context.send(viewAction: .toggleScreenShare)
        #expect(context.swappedPeerID == nil)
        context.tapFloatingTile(me.id)
        #expect(context.swappedPeerID == peer.id)
        #expect(context.floatingPosition == .init(x: 0.3, y: 0.4))
    }
    
    @Test
    func voiceOverSwapFollowsTheFloatingTileAndWithdrawsWhenUnavailable() {
        let peer = Fixtures.tile("Bob")
        var state = Fixtures.connected(tiles: [me, peer])
        state.isCameraEnabled = true
        let context = ElementCallScreenContext.harness(state: state)
        #expect(!LetroL10n.a11ySwapTiles.isEmpty)
        #expect(context.swappableTileID == me.id)
        context.tapFloatingTile(me.id)
        #expect(context.swappableTileID == peer.id)
        context.fullscreenTileID = me.id
        #expect(context.swappableTileID == nil)
        context.fullscreenTileID = nil
        context.send(viewAction: .toggleCamera)
        #expect(context.swappableTileID == nil)
        state.connection = .calling(callee: peer.userID, ring: .sending)
        #expect(ElementCallScreenContext.preview(state: state).swappableTileID == nil)
    }
    
    @Test
    func onlyALivePairWithLocalVideoCanSwap() {
        let peer = Fixtures.tile("Bob")
        var state = Fixtures.connected(tiles: [me, peer])
        state.isCameraEnabled = true
        #expect(state.swappablePeerID == peer.id)
        let context = ElementCallScreenContext.preview(state: state)
        context.fullscreenTileID = peer.id
        context.tapFloatingTile(me.id)
        #expect(context.swappedPeerID == nil)
        state.isMaximized = false
        let minimized = ElementCallScreenContext.preview(state: state)
        minimized.tapFloatingTile(me.id)
        #expect(minimized.swappedPeerID == nil)
        state.isMaximized = true
        state.connection = .calling(callee: peer.userID, ring: .sending)
        #expect(state.swappablePeerID == nil)
        state.connection = .connectingMedia
        #expect(state.swappablePeerID == nil)
        state.connection = .connected
        for tiles in [[me], [peer], [me, peer, Fixtures.carol], [me, Fixtures.share("Bob")], [Fixtures.alice, peer], [me, Fixtures.tile("Me")]] {
            state.tiles = tiles
            #expect(state.swappablePeerID == nil)
        }
    }
    
    /// R18: corners are physical, so the arithmetic has no notion of reading direction to follow.
    @Test
    func theCornerIsKeptAcrossLayouts() throws {
        let topLeft = try frame(of: me, in: arrange([Fixtures.tile("Bob")], corner: .topLeft))
        #expect(topLeft.minX == Self.iPhone17.cardsLeading)
        #expect(topLeft.minY == 16)
        let alone = try frame(of: me, in: arrange([Fixtures.tile("Bob")], corner: .topLeft, metrics: Self.landscape))
        #expect(alone.minX == Self.landscape.cardsLeading)
    }
    
    // MARK: - Speaker (R9, R15)
    
    /// Two people starting together: the first in the order, which is the first to have arrived.
    @Test
    func theFirstSpeakerInTheOrderIsChosen() {
        let bob = Fixtures.tile("Bob", isSpeaking: true)
        let carol = Fixtures.tile("Carol", isSpeaking: true)
        #expect(Layout.speaker(tiles: [me, bob, carol], held: nil) == bob.id)
    }
    
    /// Talking over each other does not swap the tile on top on every word.
    @Test
    func theHeldSpeakerKeepsTheSlotWhileStillSpeaking() {
        let bob = Fixtures.tile("Bob", isSpeaking: true)
        let carol = Fixtures.tile("Carol", isSpeaking: true)
        let tiles = [me, bob, carol]
        #expect(Layout.speaker(tiles: tiles, held: carol.id) == carol.id)
    }
    
    /// R9: when nobody is speaking the last speaker stays, until they leave.
    @Test
    func theLastSpeakerIsHeldThroughSilenceUntilTheyLeave() {
        let bob = Fixtures.tile("Bob")
        let carol = Fixtures.tile("Carol")
        let tiles = [me, bob, carol]
        #expect(Layout.speaker(tiles: tiles, held: carol.id) == carol.id)
        let gone = [me, bob]
        #expect(Layout.speaker(tiles: gone, held: carol.id) == nil)
    }
    
    /// R15: we never count as the speaker, however loud.
    @Test
    func weAreNeverTheSpeaker() {
        let loudMe = Fixtures.tile("Me", isLocal: true, isSpeaking: true)
        let tiles = [loudMe, Fixtures.tile("Bob")]
        #expect(Layout.speaker(tiles: tiles, held: nil) == nil)
    }
    
    // MARK: - Picture in Picture (R15)
    
    @Test
    func pictureInPictureFollowsTheSpeakerThenTheFirstArrivalThenUs() {
        let bob = Fixtures.tile("Bob")
        let carol = Fixtures.tile("Carol")
        let tiles = [me, bob, carol]
        #expect(Layout.pictureInPictureTile(tiles: tiles, speakerID: carol.id) == carol.id)
        #expect(Layout.pictureInPictureTile(tiles: tiles, speakerID: nil) == bob.id)
        #expect(Layout.pictureInPictureTile(tiles: [me], speakerID: nil) == me.id)
    }
    
    /// The window follows the small call's choice exactly, and the grid's spotlight with fallbacks.
    @Test
    func theWindowIsTheSmallCallsChoiceExactlyAndTheSpotlightOtherwise() {
        let carol = Fixtures.tile("Carol", isSpeaking: true)
        let small = Fixtures.connected(tiles: [me, Fixtures.tile("Bob"), carol])
        #expect(small.pictureInPictureTile.id == carol.id)
        #expect(small.pictureInPictureTile.isExact)
        let share = Fixtures.share("Bob")
        let grid = Fixtures.connected(tiles: [me, share, Fixtures.tile("Bob"), carol])
        #expect(grid.pictureInPictureTile.id == share.id)
        #expect(!grid.pictureInPictureTile.isExact)
    }
    
    // MARK: - Accessibility (R25-R27)
    
    /// R26: our tile says whether our camera is on, and where it floats; inline, no corner.
    @Test
    func ourTileIsAnnouncedWithItsCameraAndCorner() {
        #expect(ElementCallTileView.ownLabel(name: "You", hasVideo: true, corner: .bottomRight) == "You, Camera on, Bottom right")
        #expect(ElementCallTileView.ownLabel(name: "You", hasVideo: false, corner: .topLeft) == "You, Camera off, Top left")
        #expect(ElementCallTileView.ownLabel(name: "You", hasVideo: true, corner: nil) == "You, Camera on")
    }
    
    /// R25: every corner but the one it is in, so VoiceOver can reach all four without a drag.
    @Test
    func theOtherThreeCornersAreOfferedAsActions() {
        for corner in ElementCallOwnTileCorner.allCases {
            let offered = ElementCallTileView.cornersToMoveTo(from: corner)
            #expect(offered.count == 3)
            #expect(!offered.contains(corner))
        }
        #expect(ElementCallTileView.cornersToMoveTo(from: nil) == ElementCallOwnTileCorner.allCases)
        #expect(ElementCallTileView.moveLabel(to: .bottomLeft) == "Move to bottom left")
    }
    
    /// R27: floating, our tile is read after the other person; inline, first, as drawn.
    @Test
    func floatingOurTileIsReadLastAndInlineFirst() {
        #expect(arrange([]).readingOrder == [me.id])
        let bob = Fixtures.tile("Bob")
        #expect(arrange([bob]).readingOrder == [bob.id, me.id])
        let remote = Self.people(["Bob", "Carol"])
        #expect(arrange(remote).readingOrder == [me.id] + remote.map(\.id))
    }
}

extension ElementCallSmallCallLayoutTests {
    @Test
    func anInterruptedCameraDropsTheSwapWithoutChangingTheControlOrTheBoxPosition() async throws {
        let scenario = try MatrixRTCScenario.parse("0s B", name: "interrupted")
        let player = MatrixRTCScenarioPlayer(scenario: scenario)
        await player.start()
        _ = await player.step()
        try await player.call.setCameraEnabled(true)
        let controller = ElementCallController.fake(connection: .connected, room: ElementCallFakeRoom(isDirect: true), call: player.call)
        let model = ElementCallScreenViewModel(controller: controller)
        let context = model.context
        func waitForVideo(_ visible: Bool) async throws {
            for _ in 0..<200 where context.viewState.tiles.first?.hasVideo != visible {
                try await Task.sleep(for: .milliseconds(5))
            }
            try #require(context.viewState.tiles.first?.hasVideo == visible)
        }
        
        try await waitForVideo(true)
        let local = try #require(context.viewState.tiles.first?.id)
        context.floatingPosition = .init(x: 0.35, y: 0.64)
        context.tapFloatingTile(local)
        try #require(context.swappedPeerID != nil)
        await player.call.handleCameraInterruption(true)
        try await waitForVideo(false)
        #expect(context.viewState.isCameraEnabled)
        context.tapFloatingTile(local)
        #expect(context.swappedPeerID == nil)
        await player.call.handleCameraInterruption(false)
        try await waitForVideo(true)
        #expect(model.context.swappedPeerID == nil)
        #expect(context.floatingPosition == .init(x: 0.35, y: 0.64))
        await player.call.disconnect()
    }
    
    @Test
    func onlyTheInitialOutgoingDirectJoinShowsCallingBeforeRingStatusArrives() {
        let room = ElementCallFakeRoom(isDirect: true)
        for connection: ElementCallConnection in [.joining, .connectingMedia] {
            let controller = ElementCallController.fake(connection: connection, room: room, isAudioCall: true)
            let state = ElementCallScreenViewModel(controller: controller).context.viewState
            #expect(state.outgoingRingPhase == .sending)
            #expect(state.isAudioCall)
            #expect(!state.isRinging)
            let answering = ElementCallController.fake(connection: connection, room: room)
            answering.setPreviewState(callData: .init(isAudioCall: true, isStartingCall: false), room: room, connection: connection)
            #expect(ElementCallScreenViewModel(controller: answering).context.viewState.outgoingRingPhase == nil)
            let group = ElementCallController.fake(connection: connection)
            #expect(ElementCallScreenViewModel(controller: group).context.viewState.outgoingRingPhase == nil)
        }
        let reconnecting = ElementCallController.fake(connection: .connectingMedia, room: room, connectedAt: .now)
        #expect(ElementCallScreenViewModel(controller: reconnecting).context.viewState.outgoingRingPhase == nil)
        let refused = ElementCallController.fake(connection: .failed(.microphoneRefused), room: room)
        #expect(ElementCallScreenViewModel(controller: refused).context.viewState.outgoingRingPhase == nil)
        let ring = MatrixRTCRingPhase.ringing(eventID: "$invite", sentAt: .now, lifetime: .seconds(30))
        let ringing = ElementCallController.fake(connection: .calling(callee: "@bob:example.org", ring: ring), room: room)
        #expect(ElementCallScreenViewModel(controller: ringing).context.viewState.outgoingRingPhase == ring)
    }
}
