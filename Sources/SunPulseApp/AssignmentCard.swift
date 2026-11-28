import SwiftUI
import SunPulseClient
import SunPulseKit
import SunPulseStore

/// Panels page: suggested panel → array assignment from a clear day's power curves (sunpulsed
/// fits each panel to the arrays' clear-sky curves under the arrays' panel counts). Never applied
/// by itself — the user accepts all, adjusts per panel, or ignores it.
struct AssignmentCard: View {
    @Environment(AppModel.self) private var model
    @State private var adjusting = false
    @State private var overrides: [String: Int64] = [:]
    @State private var confirm = false
    @AppStorage("assignment.dismissedDay") private var dismissedDay = ""

    var body: some View {
        if let a = model.assignment, show(a) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(L("assign.title"), systemImage: "sun.and.horizon").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    if a.status == "ready", let day = a.day {
                        Text(String(format: L("assign.basis"), day, (a.clearness ?? 0).fixed(2)))
                            .font(.caption).foregroundStyle(T.text3)
                    }
                }
                switch a.status {
                case "ready": ready(a)
                case "noGeometry": clusters(a)
                case "notClear": note(L("assign.notClear"))
                default: note(L("assign.needsFullDay"))
                }
                if a.locationEstimated { note(L("assign.locationEstimated")) }
            }
            .card()
            .confirmationDialog(L("assign.confirm.title"), isPresented: $confirm) {
                Button(L("assign.confirm.apply")) { apply(a) }
                Button(L("assign.cancel"), role: .cancel) {}
            } message: {
                Text(String(format: L("assign.confirm.message"), a.panels.filter { $0.arrayID != nil }.count,
                            Set(a.panels.compactMap(\.arrayID)).count))
            }
        }
    }

    private func show(_ a: APIAssignment) -> Bool {
        if a.status == "ready" {
            if a.day == dismissedDay { return false }
            return !matchesCurrent(a)
        }
        if a.status == "noGeometry" { return !a.clusters.isEmpty && model.panelGroups.isEmpty }
        // Waiting states: only worth a line while panels are not assigned yet.
        let assigned = model.panelSummary.panels.contains { $0.groupID != nil }
        return !assigned && (a.status != "noData")
    }

    private func matchesCurrent(_ a: APIAssignment) -> Bool {
        let current = Dictionary(model.panelSummary.panels.map { ($0.inverter.serial, $0.groupID) }, uniquingKeysWith: { a, _ in a })
        return a.panels.allSatisfy { current[$0.serial] == .some($0.arrayID) }
    }

    private func note(_ s: String) -> some View {
        Text(s).font(.system(size: 12)).foregroundStyle(T.text2).fixedSize(horizontal: false, vertical: true)
    }

    private var labels: [String: String] {
        Dictionary(model.panelSummary.panels.map { ($0.inverter.serial, $0.label) }, uniquingKeysWith: { a, _ in a })
    }

    // MARK: Ready

    @ViewBuilder private func ready(_ a: APIAssignment) -> some View {
        let groups = model.panelGroups
        let byArray = Dictionary(grouping: a.panels.filter { $0.arrayID != nil }, by: { $0.arrayID! })
        VStack(alignment: .leading, spacing: 6) {
            ForEach(groups.filter { byArray[$0.id] != nil || $0.expectedCount != nil }) { g in
                let members = (byArray[g.id] ?? []).sorted { (labels[$0.serial] ?? "") < (labels[$1.serial] ?? "") }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(groupTitle(g)).font(.system(size: 12, weight: .medium)).frame(width: 170, alignment: .leading)
                    Text("\(members.count)" + (g.expectedCount.map { " / \($0)" } ?? ""))
                        .font(T.mono(11)).foregroundStyle(T.text3).frame(width: 44, alignment: .leading)
                    FlowText(items: members.map { (labels[$0.serial] ?? String($0.serial.suffix(4)), $0.confidence) })
                }
            }
            ForEach(sameWayNotes(groups), id: \.self) { note($0) }
            ForEach(a.arrays.filter { $0.costAlternate != nil }, id: \.id) { fit in
                if let g = groups.first(where: { $0.id == fit.id }) {
                    let dir = Orientation.title(PanelGroup.compass(fit.azimuth))
                    note(String(format: L("assign.alternate"), g.name, dir))
                }
            }
            HStack(spacing: 10) {
                Text(L("assign.legend")).font(.caption).foregroundStyle(T.text3)
                Spacer()
                Button(L("assign.ignore")) { dismissedDay = a.day ?? "" }.buttonStyle(.borderless)
                Button(adjusting ? L("assign.adjust.done") : L("assign.adjust")) {
                    if !adjusting { overrides = [:] }
                    adjusting.toggle()
                }
                Button(L("assign.acceptAll")) { confirm = true }.nativeButton(prominent: true)
            }
            if adjusting { adjustList(a) }
        }
    }

    /// Arrays facing the same way cannot be told apart from power curves.
    private func sameWayNotes(_ groups: [PanelGroup]) -> [String] {
        let byAz = Dictionary(grouping: groups.filter { $0.azimuth != nil }, by: { Int($0.azimuth!.rounded()) })
        return byAz.values.filter { $0.count > 1 }.map { gs in
            String(format: L("assign.sameWay"), gs.map(\.name).joined(separator: " / "))
        }.sorted()
    }

    private func adjustList(_ a: APIAssignment) -> some View {
        let rows = a.panels.sorted { (labels[$0.serial] ?? "") < (labels[$1.serial] ?? "") }
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10)], alignment: .leading, spacing: 6) {
            ForEach(rows, id: \.serial) { p in
                HStack(spacing: 6) {
                    ConfidenceDot(level: p.confidence)
                    Text(labels[p.serial] ?? String(p.serial.suffix(4))).font(T.mono(11, .semibold)).frame(width: 30, alignment: .leading)
                    Picker("", selection: Binding(get: { overrides[p.serial] ?? p.arrayID ?? -1 },
                                                  set: { overrides[p.serial] = $0 })) {
                        Text(L("panels.group.unassigned")).tag(Int64(-1))
                        ForEach(model.panelGroups) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden().controlSize(.small).borderlessMenu().frame(width: 150)
                }
            }
        }
        .padding(.top, 4)
    }

    private func apply(_ a: APIAssignment) {
        var byGroup: [Int64?: [String]] = [:]
        for p in a.panels {
            let g = overrides[p.serial] ?? p.arrayID ?? -1
            byGroup[g < 0 ? nil : g, default: []].append(p.serial)
        }
        for (g, serials) in byGroup { model.site.assign(serials, to: g) }
        adjusting = false
        Task { await model.refreshAll(); await model.refreshAssignment() }
    }

    // MARK: Clusters (no array geometry)

    @ViewBuilder private func clusters(_ a: APIAssignment) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(a.clusters, id: \.cluster) { c in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(clusterTitle(c.cluster)).font(.system(size: 12, weight: .medium)).frame(width: 170, alignment: .leading)
                    Text("\(c.serials.count)").font(T.mono(11)).foregroundStyle(T.text3).frame(width: 44, alignment: .leading)
                    FlowText(items: c.serials.map { (labels[$0] ?? String($0.suffix(4)), c.confidence) })
                }
            }
            HStack {
                Text(L("assign.clusters.note")).font(.caption).foregroundStyle(T.text3)
                Spacer()
                Button(L("assign.clusters.create")) {
                    for c in a.clusters {
                        model.site.addGroup(name: clusterTitle(c.cluster), orientation: nil)
                        model.reloadSite(force: true)
                        if let g = model.site.groups.last { model.site.assign(c.serials, to: g.id) }
                    }
                    Task { await model.refreshAll() }
                }
            }
        }
    }

    private func clusterTitle(_ c: String) -> String {
        switch c {
        case "morning": L("orient.cluster.morning")
        case "afternoon": L("orient.cluster.afternoon")
        default: L("orient.cluster.noon")
        }
    }
}

struct ConfidenceDot: View {
    var level: String
    var body: some View {
        Circle().fill(level == "high" ? T.export : level == "medium" ? T.solar : T.alert)
            .frame(width: 6, height: 6)
            .help(level == "high" ? L("assign.conf.high") : level == "medium" ? L("assign.conf.medium") : L("assign.conf.low"))
    }
}

/// Panel labels with a confidence dot, wrapping.
private struct FlowText: View {
    var items: [(String, String)]
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 6)], alignment: .leading, spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                HStack(spacing: 3) { ConfidenceDot(level: it.1); Text(it.0).font(T.mono(11)) }
            }
        }
    }
}
