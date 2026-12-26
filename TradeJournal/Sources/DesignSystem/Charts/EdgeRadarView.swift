import SwiftUI

private struct RadarPolygonShape: Shape {
    var values: [Double]
    var progress: CGFloat
    
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
    
    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard !values.isEmpty else { return path }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = max(24, min(rect.width / 2 - 56, rect.height / 2 - 32))
        let count = values.count
        
        for i in 0..<count {
            let angle = -Double.pi / 2.0 + Double(i) * (2.0 * Double.pi / Double(count))
            let normalizedVal = (max(0.0, min(100.0, values[i])) / 100.0) * Double(progress)
            let point = CGPoint(
                x: center.x + radius * CGFloat(normalizedVal * cos(angle)),
                y: center.y + radius * CGFloat(normalizedVal * sin(angle))
            )
            if i == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }
        path.closeSubpath()
        return path
    }
}

private struct RadarVertexNodesView: View, Animatable {
    var values: [Double]
    var progress: CGFloat
    let center: CGPoint
    let radius: CGFloat
    
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
    
    var body: some View {
        ZStack {
            ForEach(0..<values.count, id: \.self) { i in
                let angle = -Double.pi / 2.0 + Double(i) * (2.0 * Double.pi / Double(values.count))
                let normalizedVal = (max(0.0, min(100.0, values[i])) / 100.0) * Double(progress)
                let pt = CGPoint(
                    x: center.x + radius * CGFloat(normalizedVal * cos(angle)),
                    y: center.y + radius * CGFloat(normalizedVal * sin(angle))
                )
                
                ZStack {
                    Circle()
                        .fill(AppColors.brand.opacity(0.25))
                        .frame(width: 12, height: 12)
                    Circle()
                        .fill(AppColors.brand)
                        .frame(width: 6, height: 6)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 2, height: 2)
                }
                .position(pt)
            }
        }
    }
}

/// 6-Axis Edge Score Radar Chart ported from `components/charts/edge-radar.tsx`.
/// Built to Apple HIG standards:
/// - Initial-flat collapsed center to blooming spring expansion animation on load
/// - Concentric geometric guide polygons with quiet gridline styling
/// - Luminous brand-filled area with glowing stroke
/// - Precision vertex nodes featuring multi-layer glowing beads with 120fps hardware acceleration
/// - Floating typographic label capsules with monospaced score badges
public struct EdgeRadarView: View {
    private let components: EdgeScoreComponents
    private let height: CGFloat
    
    @State private var animProgress: CGFloat = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct RadarMetric {
        let label: String
        let value: Double
    }
    
    public init(components: EdgeScoreComponents, height: CGFloat = 220) {
        self.components = components
        self.height = height
    }
    
    private var metrics: [RadarMetric] {
        [
            RadarMetric(label: "Win %", value: components.winRate),
            RadarMetric(label: "Profit factor", value: components.profitFactor),
            RadarMetric(label: "Avg win/loss", value: components.avgWinLoss),
            RadarMetric(label: "Drawdown", value: components.drawdown),
            RadarMetric(label: "Recovery", value: components.recovery),
            RadarMetric(label: "Consistency", value: components.consistency)
        ]
    }
    
    private var rawValues: [Double] {
        metrics.map { $0.value }
    }
    
    public var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let actualHeight = geo.size.height
            let center = CGPoint(x: width / 2, y: actualHeight / 2)
            let radius = max(24, min(width / 2 - 56, actualHeight / 2 - 32))
            
            ZStack {
                // Background concentric grid rings (25%, 50%, 75%, 100%)
                ForEach([0.25, 0.50, 0.75, 1.0], id: \.self) { fraction in
                    polygonPath(center: center, radius: radius * fraction, sides: 6)
                        .stroke(AppColors.border.opacity(fraction == 1.0 ? 0.6 : 0.3), lineWidth: 0.8)
                }
                
                // Radial spoke lines from center to outer vertices
                Path { path in
                    for i in 0..<6 {
                        let angle = angleForIndex(i)
                        let endPoint = CGPoint(
                            x: center.x + radius * CGFloat(cos(angle)),
                            y: center.y + radius * CGFloat(sin(angle))
                        )
                        path.move(to: center)
                        path.addLine(to: endPoint)
                    }
                }
                .stroke(AppColors.border.opacity(0.35), style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
                
                // Data polygon fill: Blooming from center
                RadarPolygonShape(values: rawValues, progress: animProgress)
                    .fill(
                        RadialGradient(
                            colors: [
                                AppColors.brand.opacity(0.40),
                                AppColors.brand.opacity(0.18)
                            ],
                            center: .center,
                            startRadius: 0,
                            endRadius: radius
                        )
                    )
                
                // Data polygon stroke with luminous glow
                RadarPolygonShape(values: rawValues, progress: animProgress)
                    .stroke(AppColors.brand, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                    .shadow(color: AppColors.brand.opacity(0.35), radius: 4, x: 0, y: 1)
                
                // Vertex Nodes (Apple-style 3-layer glowing beads following the blooming polygon)
                RadarVertexNodesView(values: rawValues, progress: animProgress, center: center, radius: radius)
                
                // Axis Label Capsules
                ForEach(0..<metrics.count, id: \.self) { i in
                    let m = metrics[i]
                    let angle = angleForIndex(i)
                    let labelRadius = radius + 22
                    let pt = CGPoint(
                        x: center.x + labelRadius * CGFloat(cos(angle)),
                        y: center.y + labelRadius * CGFloat(sin(angle))
                    )
                    
                    HStack(spacing: 3) {
                        Text(m.label)
                            .font(AppTypography.captionMicro)
                            .foregroundColor(AppColors.secondaryText)
                        Text("\(Int(round(m.value)))")
                            .font(AppTypography.numberMicro)
                            .foregroundColor(AppColors.primaryText)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(AppColors.cardBackground.opacity(0.92))
                    .clipShape(Capsule())
                    .overlay(
                        Capsule()
                            .stroke(AppColors.border.opacity(0.5), lineWidth: 0.5)
                    )
                    .shadow(color: Color.black.opacity(0.06), radius: 2, x: 0, y: 1)
                    .position(pt)
                    .opacity(animProgress > 0.05 ? 1.0 : 0.0)
                }
            }
        }
        .frame(height: height)
        .onAppear {
            guard animProgress == 0.0 else { return }
            // Under Reduce Motion the chart is drawn in its final state, with no sweep.
            if reduceMotion {
                animProgress = 1.0
            } else {
                withAnimation(AppAnimations.chartEntrance) {
                    animProgress = 1.0
                }
            }
        }
    }
    
    // MARK: - Geometry Helpers
    
    private func angleForIndex(_ index: Int) -> Double {
        return -Double.pi / 2.0 + Double(index) * (2.0 * Double.pi / 6.0)
    }
    
    private func polygonPath(center: CGPoint, radius: CGFloat, sides: Int) -> Path {
        var path = Path()
        guard sides > 2 else { return path }
        
        for i in 0..<sides {
            let angle = -Double.pi / 2.0 + Double(i) * (2.0 * Double.pi / Double(sides))
            let point = CGPoint(
                x: center.x + radius * CGFloat(cos(angle)),
                y: center.y + radius * CGFloat(sin(angle))
            )
            if i == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }
        path.closeSubpath()
        return path
    }
}
