import SwiftUI
import SunPulseClient

/// Menu bar popover: current output, mini flow, 2×2 figures, open button.
struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let live = model.live
        let today = model.today
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("menu.producing")).font(.system(size: 10, weight: .semibold)).tracking(1.2).foregroundStyle(T.text2)
                    BigNumber(value: live?.pvKW.fixed(2) ?? "—", unit: "kW", size: 26, color: T.solar)
                }
                Spacer()
                StatusChip()
            }
            UpdateHint()
            EnergyFlowView(live: live, ratedKW: model.ratedKW, mini: true, animate: model.popoverVisible,
                           phase: model.dayPhase(), nightCaption: model.nightCaption())
                .frame(height: 120)
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    cell(L("menu.homeLoad"), live?.loadKW.map { $0.fixed(2) + " kW" }, T.home)
                    cell(NetDirection(live?.gridKW ?? 0) == .exporting ? L("menu.gridOut") : L("menu.gridIn"),
                         live?.gridKW.map { abs($0).fixed(2) + " kW" }, NetDirection(live?.gridKW ?? 0) == .exporting ? T.export : T.importC)
                }
                GridRow {
                    cell(L("menu.todaySolar"), today.map { $0.pvKWh.fixed(1) + " kWh" }, T.solar)
                    cell(L("kpi.netToday"), today.map { EnergyRatios.netGrid($0).signedFixed1 + " kWh" }, T.importC)
                }
            }
            HStack {
                Button(L("menu.open")) {
                    MainWindow.open = { openWindow(id: "main") }
                    MainWindow.show()
                }
                .nativeButton(prominent: true)
                .keyboardShortcut(.defaultAction)
                Spacer()
                Button(L("menu.quit")) { NSApp.terminate(nil) }.nativeButton()
            }
        }
        .padding(14)
        .frame(width: 300)
        .onAppear { model.popoverVisible = true }
        .onDisappear { model.popoverVisible = false }
        .background(AppBackground())
    }

    func cell(_ title: String, _ value: String?, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 10)).foregroundStyle(T.text2).lineLimit(1)
            Text(value ?? "—").font(T.number(14)).foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(T.track))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(T.stroke))
    }
}
