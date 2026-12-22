/// How much of several deliveries together has moved, from 0 to 1. Their sizes come from other Macs and can be
/// anything, so they are not added up as whole numbers, which could overflow.
public func portion(of parts: [(moved: Int64, total: Int64)]) -> Double {
    let total = parts.reduce(0.0) { $0 + Double($1.total) }
    guard total > 0 else { return 1 }
    return min(max(parts.reduce(0.0) { $0 + Double($1.moved) } / total, 0), 1)
}
