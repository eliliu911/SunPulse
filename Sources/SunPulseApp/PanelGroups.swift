import SwiftUI
import SunPulseClient
import SunPulseKit
import SunPulseStore

/// Settings › Panel groups: any number of named groups (optional orientation). No groups = one
/// implicit "all panels" group. Panels are assigned on the Panels page (inspector) or here in bulk.
struct PanelGroupsSection: View {
    @Environment(AppModel.self) private var model
    @State private var newName = ""

    var body: some View {
        Section(L("settings.groups")) {
            if model.panelGroups.isEmpty {
                Text(L("settings.groups.none")).font(.caption).foregroundStyle(T.text3)
            }
            ForEach(model.panelGroups) { g in GroupRow(group: g) }
            HStack {
                TextField(L("settings.groups.newName"), text: $newName).labelsHidden()
                    .textFieldStyle(.sunPulse)
                Button(L("settings.groups.add")) {
                    let n = newName.trimmingCharacters(in: .whitespaces)
                    guard !n.isEmpty else { return }
                    model.site.addGroup(name: n, orientation: nil); newName = ""; model.reloadSite(force: true)
                }
                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text(L("settings.groups.note")).font(.caption).foregroundStyle(T.text3)
        }
    }
}

private struct GroupRow: View {
    @Environment(AppModel.self) private var model
    var group: PanelGroup
    @State private var name = ""

    var body: some View {
        let count = model.panelSummary.panels.filter { $0.groupID == group.id }.count
        HStack {
            TextField("", text: $name).labelsHidden().textFieldStyle(.sunPulse)
                .onSubmit(commit)
                .frame(minWidth: 120)
            Picker("", selection: Binding(get: { group.orientation ?? "" }, set: { v in
                var g = group; g.orientation = v.isEmpty ? nil : v; model.site.updateGroup(g); model.reloadSite(force: true)
            })) {
                Text(L("orientation.none")).tag("")
                ForEach(Orientation.all, id: \.self) { Text(Orientation.title($0)).tag($0) }
            }
            .labelsHidden().borderlessMenu().frame(width: 110)
            Text(String(format: L("settings.groups.count"), count)).font(T.mono(11)).foregroundStyle(T.text3).frame(width: 60)
            Button(role: .destructive) {
                model.site.deleteGroup(group.id); model.reloadSite(force: true)
            } label: { Image(systemName: "trash") }
            .buttonStyle(.borderless).help(L("settings.groups.delete"))
        }
        .onAppear { name = group.name; syncGeometry() }
        .onChange(of: group.name) { _, v in name = v }
        .onChange(of: group) { _, _ in syncGeometry() }
        HStack(spacing: 8) {
            Text(L("settings.groups.geometry")).font(.caption).foregroundStyle(T.text3)
            geometryField(L("settings.groups.azimuth"), $azimuth, width: 50)
            geometryField(L("settings.groups.tilt"), $tilt, width: 40)
            geometryField(L("settings.groups.expected"), $expected, width: 40)
            Spacer()
        }
        .padding(.leading, 4)
    }

    @State private var azimuth = ""
    @State private var tilt = ""
    @State private var expected = ""

    private func syncGeometry() {
        azimuth = group.azimuth.map { SiteSettings.text($0) } ?? ""
        tilt = group.tilt.map { SiteSettings.text($0) } ?? ""
        expected = group.expectedCount.map(String.init) ?? ""
    }

    private func geometryField(_ title: String, _ text: Binding<String>, width: CGFloat) -> some View {
        HStack(spacing: 3) {
            Text(title).font(.caption).foregroundStyle(T.text3)
            TextField("", text: text).labelsHidden().textFieldStyle(.sunPulse).frame(width: width).controlSize(.small)
                .onSubmit(commitGeometry)
        }
    }

    /// Azimuth 0–360 (north = 0, clockwise), tilt 0–90, expected panel count; empty = unknown.
    private func commitGeometry() {
        func num(_ s: String, _ range: ClosedRange<Double>) -> Double? {
            Double(s.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)).flatMap { range.contains($0) ? $0 : nil }
        }
        var g = group
        g.azimuth = num(azimuth, 0...360)
        g.tilt = num(tilt, 0...90)
        g.expectedCount = num(expected, 0...500).map { Int($0) }
        if let az = g.azimuth { g.orientation = PanelGroup.compass(az) }
        guard g != group else { syncGeometry(); return }
        model.site.updateGroup(g); model.reloadSite(force: true)
        Task { await model.refreshAssignment() }
    }

    private func commit() {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, n != group.name else { name = group.name; return }
        var g = group; g.name = n; model.site.updateGroup(g); model.reloadSite(force: true)
    }
}

/// Panel inspector: which group this panel belongs to.
struct GroupPicker: View {
    @Environment(AppModel.self) private var model
    var panel: PanelInfo
    var body: some View {
        if !model.panelGroups.isEmpty {
            Picker(L("panels.group"), selection: Binding(get: { panel.groupID ?? -1 }, set: { v in
                model.site.assign([panel.inverter.serial], to: v < 0 ? nil : v)
                Task { await model.refreshAll() }
            })) {
                Text(L("panels.group.unassigned")).tag(Int64(-1))
                ForEach(model.panelGroups) { Text($0.name).tag($0.id) }
            }
            .font(.system(size: 11)).controlSize(.small).borderlessMenu().frame(maxWidth: 200)
        }
    }
}
