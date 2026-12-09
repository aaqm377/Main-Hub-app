import Foundation

/// Zero-based source coordinates. A span may pass through a circular origin.
struct GenBankRegion: Equatable {
    let start: Int
    let count: Int
}

enum GenBankSelectionEdge: CaseIterable {
    case start, end

    var label: String { self == .start ? "Selection start" : "Selection end" }

    func displayIndex(in region: GenBankRegion, coordinates: GenBankCoordinates) -> Int {
        coordinates.displayIndex(region.start + (self == .start ? 0 : region.count - 1))
    }
}

struct GenBankSelectionResize {
    let edge: GenBankSelectionEdge
    let initial: GenBankRegion
    let coordinates: GenBankCoordinates
    let circular: Bool

    func region(movingTo displayed: Int) -> GenBankRegion {
        let start = GenBankSelectionEdge.start.displayIndex(in: initial, coordinates: coordinates)
        let end = GenBankSelectionEdge.end.displayIndex(in: initial, coordinates: coordinates)
        let first = edge == .start ? (circular ? displayed : min(displayed, end)) : start
        let last = edge == .end ? (circular ? displayed : max(displayed, start)) : end
        return coordinates.region(from: first + 1, through: last + 1, circular: circular) ?? initial
    }
}

enum GenBankAnnotationDirection: Int, CaseIterable, Encodable {
    case forward = 1, reverse = -1, none = 0

    var title: String {
        switch self {
        case .forward: return "5′ → 3′"
        case .reverse: return "3′ → 5′"
        case .none: return "No direction"
        }
    }
}

struct GenBankCoordinates: Equatable {
    let length: Int
    let origin: Int

    func sourceIndex(_ displayed: Int) -> Int { wrap(displayed + origin) }
    func displayIndex(_ source: Int) -> Int { wrap(source - origin) }

    func region(from first: Int, through last: Int, circular: Bool) -> GenBankRegion? {
        guard first > 0, first <= length, last > 0, last <= length, first <= last || circular else {
            return nil
        }
        let count = last >= first ? last - first + 1 : length - first + last + 1
        return GenBankRegion(start: sourceIndex(first - 1), count: count)
    }

    func enclosingRegion(for segments: [Range<Int>], circular: Bool) -> GenBankRegion? {
        let ordered = segments.filter { !$0.isEmpty && $0.lowerBound >= 0 && $0.upperBound <= length }
            .sorted { $0.lowerBound < $1.lowerBound }
        guard let first = ordered.first else { return nil }
        let end = ordered.map(\.upperBound).max() ?? first.upperBound
        guard circular else { return .init(start: first.lowerBound, count: end - first.lowerBound) }

        // Excluding the largest gap yields the shortest arc containing every segment.
        var gap = length - end + first.lowerBound
        var start = first.lowerBound
        var coveredEnd = first.upperBound
        for segment in ordered.dropFirst() {
            let uncovered = segment.lowerBound - coveredEnd
            if uncovered > gap {
                gap = uncovered
                start = segment.lowerBound
            }
            coveredEnd = max(coveredEnd, segment.upperBound)
        }
        return .init(start: start, count: length - gap)
    }

    func inverted(_ selection: GenBankRegion) -> GenBankRegion? {
        guard selection.count > 0, selection.count < length else { return nil }
        return GenBankRegion(start: wrap(selection.start + selection.count), count: length - selection.count)
    }

    func displaySpans(_ region: GenBankRegion) -> [Range<Int>] {
        let start = displayIndex(region.start)
        let end = start + region.count
        if end <= length { return [start..<end] }
        return [start..<length, 0..<(end - length)]
    }

    func displayedBounds(_ region: GenBankRegion) -> (first: Int, last: Int) {
        (displayIndex(region.start) + 1, displayIndex(region.start + region.count - 1) + 1)
    }

    func alignedPrimerOverhang(_ overhang: String, beside span: Range<Int>,
                               reverse: Bool, circular: Bool) -> [Int: UInt8] {
        let available = circular ? length - span.count : reverse ? length - span.upperBound : span.lowerBound
        // When clipped at a linear end, retain the bases nearest the annealing site.
        let bases = overhang.utf8.suffix(max(0, available))
        let start = reverse ? span.upperBound : span.lowerBound - bases.count
        let ordered = reverse ? Array(bases.reversed()) : Array(bases)
        return Dictionary(uniqueKeysWithValues: ordered.enumerated().map { offset, base in
            (displayIndex(start + offset), base)
        })
    }

    func contains(_ source: Int, in region: GenBankRegion) -> Bool {
        wrap(source - region.start) < region.count
    }

    func wrap(_ index: Int) -> Int {
        guard length > 0 else { return 0 }
        let remainder = index % length
        return remainder < 0 ? remainder + length : remainder
    }
}

struct GenBankCutSpan {
    struct Portion {
        let forward: Int?
        let reverse: Int?
        let bridge: ClosedRange<Int>?
    }

    let forward: Int
    let reverse: Int

    func portion(in bases: Range<Int>) -> Portion? {
        func containsEnd(_ cut: Int, other: Int) -> Bool {
            if cut == bases.upperBound { return other < cut }
            if cut == bases.lowerBound { return other >= cut }
            return bases.contains(cut)
        }
        let top = containsEnd(forward, other: reverse) ? forward : nil
        let bottom = containsEnd(reverse, other: forward) ? reverse : nil
        let low = max(bases.lowerBound, min(forward, reverse))
        let high = min(bases.upperBound, max(forward, reverse))
        let bridge = low < high ? low...high : nil
        guard top != nil || bottom != nil || bridge != nil else { return nil }
        return Portion(forward: top, reverse: bottom, bridge: bridge)
    }

    init(forward: Int, stagger: Int) {
        self.forward = forward
        reverse = forward + stagger
    }
}

struct GenBankSequenceData {
    struct Composition {
        let called: Int
        let gcFraction: Double?
    }

    struct Translation {
        let aminoAcids: String
        let trailingBases: Int
    }

    enum Strand: String, CaseIterable {
        case forward = "Forward", reverse = "Reverse complement"
    }

    let bases: [UInt8]

    init(_ value: String) { bases = Array(value.uppercased().utf8) }

    func slice(_ region: GenBankRegion) -> [UInt8] {
        guard !bases.isEmpty, bases.indices.contains(region.start),
              region.count > 0, region.count <= bases.count else { return [] }
        let end = region.start + region.count
        let first = Array(bases[region.start..<min(end, bases.count)])
        return end <= bases.count ? first : first + bases.prefix(end - bases.count)
    }

    static func composition(_ sequence: [UInt8]) -> Composition {
        var called = 0
        var gc = 0
        for base in sequence {
            switch base {
            case 67, 71: gc += 1; called += 1
            case 65, 84, 85: called += 1
            default: break
            }
        }
        return Composition(called: called, gcFraction: called == 0 ? nil : Double(gc) / Double(called))
    }

    static func complement(_ base: UInt8) -> UInt8 {
        complements[base] ?? 78
    }

    static func reverseComplement(_ sequence: [UInt8]) -> [UInt8] {
        sequence.reversed().map(complement)
    }

    static func translate(_ sequence: [UInt8], strand: Strand, frame: Int) -> Translation {
        let oriented = strand == .forward ? sequence : reverseComplement(sequence)
        let start = min(max(frame, 0), oriented.count)
        let complete = (oriented.count - start) / 3
        let aminoAcids = (0..<complete).map { codon -> UInt8 in
            let index = start + codon * 3
            guard let a = codonBases[oriented[index]], let b = codonBases[oriented[index + 1]],
                  let c = codonBases[oriented[index + 2]] else { return 88 }
            return standardCode[a * 16 + b * 4 + c]
        }
        return Translation(aminoAcids: String(decoding: aminoAcids, as: UTF8.self),
                           trailingBases: (oriented.count - start) % 3)
    }

    static func groupedTranslation(_ aminoAcids: String) -> String {
        aminoAcids.enumerated().map { index, letter in
            index > 0 && index.isMultiple(of: 10) ? " " + String(letter) : String(letter)
        }.joined()
    }

    private static let complements = Dictionary(uniqueKeysWithValues:
        zip("ACGTURYSWKMBDHVN".utf8, "TGCAAYRSWMKVHDBN".utf8))
    private static let codonBases: [UInt8: Int] = [84: 0, 85: 0, 67: 1, 65: 2, 71: 3]
    private static let standardCode = Array("FFLLSSSSYY**CC*WLLLLPPPPHHQQRRRRIIIMTTTTNNKKSSRRVVVVAAAADDEEGGGG".utf8)
}
