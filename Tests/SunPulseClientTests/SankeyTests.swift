import XCTest
@testable import SunPulseClient

final class SankeyTests: XCTestCase {
    // Today's energy: two arrays → solar; solar → home / export; grid → home.
    func sample() -> Sankey.Result {
        Sankey.layout(nodes: [.init("A", column: 0), .init("B", column: 0),
                              .init("pv", column: 1), .init("grid", column: 1),
                              .init("home", column: 2), .init("export", column: 2)],
                      links: [.init("A", "pv", 6), .init("B", "pv", 4),
                              .init("pv", "home", 3), .init("pv", "export", 7), .init("grid", "home", 2)],
                      width: 300, height: 130, nodeWidth: 10, gap: 10)
    }

    func testOneScaleFromTheFullestColumn() {
        let r = sample()
        // Column 1 holds 10 + 2 = 12 with one gap: (130 − 10) / 12 = 10 points per kWh.
        XCTAssertEqual(r.scale, 10, accuracy: 1e-9)
        XCTAssertEqual(r.node("pv")?.height ?? 0, 100, accuracy: 1e-9)
        XCTAssertEqual(r.node("grid")?.height ?? 0, 20, accuracy: 1e-9)
        XCTAssertEqual(r.node("home")?.height ?? 0, 50, accuracy: 1e-9) // 3 + 2 in
        XCTAssertEqual(r.node("pv")?.x ?? 0, 145, accuracy: 1e-9)
        XCTAssertEqual(r.node("export")?.x ?? 0, 290, accuracy: 1e-9)
        // Column 0 (100 + one gap) is centred in 130.
        XCTAssertEqual(r.node("A")?.y ?? 0, 10, accuracy: 1e-9)
    }

    func testRibbonsStackWithoutCrossingAtNodes() {
        let r = sample()
        let toHome = r.links.filter { $0.to == "home" }.sorted { $0.y1 < $1.y1 }
        XCTAssertEqual(toHome.map(\.from), ["pv", "grid"]) // solar arrives above the grid
        XCTAssertEqual(toHome[1].y1 - toHome[0].y1, 30, accuracy: 1e-9)
        let fromPV = r.links.filter { $0.from == "pv" }.sorted { $0.y0 < $1.y0 }
        XCTAssertEqual(fromPV.map(\.to), ["home", "export"])
        XCTAssertEqual(fromPV[0].y0, r.node("pv")!.y, accuracy: 1e-9)
        XCTAssertEqual(fromPV.reduce(0) { $0 + $1.width }, r.node("pv")!.height, accuracy: 1e-9)
    }

    func testEmptyAndZeroFlowsAreDropped() {
        let r = Sankey.layout(nodes: [.init("a", column: 0), .init("b", column: 1), .init("c", column: 1)],
                              links: [.init("a", "b", 1), .init("a", "c", 0), .init("a", "zz", 5)],
                              width: 100, height: 50)
        XCTAssertEqual(r.nodes.map(\.id), ["a", "b"])
        XCTAssertEqual(r.links.count, 1)
        XCTAssertTrue(Sankey.layout(nodes: [], links: [], width: 1, height: 1).nodes.isEmpty)
    }

    func testApportion() {
        let a = Sankey.apportion(20, [("x", 3), ("y", 1), ("z", -1)])
        XCTAssertEqual(a.map(\.1), [15, 5, 0])
        XCTAssertTrue(Sankey.apportion(20, [("x", 0)]).isEmpty)
    }
}
