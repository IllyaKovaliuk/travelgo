import SwiftUI
import MapboxMaps
import CoreLocation

/// The "car navigator" camera shared by Navigate (following a route) and the live trip:
/// tilted toward the horizon, turning with the direction of travel, me in the lower part
/// of the screen so what's ahead fills it, and zooming out as speed rises so the next
/// turn shows up in time.
enum NavigatorCamera {
    static let pitch: CGFloat = 68
    /// From here up the GPS course says which way I'm going; below it (standing, slow
    /// walking) GPS course is noise and the phone's compass heading is used instead.
    static let courseOnSpeed: CLLocationSpeed = 1.6
    static let courseOffSpeed: CLLocationSpeed = 0.8

    /// Zoom bucket for a speed. Steps, not a continuous value, so the camera only
    /// re-animates when the pace really changes (walk → town → road → highway).
    static func zoomStep(speed: CLLocationSpeed) -> Int {
        let kmh = max(0, speed) * 3.6
        switch kmh {
        case ..<12: return 0
        case ..<40: return 1
        case ..<75: return 2
        default: return 3
        }
    }

    static func zoom(step: Int) -> CGFloat {
        [16.4, 15.9, 15.4, 14.9][min(max(step, 0), 3)]
    }

    /// Course-up with hysteresis, so walking pace doesn't flip the map between compass
    /// and course every few seconds.
    static func usesCourse(speed: CLLocationSpeed, wasUsing: Bool) -> Bool {
        wasUsing ? speed >= courseOffSpeed : speed >= courseOnSpeed
    }

    /// Me just above the screen's bottom chrome (`bottomInset`: the HUD / panels drawn
    /// over the map), so the way ahead gets the rest of the screen. Flat 2D keeps me a
    /// little lower than the middle instead.
    static func viewport(zoomStep: Int, bearing: FollowPuckViewportStateBearing, tilted: Bool,
                         height: CGFloat, bottomInset: CGFloat) -> Viewport {
        let h = max(0, height), b = min(max(0, bottomInset), h * 0.5)
        // padding centres the puck at (h + top − b) / 2; aim for ~70 pt above the chrome.
        let top = max(0, tilted ? h - b - 140 : (h - b) * 0.35)
        return .followPuck(zoom: zoom(step: zoomStep), bearing: bearing, pitch: tilted ? pitch : 0)
            .padding(EdgeInsets(top: top, leading: 0, bottom: b, trailing: 0))
    }

    /// The "you" arrow: a white disc with a terracotta arrowhead, rotated by the puck's
    /// bearing — the shape every car navigator uses, so it reads at a glance.
    static let arrow: UIImage = {
        let size = CGSize(width: 60, height: 60)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let c = ctx.cgContext
            c.setShadow(offset: CGSize(width: 0, height: 2), blur: 6, color: UIColor.black.withAlphaComponent(0.4).cgColor)
            UIColor.white.setFill()
            c.fillEllipse(in: CGRect(x: 7, y: 7, width: 46, height: 46))
            c.setShadow(offset: .zero, blur: 0, color: nil)
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 30, y: 13))
            p.addLine(to: CGPoint(x: 43, y: 43))
            p.addLine(to: CGPoint(x: 30, y: 36))
            p.addLine(to: CGPoint(x: 17, y: 43))
            p.close()
            UIColor(NTColor.accent).setFill()
            p.fill()
        }
    }()
}

/// The big instruction card at the top of a navigating map: what to do next and how far.
struct NavInstructionBanner: View {
    let symbol: String
    var distance: String?
    let title: String
    var subtitle: String?
    var tint: Color = NTColor.accent
    var actionTitle: LocalizedStringKey?
    var action: (() -> Void)?

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 58, height: 58)
                .background(tint, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                if let distance {
                    Text(distance).font(NTFont.heading(26, .extraBold)).monospacedDigit()
                        .contentTransition(.numericText())
                }
                Text(title).font(NTFont.body(16, .semibold)).lineLimit(2)
                if let subtitle {
                    Text(subtitle).font(NTFont.mono(10.5, .medium)).foregroundStyle(NTColor.milk(0.6)).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle).font(NTFont.body(14, .semibold)).foregroundStyle(NTColor.pine)
                        .padding(.horizontal, 14).frame(height: 40)
                        .background(Capsule().fill(NTColor.milk))
                }
                .buttonStyle(.plain)
            }
        }
        .foregroundStyle(NTColor.milk)
        .padding(12)
        .background(NTColor.pineDeep.opacity(0.94), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(NTColor.milk(0.14), lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
        .accessibilityElement(children: .combine)
    }
}
