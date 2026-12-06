import SwiftUI

/// A short fade behind the status bar / Dynamic Island, so content scrolling
/// up under the clock dissolves into the background instead of colliding
/// with it. Put it in a top-aligned ZStack over a full-height ScrollView.
struct StatusBarScrim: View {
    var color: Color = NTColor.pine

    var body: some View {
        GeometryReader { g in
            LinearGradient(stops: [.init(color: color, location: 0),
                                   .init(color: color.opacity(0.92), location: 0.6),
                                   .init(color: color.opacity(0), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: g.safeAreaInsets.top + 16)
                .ignoresSafeArea(edges: .top)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
