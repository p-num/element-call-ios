//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import ElementCallHost
import ElementCallKit
import SwiftUI

/// The full-screen call. This is what a host presents.
///
/// The view model is passed in rather than built here so the host owns its lifetime, which is what
/// its own coordinators expect, and so the observation it starts is not restarted by a redraw.
///
/// Everything the inner view needs, the Picture in Picture anchor, the live call for the video
/// tiles, and the host's style, is wired here rather than being asked of the host.
public struct ElementCallScreen: View {
    private let viewModel: ElementCallScreenViewModel
    
    public init(viewModel: ElementCallScreenViewModel) {
        self.viewModel = viewModel
    }
    
    public var body: some View {
        ElementCallView(context: viewModel.context,
                        pictureInPictureSourceView: viewModel.pictureInPictureSourceView) { [viewModel] in
            viewModel.call
        }
        .environment(\.elementCallStyle, viewModel.context.style)
        .environment(\.elementCallOwnVideo, ElementCallOwnVideo { [viewModel] in viewModel.ownVideo })
        .reportInterfaceOrientation { [viewModel] in viewModel.updateInterfaceOrientation($0) }
    }
}

/// The camera normally tags frames with its own horizon-level capture angle. The scene's interface
/// orientation supplies the fallback, including on a Mac. A half turn changes the orientation
/// without resizing the view, so listen for device turns and read the scene each time.
private struct InterfaceOrientationReporter: ViewModifier {
    /// To the controller rather than to the call, which does not exist in the lobby: the camera is
    /// already running there, and its frames have to be the right way up at the hand-over (045 R34).
    let report: (UIInterfaceOrientation) -> Void
    
    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
                reportCurrent()
            }
            .onAppear {
                // UIKit only posts the notification while someone has asked for it. Paired with the
                // end below, which is refcounted, so this does not disturb anyone else asking.
                UIDevice.current.beginGeneratingDeviceOrientationNotifications()
                reportCurrent()
            }
            .onDisappear {
                UIDevice.current.endGeneratingDeviceOrientationNotifications()
            }
    }
    
    private func reportCurrent() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        report(scene.interfaceOrientation)
    }
}

private extension View {
    func reportInterfaceOrientation(_ report: @escaping (UIInterfaceOrientation) -> Void) -> some View {
        modifier(InterfaceOrientationReporter(report: report))
    }
}
