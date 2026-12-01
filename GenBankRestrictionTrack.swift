import SwiftUI

struct GenBankRestrictionMark {
    struct Visible {
        let name: String
        let tint: Color
        let description: String
        let portion: GenBankCutSpan.Portion
    }

    let name: String
    let tint: Color
    let description: String
    let span: GenBankCutSpan

    static func marks(for enzymes: [GenBankRestrictionEnzyme], coordinates: GenBankCoordinates,
                      circular: Bool) -> [Self] {
        let palette: [Color] = [.orange, .cyan, .pink, .mint, .yellow, .purple]
        let shifts = circular ? [-coordinates.length, 0, coordinates.length] : [0]
        func boundary(_ index: Int) -> String {
            let left = index == 0 ? coordinates.length : index
            return "between bases \(left) and \(index + 1)"
        }
        return enzymes.enumerated().flatMap { index, enzyme in
            let tint = palette[index % palette.count]
            return enzyme.sites.flatMap { site in
                site.cuts.flatMap { cut in
                    let forward = coordinates.displayIndex(cut.forward)
                    let reverse = coordinates.displayIndex(cut.reverse)
                    let end = cut.stagger == 0 ? "blunt cut" : "\(abs(cut.stagger))-base \(cut.stagger > 0 ? "5′" : "3′") overhang"
                    let description = "\(enzyme.name), \(end). Forward cut \(boundary(forward)). Reverse cut \(boundary(reverse))."
                    return shifts.map { shift in
                        Self(name: enzyme.name, tint: tint, description: description,
                             span: .init(forward: forward + shift, stagger: cut.stagger))
                    }
                }
            }
        }
    }

    func visible(in row: Range<Int>) -> Visible? {
        span.portion(in: row).map { Visible(name: name, tint: tint, description: description, portion: $0) }
    }
}

struct GenBankRestrictionTrack {
    let marks: [GenBankRestrictionMark.Visible]
    let width: CGFloat
    let x: (Int) -> CGFloat

    var labels: some View {
        let items = positionedLabels()
        return ZStack(alignment: .topLeading) {
            ForEach(items.indices, id: \.self) { index in
                let item = items[index]
                Text(item.mark.name)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.black).lineLimit(1)
                    .frame(width: item.width, height: 14)
                    .background(item.mark.tint, in: .rect(cornerRadius: 3))
                    .offset(x: item.left, y: CGFloat(item.lane) * 16)
                    .help(item.mark.description)
                    .accessibilityLabel(item.mark.description)
            }
        }.frame(width: width, height: CGFloat((items.map(\.lane).max() ?? -1) + 1) * 16,
                alignment: .topLeading)
    }

    var strokes: some View {
        Canvas { context, area in
            let middle = area.height / 2
            for mark in marks {
                let part = mark.portion
                var path = Path()
                if let forward = part.forward {
                    path.move(to: CGPoint(x: x(forward), y: 0))
                    path.addLine(to: CGPoint(x: x(forward), y: middle))
                }
                if let bridge = part.bridge {
                    path.move(to: CGPoint(x: x(bridge.lowerBound), y: middle))
                    path.addLine(to: CGPoint(x: x(bridge.upperBound), y: middle))
                }
                if let reverse = part.reverse {
                    path.move(to: CGPoint(x: x(reverse), y: middle))
                    path.addLine(to: CGPoint(x: x(reverse), y: area.height))
                }
                context.stroke(path, with: .color(mark.tint), style: StrokeStyle(lineWidth: 1.6, lineCap: .square))
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }

    private struct Label {
        let mark: GenBankRestrictionMark.Visible
        let left: CGFloat
        let width: CGFloat
        let lane: Int
    }

    private func positionedLabels() -> [Label] {
        var laneEnds: [CGFloat] = []
        let candidates = marks.compactMap { mark -> (CGFloat, CGFloat, GenBankRestrictionMark.Visible)? in
            let part = mark.portion
            guard let cut = part.forward ?? part.reverse ?? part.bridge?.lowerBound else { return nil }
            let labelWidth = min(width, CGFloat(mark.name.count) * 6.5 + 10)
            let left = min(max(0, x(cut) - labelWidth / 2), width - labelWidth)
            return (left, labelWidth, mark)
        }
        return candidates.sorted { $0.0 < $1.0 }.map { left, labelWidth, mark in
            let lane = laneEnds.firstIndex { $0 + 3 <= left } ?? laneEnds.count
            if lane == laneEnds.count { laneEnds.append(left + labelWidth) }
            else { laneEnds[lane] = left + labelWidth }
            return Label(mark: mark, left: left, width: labelWidth, lane: lane)
        }
    }
}
