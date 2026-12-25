import SunPulseClient
import SwiftUI

/// Hosts a chart that stays on screen for days.
///
/// Swift Charts registers weak references on every update of a chart and never removes them
/// (macOS 27.2): some 50 bytes each, dozens per update. A chart updated with every refresh grew the
/// app by about 13 MB a day, also with its window closed. So the chart is updated only when `data`
/// changes, and is built anew after `ChartUpdates.limit` updates, which frees what has piled up.
///
/// `data` must hold everything `content` draws from. Use with `.equatable()`.
struct SteadyChart<Data: Equatable & Sendable, Content: View>: View, Equatable {
    let data: Data
    /// The pointer is reading values: a new chart now would end the selection.
    var hold = false
    @ViewBuilder var content: (Data) -> Content
    @State private var updates = ChartUpdates()

    nonisolated static func == (a: Self, b: Self) -> Bool { a.data == b.data }

    var body: some View { content(data).id(updates.next(hold: hold)) }
}
