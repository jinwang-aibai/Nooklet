import Foundation

package struct IslandMetricSlots: Codable, Equatable, Sendable {
    package enum Side: CaseIterable, Hashable, Sendable { case left, right }

    package static let available: [StatusMetric] = [.cpu, .memory, .disk, .battery, .thermal]
    private var left: StatusMetric?
    private var right: StatusMetric?

    package init(left: StatusMetric? = .cpu, right: StatusMetric? = .memory) {
        let validLeft = left.flatMap { Self.available.contains($0) ? $0 : nil }
        self.left = validLeft
        self.right = right.flatMap { Self.available.contains($0) && $0 != validLeft ? $0 : nil }
    }

    package subscript(side: Side) -> StatusMetric? {
        get { side == .left ? left : right }
        set {
            let metric = newValue.flatMap { Self.available.contains($0) ? $0 : nil }
            if side == .left {
                if let metric, right == metric { right = left }
                left = metric
            } else {
                if let metric, left == metric { left = right }
                right = metric
            }
        }
    }

    package var selected: Set<StatusMetric> { Set([left, right].compactMap { $0 }) }

    private enum CodingKeys: String, CodingKey { case left, right }

    package init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(left: try values.decodeIfPresent(StatusMetric.self, forKey: .left),
                  right: try values.decodeIfPresent(StatusMetric.self, forKey: .right))
    }
}
