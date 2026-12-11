/// This chat's own settings and facts: the working directories it snapshots, the
/// restore points it has, and what that costs on the Mac.
///
/// Alex, 2026-12-10: "we need to put another button on navigation panel, on iphone
/// due it will be on right. And that button will have some settings and info about
/// chat. That is where we can set working directory." It hangs off the chat's own
/// toolbar button (see `chatBar`), beside New chat.
///
/// Everything here is the Mac's answer to GET /api/checkpoints - the directories are
/// only ever ADDED automatically by a turn that wrote somewhere (or refused here by
/// `track`), so this sheet is the place a person can see and correct that list, which
/// is why it exists at all rather than being a read-only display.
import SwiftUI

struct ChatInfoView: View {
    let api: BishopAPI
    /// Open the forked session a restore produced: the chat's own route, so a
    /// restore lands in the reader exactly like picking a chat in the drawer.
    var onOpen: (String) -> Void = { _ in }
    /// The index of a user turn whose restore button was pressed, or nil for the
    /// sheet's own rows.
    var restoreTo: (Int) async -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @State private var state = BishopAPI.CheckpointState()
    @State private var newPath = ""
    @State private var busy = false
    @State private var note = ""
    @State private var loading = true

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row("session", api.session)
                    row("restore points", "\(state.marks.count)")
                    row("snapshot store", String(format: "%.1f MB, %d blobs",
                                                 Double(state.bytes) / 1048576.0, state.blobs))
                }
                Section("Working directories") {
                    if state.dirs.isEmpty {
                        Text("Nothing tracked yet. A directory is added when a turn writes in it.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(state.dirs) { d in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                // rtl so a long path truncates at its FRONT and keeps
                                // the part that tells two of them apart, exactly as the
                                // web sheet does; the row's own text is LTR.
                                Text(d.path).font(.system(size: 13, design: .monospaced))
                                    .lineLimit(1).truncationMode(.head)
                                if !d.by.isEmpty {
                                    Text(d.by).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 8)
                            Button("untrack") { Task { await setDir(d.path, remove: true) } }
                                .buttonStyle(.bordered).tint(.red).controlSize(.small)
                        }
                    }
                    HStack {
                        TextField("/Users/alex/Projects/...", text: $newPath)
                            .font(.system(size: 13, design: .monospaced))
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                        Button("track") { Task { await setDir(newPath, remove: false) } }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                            .disabled(newPath.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                Section("Restore points") {
                    if state.marks.isEmpty {
                        Text("None yet - a point is taken at the start of every turn.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(state.marks) { m in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.label.isEmpty ? "message \(m.idx)" : "message \(m.idx): \(m.label)")
                                    .font(.system(size: 13, design: .monospaced))
                                    .lineLimit(2)
                                Text(time(m.ts)).font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Button("restore") { Task { await restore(m.idx) } }
                                .buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                    if state.undo > 0 {
                        Button("Undo the last restore") { Task { await undo() } }
                            .font(.footnote)
                    }
                }
                if !note.isEmpty {
                    Section { Text(note).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .overlay { if loading { ProgressView() } }
            .navigationTitle("This chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .task { await load() }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.footnote).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.system(size: 12, design: .monospaced)).lineLimit(1)
        }
    }

    private func time(_ ts: Double) -> String {
        guard ts > 0 else { return "" }
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: Date(timeIntervalSince1970: ts))
    }

    private func load() async {
        if let s = try? await api.checkpoints() { state = s }
        loading = false
    }

    private func setDir(_ path: String, remove: Bool) async {
        busy = true
        note = await api.trackDir(path, remove: remove) ?? ""
        if note.isEmpty { newPath = "" }
        await load()
        busy = false
    }

    private func restore(_ idx: Int) async {
        busy = true
        // Through the chat's own route, so the fork is opened the way any chat is -
        // the sheet must not know how a session is loaded, only which one it wants.
        await restoreTo(idx)
        await load()
        busy = false
    }

    private func undo() async {
        busy = true
        note = await api.undoRestore() ?? "Put back the files from before the restore."
        await load()
        busy = false
    }
}
