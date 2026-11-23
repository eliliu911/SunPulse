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
                TextField(L("settings.groups.newName"), text: $newName)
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
            TextField("", text: $name).labelsHidden()
                .onSubmit(commit)
                .frame(minWidth: 120)
            Picker("", selection: Binding(get: { group.orientation ?? "" }, set: { v in
                var g = group; g.orientation = v.isEmpty ? nil : v; model.site.updateGroup(g); model.reloadSite(force: true)
            })) {
                Text(L("orientation.none")).tag("")
                ForEach(Orientation.all, id: \.self) { Text(Orientation.title($0)).tag($0) }
            }
            .labelsHidden().frame(width: 110)
            Text(String(format: L("settings.groups.count"), count)).font(T.mono(11)).foregroundStyle(T.text3).frame(width: 60)
            Button(role: .destructive) {
                model.site.deleteGroup(group.id); model.reloadSite(force: true)
            } label: { Image(systemName: "trash") }
            .buttonStyle(.borderless).help(L("settings.groups.delete"))
        }
        .onAppear { name = group.name }
        .onChange(of: group.name) { _, v in name = v }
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
            .font(.system(size: 11)).controlSize(.small).frame(maxWidth: 200)
        }
    }
}
