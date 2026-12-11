import AppKit
import NFCCore
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()
    @Published var paths: [String] = []
    @Published var typedPath = ""
    @Published var recursive = true
    @Published var level = EncodingRepairLevel.confident
    @Published var plan: ConversionPlan?
    @Published var result: ConversionResult?
    @Published var busy = false
    @Published var activity = ""
    @Published var isDropTargeted = false

    func choose() {
        let panel = NSOpenPanel()
        panel.title = "Choose files or folders to fix"
        panel.prompt = "Preview Names"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.showsHiddenFiles = true
        panel.begin { response in
            if response == .OK { self.select(panel.urls.map(\.path)) }
        }
    }

    func select(_ newPaths: [String]) {
        guard !busy, !newPaths.isEmpty else { return }
        paths = newPaths
        scan()
    }

    func scan() {
        guard !busy, !paths.isEmpty else { return }
        busy = true
        activity = "Checking filenames…"
        plan = nil
        result = nil
        let inputs = paths
        let includeDescendants = recursive
        let repairLevel = level
        Task {
            let preview = await Task.detached(priority: .userInitiated) {
                Converter().scan(paths: inputs, recursive: includeDescendants, encodingRepair: repairLevel)
            }.value
            plan = preview
            busy = false
        }
    }

    func convert() {
        guard !busy, let preview = plan, preview.readyCount > 0, result == nil else { return }
        busy = true
        activity = "Renaming and verifying filenames…"
        Task {
            let finished = await Task.detached(priority: .userInitiated) {
                Converter().convert(preview)
            }.value
            result = finished
            busy = false
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        guard !AppModel.shared.busy else {
            sender.reply(toOpenOrPrint: .failure)
            return
        }
        AppModel.shared.select(filenames)
        sender.reply(toOpenOrPrint: .success)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Finish any in-flight two-step rename before allowing a normal quit.
        AppModel.shared.busy ? .terminateCancel : .terminateNow
    }
}

@main
struct NFCApplication: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        Window("Korean Filename Fix", id: "main") {
            ContentView(model: .shared)
                .frame(minWidth: 720, minHeight: 580)
        }
        .defaultSize(width: 820, height: 690)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Choose Files or Folders…") { AppModel.shared.choose() }
                    .keyboardShortcut("o")
                    .disabled(AppModel.shared.busy)
            }
        }
    }
}

struct ContentView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Text("한")
                    .font(.system(size: 31, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 62, height: 62)
                    .background(.blue.gradient, in: RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Korean filenames, readable everywhere.")
                        .font(.system(size: 25, weight: .semibold))
                    Text("Restore mis-encoded Korean names and convert NFD to NFC.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("Encoding · NFC")
                    .font(.system(.caption, design: .monospaced).weight(.medium))
                    .padding(8)
                    .background(.quaternary, in: Capsule())
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 28))
                        .foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.paths.isEmpty ? "Drop files or folders here" : selectionTitle)
                            .font(.headline)
                        Text(model.paths.isEmpty ? "Or choose items to preview their names." : model.paths.joined(separator: "\n"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .help(model.paths.joined(separator: "\n"))
                    }
                    Spacer()
                    Button("Choose…", action: model.choose)
                        .controlSize(.large)
                }
                HStack {
                    TextField("Or paste a file or folder path", text: $model.typedPath)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { previewTypedPath() }
                    Button("Preview Path", action: previewTypedPath)
                        .disabled(model.typedPath.isEmpty)
                }
                HStack(spacing: 18) {
                    Toggle("Include subfolders", isOn: $model.recursive)
                        .onChange(of: model.recursive) { _ in model.scan() }
                    Spacer()
                    Picker("Restore mis-encoded names:", selection: $model.level) {
                        Text("Off").tag(EncodingRepairLevel.off)
                        Text("Confident only").tag(EncodingRepairLevel.confident)
                        Text("Include uncertain").tag(EncodingRepairLevel.all)
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .onChange(of: model.level) { _ in model.scan() }
                    .help("Confident only restores names that are very unlikely to be valid Western text. Include uncertain also restores names that could be either, such as one isolated syllable. Review the preview either way.")
                }
                .font(.callout)
            }
            .padding(18)
            .background(model.isDropTargeted ? Color.blue.opacity(0.10) : Color(nsColor: .controlBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(model.isDropTargeted ? Color.blue : Color.primary.opacity(0.10)))
            .disabled(model.busy)
            .dropDestination(for: URL.self) { urls, _ in
                guard !model.busy else { return false }
                let files = urls.filter(\.isFileURL)
                guard !files.isEmpty else { return false }
                model.select(files.map(\.path))
                return true
            } isTargeted: { model.isDropTargeted = $0 }

            HStack {
                Text(model.result == nil ? "Rename preview" : "Results")
                    .font(.headline)
                Spacer()
                if let plan = model.plan {
                    Text(model.result.map { "\(plan.scannedCount) scanned · \($0.convertedCount) fixed" }
                         ?? previewSummary(plan))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            Group {
                if model.busy {
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.small)
                        Text(model.activity).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let result = model.result {
                    resultsList(result)
                } else if let plan = model.plan {
                    previewList(plan)
                } else {
                    emptyState(icon: "textformat.abc", title: "Ready when you are",
                               detail: "Choose a file or folder. You can review every proposed rename before anything changes.")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))

            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(statusTitle).font(.callout.weight(.medium))
                    Text("Names only. Existing files are never overwritten.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !model.paths.isEmpty {
                    Button("Scan Again", action: model.scan).disabled(model.busy)
                }
                Button("Fix Names", action: model.convert)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(model.busy || (model.plan?.readyCount ?? 0) == 0 || model.result != nil)
            }
        }
        .padding(26)
    }

    private var selectionTitle: String {
        model.paths.count == 1 ? (model.paths[0] as NSString).lastPathComponent : "\(model.paths.count) selected items"
    }

    private var statusTitle: String {
        if let result = model.result {
            return "\(result.convertedCount) fixed · \(result.failedCount) errors"
        }
        if let plan = model.plan, plan.blockedCount + plan.issues.count > 0 {
            return "\(plan.blockedCount) blocked · \(plan.issues.count) scan errors"
        }
        if let plan = model.plan, !plan.items.isEmpty && plan.changes.isEmpty {
            let uncertain = plan.suggestions.count
            return uncertain == 0 ? "All names are already correct. Nothing to fix."
                : "Nothing to fix at this level. \(uncertain) uncertain \(uncertain == 1 ? "name was" : "names were") left alone."
        }
        return "Preview first. Fix when ready."
    }

    private func previewSummary(_ plan: ConversionPlan) -> String {
        var parts = ["\(plan.scannedCount) scanned", "\(plan.readyCount) to fix"]
        if plan.encodingCount > 0 && plan.normalizationCount > 0 {
            parts[1] += " (\(plan.encodingCount) encoding, \(plan.normalizationCount) NFC)"
        }
        if plan.blockedCount > 0 { parts.append("\(plan.blockedCount) blocked") }
        if !plan.suggestions.isEmpty { parts.append("\(plan.suggestions.count) uncertain") }
        // Uncertain names are listed on their own, so they are not counted twice.
        parts.append("\(plan.unchangedItems.filter { $0.suggestedName == nil }.count) unchanged")
        return parts.joined(separator: " · ")
    }

    private func tint(_ change: RenameChange) -> Color {
        if change.problem != nil { return .orange }
        return change.kind == .normalization ? .blue : .purple
    }

    private func label(_ change: RenameChange) -> String {
        if change.problem != nil { return "Blocked" }
        switch change.kind {
        case .normalization: return "NFD → NFC"
        case .encoding: return "Encoding"
        case .uncertainEncoding: return "Encoding · Uncertain"
        }
    }

    private func detail(_ change: RenameChange) -> String {
        switch change.kind {
        case .normalization:
            return "\(change.sourceName.utf8.count) → \(change.destinationName.utf8.count) UTF-8 bytes · Same readable name"
        case .encoding:
            return "Korean name restored from mis-encoded text"
        case .uncertainEncoding:
            return "Korean name restored from mis-encoded text · Could also be a valid Western name"
        }
    }

    private func previewTypedPath() {
        guard !model.typedPath.isEmpty else { return }
        model.select([model.typedPath])
    }

    private func emptyState(icon: String, title: String, detail: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 32)).foregroundStyle(.blue)
            Text(title).font(.headline)
            Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func previewList(_ plan: ConversionPlan) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(plan.issues) { issue in
                    issueRow(path: issue.path, message: issue.message)
                }
                ForEach(plan.changes) { change in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Image(systemName: change.isDirectory ? "folder" : "doc")
                                .foregroundStyle(tint(change))
                            Text(change.destinationName).font(.body.weight(.medium)).textSelection(.enabled)
                            Spacer()
                            Text(label(change))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(tint(change))
                        }
                        // Mis-encoded names hold soft hyphens and control characters; show them.
                        Text(visibleText(change.sourcePath)).font(.caption).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        if let problem = change.problem {
                            Text(problem).font(.caption).foregroundStyle(.orange)
                        } else {
                            Text(detail(change)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(14)
                    Divider()
                }
                suggestionRows(plan)
                unchangedRows(plan)
            }
        }
    }

    private func resultsList(_ result: ConversionResult) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(result.issues) { issue in issueRow(path: issue.path, message: issue.message) }
                ForEach(result.outcomes) { outcome in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: outcome.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(outcome.succeeded ? Color.green : Color.orange)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(outcome.destinationName).font(.body.weight(.medium))
                            Text(visibleText(outcome.sourcePath)).font(.caption).foregroundStyle(.secondary)
                            Text(outcome.message).font(.caption)
                                .foregroundStyle(outcome.succeeded ? Color.secondary : Color.orange)
                        }
                        .textSelection(.enabled)
                        Spacer()
                    }
                    .padding(14)
                    Divider()
                }
                if let plan = model.plan {
                    suggestionRows(plan)
                    unchangedRows(plan)
                }
            }
        }
    }

    // Uncertain names are listed with the name they would get, so the user
    // can decide to include them. They are not part of the rename queue.
    private func suggestionRows(_ plan: ConversionPlan) -> some View {
        ForEach(plan.suggestions) { item in
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Image(systemName: item.isDirectory ? "folder" : "doc")
                    Text(item.name).font(.body.weight(.medium))
                    Spacer()
                    Text("Uncertain · Not restored").font(.caption.weight(.medium))
                }
                Text(visibleText(item.path)).font(.caption)
                Text("Could be the Korean name “\(item.suggestedName ?? "")”, or valid Western text. Choose Include uncertain to restore it.")
                    .font(.caption)
            }
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
            .padding(14)
            Divider()
        }
    }

    private func unchangedRows(_ plan: ConversionPlan) -> some View {
        ForEach(plan.unchangedItems.filter { $0.suggestedName == nil }) { item in
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Image(systemName: item.isDirectory ? "folder" : "doc")
                    Text(item.name).font(.body.weight(.medium))
                    Spacer()
                    Text("No change").font(.caption.weight(.medium))
                }
                Text(item.path).font(.caption)
                Text("Name is already correct").font(.caption)
            }
            .foregroundStyle(.secondary)
            .saturation(0)
            .textSelection(.enabled)
            .padding(14)
            Divider()
        }
    }

    private func issueRow(path: String, message: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("Could not scan", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            Text(path).font(.caption).textSelection(.enabled)
            Text(message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
        .padding(14)
    }
}
