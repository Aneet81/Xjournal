import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct JournalImportView: View {
    @Environment(JournalAppRuntime.self) private var runtime
    @Environment(\.scenePhase) private var scenePhase
    @State private var choosingFiles = false
    @State private var confirmingSave = false
    @State private var confirmingDiscard = false
    @Environment(\.modelContext) private var modelContext
    private var importer: JournalImportCoordinator { runtime.documentImports }
    private let formats: [UTType] = [.pdf, UTType(filenameExtension: "docx")!, .plainText, .rtf]

    var body: some View {
        Form {
            Section {
                Label("Bring your past journals into Xjournal", systemImage: "doc.badge.plus")
                    .font(.headline)
                Text("Choose PDF, Word (.docx), text or RTF files. Review the dates and text before saving.")
                Text("This first version reads files on your phone. Imported entries stay on this phone; cloud processing is not connected yet.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if importer.currentOwner == nil {
                Section { Text("Sign in to your journal account before importing files.") }
            } else {
                progress
                if let problem = importer.problem {
                    Section { Text(problem).foregroundStyle(.red).accessibilityIdentifier("import-problem") }
                }
                if importer.phase == .complete { completion }
                else {
                    Section {
                        Button("Choose files", systemImage: "folder") { choosingFiles = true }
                            .disabled(!importer.canChoose).accessibilityIdentifier("import-choose-files")
                        #if DEBUG && targetEnvironment(simulator)
                        if ProcessInfo.processInfo.environment["JOURNAL_IMPORT_PREVIEW"] == "1", ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"] != nil {
                            Button("Read sample journal") {
                                do {
                                    let file = URL.documentsDirectory.appending(path: "Synthetic journal.txt")
                                    try "2024-11-27\nWent for a morning walk.\n03/04/2024\nRead a book.\n2024-11-28\nWorked on a project.".write(to: file, atomically: true, encoding: .utf8)
                                    importer.choose([file])
                                } catch { importer.selectionFailed() }
                            }.accessibilityIdentifier("import-ui-sample")
                        }
                        #endif
                        Text("Up to 10 files, 25 MB each. Your original files are never changed. Unfinished temporary copies expire after 7 days and are removed when the app next checks them.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if !importer.files.isEmpty { fileList }
                    if !importer.entries.isEmpty { entryList }
                    if importer.phase == .review {
                        Section {
                            Button("Save \(importer.readyCount) reviewed entries to journal") { confirmingSave = true }
                                .disabled(!importer.canSave).accessibilityIdentifier("import-save")
                            Text("Entries with unclear dates must be reviewed or left out. Existing days are excluded until you explicitly choose to add their imported text.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if !importer.files.isEmpty || importer.problem != nil {
                        Section { Button("Discard this import", role: .destructive) { confirmingDiscard = true }.disabled(importer.isBusy) }
                    }
                }
            }
        }
        .navigationTitle("Import journals").navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: formats, allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): importer.choose(urls)
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { importer.selectionFailed() }
            }
        }
        .confirmationDialog("Save the reviewed entries on this phone?", isPresented: $confirmingSave, titleVisibility: .visible) {
            Button("Save to journal") { importer.saveEntries() }
        } message: { Text("Only selected entries will be added. Existing text is kept. Cloud saving and embeddings are not connected for these imports yet.") }
        .confirmationDialog("Discard this import?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard temporary import", role: .destructive) { importer.discard() }
        } message: { Text("Temporary import copies will be removed. Your original files and saved journal entries stay untouched.") }
        .task(id: importer.currentOwner) { importer.bind() }
        .onChange(of: scenePhase) { _, phase in if phase == .background { importer.pause() } }
    }
    @ViewBuilder private var progress: some View {
        if importer.isBusy || importer.phase == .paused || importer.phase == .review {
            Section {
                if importer.phase == .paused {
                    Label("Paused — open to continue", systemImage: "pause.circle")
                    Button("Resume reading") { importer.resume() }.disabled(importer.isBusy).accessibilityIdentifier("import-resume")
                } else if importer.isBusy {
                    Label("Reading your files", systemImage: "doc.text.magnifyingglass")
                    Text("Keep the app open while it reads. You can pause and return later.").font(.footnote)
                    Button("Pause") { importer.pause() }.accessibilityIdentifier("import-pause")
                    Button("Notify me when ready") { Task { await importer.requestNotification() } }
                } else {
                    Label(importer.files.contains { $0.state == .failed } ? "Reading finished — some files need attention" : "Extraction complete", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("\(importer.entries.count) entries found. \(importer.files.filter { $0.state == .failed }.count) files need attention. Review before saving.")
                        .accessibilityIdentifier("import-extraction-summary")
                }
                if let status = importer.notificationStatus { Text(status).font(.footnote) }
            }
        }
    }
    private var fileList: some View {
        Section("Files") {
            ForEach(importer.files) { file in
                VStack(alignment: .leading, spacing: 6) {
                    Text(file.name).font(.headline)
                    if file.state == .reading && file.totalPages > 0 {
                        ProgressView(value: Double(file.completedPages), total: Double(file.totalPages))
                        Text(file.ext == "pdf" ? "Page \(file.completedPages) of \(file.totalPages) · \(file.completedPages * 100 / max(1, file.totalPages))%" : "Reading document")
                            .font(.caption).monospacedDigit()
                    } else if file.state == .ready { Label("Text extracted", systemImage: "checkmark.circle").font(.caption) }
                    else if file.state == .failed {
                        Text(file.problem ?? "This file needs attention.").font(.caption).foregroundStyle(.red)
                        Button("Retry reading") { importer.retryFile(file.id) }.disabled(importer.isBusy)
                    } else { Text("Waiting").font(.caption).foregroundStyle(.secondary) }
                }.padding(.vertical, 3)
            }
        }
    }
    private var entryList: some View {
        Section("Review entries") {
            ForEach(importer.entries) { entry in
                NavigationLink {
                    JournalImportEntryView(importer: importer, value: entry)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(entry.date.isEmpty ? "Date needed" : entry.date).font(.headline)
                            Spacer()
                            if entry.included && JournalImportDates.valid(entry.date) { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                        }
                        if !JournalImportDates.valid(entry.date) { Text("Review date before saving").font(.caption).foregroundStyle(.orange) }
                        else if entry.existing { Text(entry.included ? "Add to existing day" : "Existing day — kept unchanged").font(.caption).foregroundStyle(.secondary) }
                        Text(entry.text).lineLimit(2).font(.subheadline).foregroundStyle(.secondary)
                    }
                }.disabled(importer.isBusy)
            }
        }
    }
    private var completion: some View {
        Section {
            Label("Journal import saved", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green)
            Text("\(importer.draft?.savedCount ?? 0) journal days saved on this phone.")
                .accessibilityIdentifier("import-completion")
            Text("Cloud processing is not connected yet. Your imported text is available in Journal; keep this phone’s data until cloud saving is connected.")
                .font(.footnote).foregroundStyle(.secondary)
            NavigationLink("View imported dates") {
                List(Array(Set(importer.entries.map(\.date))).sorted(), id: \.self) { day in
                    NavigationLink(day) { ImportedJournalTextView(day: day) }
                }.navigationTitle("Imported dates")
            }
            if importer.files.contains(where: { $0.state == .failed }) {
                Text("\(importer.files.filter { $0.state == .failed }.count) files could not be read and were not imported. You can choose those original files again.")
                    .foregroundStyle(.orange)
            }
            Button("Import more files") { importer.discard() }
        }
    }
}

private struct JournalImportEntryView: View {
    @Environment(\.dismiss) private var dismiss
    let importer: JournalImportCoordinator
    @State var value: JournalImportDraft.Entry
    var body: some View {
        Form {
            Section("Source") {
                Text(value.sourceName)
                Text("Starts at page or section \(value.page)").font(.caption).foregroundStyle(.secondary)
            }
            Section("Journal date") {
                TextField("YYYY-MM-DD", text: $value.date).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("import-entry-date")
                if !JournalImportDates.valid(value.date) { Text("Enter the full date, for example 2024-11-27. Dates cannot be in the future.").font(.caption).foregroundStyle(.orange) }
            }
            Section("Extracted text") {
                TextEditor(text: $value.text).frame(minHeight: 250).accessibilityIdentifier("import-entry-text")
                Text("Check recognized text carefully, especially scanned pages. Nothing is automatically rewritten.").font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Include this entry", isOn: $value.included)
                if value.existing { Text("This date already exists. Including it adds the imported text after your saved journal text; existing fields are kept. The whole date stays off cloud and AI processing until imports are connected.").font(.footnote) }
                Button("Save review") { importer.update(value); dismiss() }.accessibilityIdentifier("import-save-review")
            }
        }.navigationTitle("Review entry").navigationBarTitleDisplayMode(.inline)
    }
}

private struct ImportedJournalTextView: View {
    @Environment(JournalAppRuntime.self) private var runtime
    @Query private var entries: [DailyEntry]
    let day: String
    init(day: String) {
        self.day = day
        _entries = Query(filter: #Predicate<DailyEntry> { $0.dayKey == day })
    }
    var body: some View {
        ScrollView {
            if runtime.documentImports.visible, let entry = entries.first {
                VStack(alignment: .leading, spacing: 12) {
                    Label("Saved on this phone", systemImage: "iphone").font(.caption).foregroundStyle(.secondary)
                    Text(entry.labeledText).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.padding()
            }
        }.navigationTitle(day).navigationBarTitleDisplayMode(.inline)
    }
}
