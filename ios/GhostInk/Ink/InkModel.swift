import Foundation
import CoreGraphics

/// A single sampled point of handwriting.
///
/// Ghost Ink keeps its own ink representation (instead of passing `PKStroke`s around)
/// so handwriting styles can be stored compactly, analysed, transformed and unit tested
/// without PencilKit. `PencilKitBridge.swift` converts in both directions.
struct InkPoint: Hashable, Sendable {
    var x: Double
    var y: Double
    /// Seconds since the start of the stroke.
    var t: Double
    /// Pencil force. 1 is a normal touch.
    var force: Double
    /// Rendered ink width, in the same units as `x` / `y`.
    var width: Double
    var azimuth: Double
    var altitude: Double

    init(x: Double, y: Double, t: Double = 0, force: Double = 1, width: Double = 2,
         azimuth: Double = 0, altitude: Double = .pi / 2) {
        self.x = x; self.y = y; self.t = t; self.force = force; self.width = width
        self.azimuth = azimuth; self.altitude = altitude
    }

    var location: CGPoint { CGPoint(x: x, y: y) }
}

/// A continuous pen-down stroke.
struct InkStroke: Hashable, Sendable {
    var points: [InkPoint]
    /// Seconds from the start of the containing glyph, sample or synthesis. Used to replay writing.
    var startTime: Double

    init(points: [InkPoint], startTime: Double = 0) {
        self.points = points
        self.startTime = startTime
    }

    var isEmpty: Bool { points.isEmpty }
    var duration: Double { points.last?.t ?? 0 }
    var endTime: Double { startTime + duration }

    var bounds: CGRect {
        guard let first = points.first else { return .null }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    var length: Double {
        guard points.count > 1 else { return 0 }
        var total = 0.0
        for i in 1..<points.count {
            total += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
        }
        return total
    }

    var medianWidth: Double {
        guard !points.isEmpty else { return 0 }
        let sorted = points.map(\.width).sorted()
        return sorted[sorted.count / 2]
    }

    /// Applies an affine transform to positions and scales widths by `widthScale`.
    func transformed(_ transform: CGAffineTransform, widthScale: Double = 1) -> InkStroke {
        var copy = self
        copy.points = points.map { p in
            let q = CGPoint(x: p.x, y: p.y).applying(transform)
            var n = p
            n.x = q.x; n.y = q.y; n.width = p.width * widthScale
            return n
        }
        return copy
    }

    func offsetBy(dx: Double, dy: Double) -> InkStroke {
        var copy = self
        for i in copy.points.indices {
            copy.points[i].x += dx
            copy.points[i].y += dy
        }
        return copy
    }

    /// Returns a stroke whose consecutive points are at most `spacing` apart, interpolating every attribute.
    func densified(maxSpacing spacing: Double) -> InkStroke {
        guard points.count > 1, spacing > 0 else { return self }
        var out: [InkPoint] = [points[0]]
        out.reserveCapacity(points.count * 2)
        for i in 1..<points.count {
            let a = points[i - 1], b = points[i]
            let d = hypot(b.x - a.x, b.y - a.y)
            let steps = Int(ceil(d / spacing))
            if steps > 1 {
                for s in 1..<steps {
                    out.append(InkPoint.lerp(a, b, Double(s) / Double(steps)))
                }
            }
            out.append(b)
        }
        var copy = self
        copy.points = out
        return copy
    }

    /// Prefix of the stroke written by time `time` (seconds since stroke start). Used for write-on animation.
    func prefix(throughTime time: Double) -> InkStroke? {
        guard let first = points.first else { return nil }
        if time < 0 { return nil }
        if time >= duration { return self }
        var out: [InkPoint] = [first]
        for i in 1..<points.count {
            let p = points[i]
            if p.t <= time {
                out.append(p)
            } else {
                let prev = points[i - 1]
                let span = max(p.t - prev.t, 1e-6)
                out.append(InkPoint.lerp(prev, p, (time - prev.t) / span))
                break
            }
        }
        var copy = self
        copy.points = out
        return copy
    }
}

extension InkPoint {
    static func lerp(_ a: InkPoint, _ b: InkPoint, _ f: Double) -> InkPoint {
        InkPoint(x: a.x + (b.x - a.x) * f,
                 y: a.y + (b.y - a.y) * f,
                 t: a.t + (b.t - a.t) * f,
                 force: a.force + (b.force - a.force) * f,
                 width: a.width + (b.width - a.width) * f,
                 azimuth: a.azimuth + (b.azimuth - a.azimuth) * f,
                 altitude: a.altitude + (b.altitude - a.altitude) * f)
    }
}

extension Array where Element == InkStroke {
    var bounds: CGRect {
        reduce(CGRect.null) { $0.union($1.bounds) }
    }

    var duration: Double { map(\.endTime).max() ?? 0 }

    func offsetBy(dx: Double, dy: Double) -> [InkStroke] {
        map { $0.offsetBy(dx: dx, dy: dy) }
    }
}

// MARK: - Compact storage

/// Points are stored as packed little-endian Float32 values (7 per point) so a full
/// handwriting style stays small enough to sync and encrypt quickly.
extension InkStroke: Codable {
    private enum CodingKeys: String, CodingKey { case d, s }
    private static let fieldsPerPoint = 7

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        var floats: [Float] = []
        floats.reserveCapacity(points.count * Self.fieldsPerPoint)
        for p in points {
            floats.append(Float(p.x)); floats.append(Float(p.y)); floats.append(Float(p.t))
            floats.append(Float(p.force)); floats.append(Float(p.width))
            floats.append(Float(p.azimuth)); floats.append(Float(p.altitude))
        }
        let data = floats.withUnsafeBufferPointer { buffer -> Data in
            var copy = Data(capacity: buffer.count * 4)
            for value in buffer {
                var le = value.bitPattern.littleEndian
                withUnsafeBytes(of: &le) { copy.append(contentsOf: $0) }
            }
            return copy
        }
        try container.encode(data, forKey: .d)
        try container.encode(startTime, forKey: .s)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let data = try container.decode(Data.self, forKey: .d)
        let start = try container.decodeIfPresent(Double.self, forKey: .s) ?? 0
        let count = data.count / 4
        var floats = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { raw in
            for i in 0..<count {
                let bits = raw.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
                floats[i] = Float(bitPattern: UInt32(littleEndian: bits))
            }
        }
        var pts: [InkPoint] = []
        pts.reserveCapacity(count / Self.fieldsPerPoint)
        var i = 0
        while i + Self.fieldsPerPoint <= floats.count {
            pts.append(InkPoint(x: Double(floats[i]), y: Double(floats[i + 1]), t: Double(floats[i + 2]),
                                force: Double(floats[i + 3]), width: Double(floats[i + 4]),
                                azimuth: Double(floats[i + 5]), altitude: Double(floats[i + 6])))
            i += Self.fieldsPerPoint
        }
        self.init(points: pts, startTime: start)
    }
}

// MARK: - Deterministic randomness

/// Small seedable generator so the same text + seed always produces the same handwriting
/// (important for previews, tests and for re-rendering a ghost without it "shimmering").
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }

    /// Approximately normal (Irwin–Hall), mean 0, standard deviation `sd`.
    mutating func gaussian(_ sd: Double) -> Double {
        var sum = 0.0
        for _ in 0..<6 { sum += unit() }
        return (sum - 3) * sd * 1.4142
    }

    mutating func range(_ r: ClosedRange<Double>) -> Double { r.lowerBound + unit() * (r.upperBound - r.lowerBound) }
}

extension String {
    /// Stable 64-bit hash (FNV-1a) so seeds survive app launches, unlike `hashValue`.
    var stableHash: UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01b3
        }
        return hash
    }
}
