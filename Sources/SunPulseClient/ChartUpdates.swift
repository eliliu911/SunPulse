/// Counts the updates of a chart that stays on screen; the number returned changes when it is time
/// to build a new one (see `SteadyChart` in the app).
public final class ChartUpdates {
    public static let limit = 60
    private var count = 0, generation = 0

    public init() {}

    /// To be called once per update. `hold`: not now (the pointer is reading values).
    public func next(hold: Bool) -> Int {
        count += 1
        if count > Self.limit, !hold { count = 1; generation += 1 }
        return generation
    }
}
