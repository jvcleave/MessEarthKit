import AppKit
import Foundation
import MessEarthKit
import Observation
import SwiftUI

@MainActor
@Observable
final class EarthSettingsViewModel
{
    let usage: EarthRequestUsageViewModel
    private(set) var apiKey = ""
    private(set) var settings: EarthAppSettings?
    private(set) var settingsError: String?
    private(set) var credentialError: String?
    private(set) var pageError: String?
    private(set) var credentialStatus = ""
    private(set) var isSavingKey = false
    @ObservationIgnored private let store: EarthAppSettingsStore
    @ObservationIgnored private let keyStore = EarthAPIKeyStore()
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var credentialTask: Task<Void, Never>?
    @ObservationIgnored private var settingsTask: Task<Void, Never>?
    @ObservationIgnored private var pendingSettings: EarthAppSettings?
    @ObservationIgnored private var keyRevision = 0

    init(files: EarthAppFiles, usageStore: EarthRequestUsageStore)
    {
        store = EarthAppSettingsStore(files: files)
        usage = EarthRequestUsageViewModel(store: usageStore)
        reloadSettings()
        credentialTask = Task
        { [weak self, keyStore] in
            do
            {
                let key = try await keyStore.load()
                guard let self, keyRevision == 0 else { return }
                apiKey = key ?? ""
                credentialStatus = key == nil ? "" : "Saved in Keychain"
            }
            catch
            {
                guard let self, keyRevision == 0 else { return }
                credentialError = error.localizedDescription
            }
        }
    }

    var hasPendingSave: Bool { settingsTask != nil || pendingSettings != nil }
    var canMoveStorage: Bool { loadTask == nil && settingsTask == nil && pendingSettings == nil && !isSavingKey && !usage.isClearing }

    func suspendForStorageMove() async
    {
        if let credentialTask { await credentialTask.value }
        await usage.suspendForStorageMove()
    }

    func resumeAfterStorageMoveFailure() { usage.resumeAfterStorageMoveFailure() }

    func setAPIKey(_ value: String)
    {
        apiKey = value
        keyRevision += 1
        credentialError = nil
        credentialStatus = ""
    }

    func saveAPIKey()
    {
        guard !isSavingKey else { return }
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let revision = keyRevision
        isSavingKey = true
        credentialTask = Task
        { [weak self, keyStore] in
            defer { self?.isSavingKey = false }
            do
            {
                try await keyStore.save(key)
                guard let self, keyRevision == revision else { return }
                apiKey = key
                credentialStatus = "Saved in Keychain"
                credentialError = nil
            }
            catch { self?.credentialError = error.localizedDescription }
        }
    }

    func reloadSettings()
    {
        guard loadTask == nil, settingsTask == nil else { return }
        settingsError = nil
        loadTask = Task
        { [weak self, store] in
            defer { self?.loadTask = nil }
            do { self?.settings = try await store.load() }
            catch { self?.settingsError = error.localizedDescription }
        }
    }

    func waitForSettings() async { await loadTask?.value }

    func setWorkspace(_ preferences: EarthWorkspacePreferences?, projectID: UUID)
    {
        guard var settings, settings.workspaces?[projectID] != preferences else { return }
        if settings.workspaces == nil { settings.workspaces = [:] }
        settings.workspaces?[projectID] = preferences
        self.settings = settings
        pendingSettings = settings
        savePendingSettings()
    }

    func finishSaving() async
    {
        await settingsTask?.value
    }

    var credentialsURL: URL
    {
        settings?.credentialsPage.flatMap(EarthCloudCredentials.destination) ?? EarthCloudCredentials.defaultURL
    }

    func pasteCredentialsPage()
    {
        guard let value = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = EarthCloudCredentials.destination(value)
        else
        {
            pageError = "Copy the Google Cloud Console URL under /apis/credentials or /apis/credentials/key/ with only the optional project query. Never paste the API key here."
            return
        }
        setCredentialsPage(url.absoluteString)
    }

    func setCredentialsPage(_ value: String?)
    {
        guard var settings else { return }
        pageError = nil
        settings.credentialsPage = value
        update(settings)
    }

    var naming: EarthExportFilename { settings?.exportFilename ?? EarthExportFilename() }

    func setNaming(_ value: EarthExportFilename)
    {
        guard var settings, !value.fields.isEmpty else { return }
        settings.exportFilename = value
        self.settings = settings
        pendingSettings = settings
        savePendingSettings()
    }

    func setShowsUsageDetails(_ value: Bool)
    {
        guard var settings else { return }
        settings.showsUsageDetails = value
        update(settings)
    }

    private func update(_ settings: EarthAppSettings)
    {
        self.settings = settings
        pendingSettings = settings
        savePendingSettings()
    }

    func savePendingSettings()
    {
        guard settingsTask == nil, pendingSettings != nil else { return }
        settingsTask = Task
        { [weak self, store] in
            guard let self else { return }
            defer { settingsTask = nil }
            while let value = pendingSettings
            {
                pendingSettings = nil
                do
                {
                    try await store.save(value)
                    settingsError = nil
                }
                catch
                {
                    if pendingSettings == nil { pendingSettings = value }
                    settingsError = error.localizedDescription
                    return
                }
            }
        }
    }
}

struct EarthSettingsView: View
{
    let viewModel: EarthSettingsViewModel
    @Environment(EarthApplicationViewModel.self) private var application

    var body: some View
    {
        Form
        {
            if let error = viewModel.settingsError
            {
                Section(viewModel.settings == nil ? "Couldn’t Load Settings" : "Changes Not Saved")
                {
                    EarthErrorMessage(error)
                    if viewModel.settings == nil { Button("Retry Loading", action: viewModel.reloadSettings) }
                    else { Button("Retry Save", action: viewModel.savePendingSettings) }
                }
            }
            Section("Storage")
            {
                LabeledContent("Current Folder")
                {
                    Text(application.storageDirectoryPath).textSelection(.enabled).multilineTextAlignment(.trailing)
                }
                Button("Move Storage…", action: application.chooseStorageDirectory)
                    .disabled(!application.canMoveStorage)
                Text("Moves projects, captures, prepared models, exports, settings and request history to an empty folder.")
                    .font(.caption).foregroundStyle(.secondary)
                if application.canMoveStorage
                { Label("Ready to move", systemImage: "checkmark.circle").foregroundStyle(.secondary) }
                else if !application.isMovingStorage
                { Text(EarthStorageMoveError.busy.localizedDescription).font(.caption).foregroundStyle(.secondary) }
                if !application.storageStatus.isEmpty { Text(application.storageStatus).font(.caption) }
                if let error = application.storageMoveError { EarthErrorMessage(error) }
                if application.previousStorageURL != nil
                { Button("Show Previous Folder in Finder", action: application.revealPreviousStorage) }
            }
            Section("Google Maps Tile API")
            {
                InspectorTextField("API key", text: Binding(get: { viewModel.apiKey }, set: viewModel.setAPIKey),
                                   secure: true, validation: viewModel.credentialError)
                    .disabled(viewModel.isSavingKey)
                Button(viewModel.isSavingKey ? "Saving Key…" : "Save Key in Keychain", action: viewModel.saveAPIKey)
                    .disabled(viewModel.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.isSavingKey)
                if !viewModel.credentialStatus.isEmpty { Text(viewModel.credentialStatus).foregroundStyle(.secondary) }
            }
            Section("Network & IP Restrictions")
            {
                EarthIPRestrictionsView(destination: viewModel.credentialsURL)
                DisclosureGroup("Custom Google Cloud link")
                {
                    Text("Optional. Copy the address of your key’s settings page in Google Cloud Console. Update this link if you switch keys.")
                    if let page = viewModel.settings?.credentialsPage
                    { Text(page).font(.caption).textSelection(.enabled) }
                    HStack
                    {
                        Button("Paste Console Link", action: viewModel.pasteCredentialsPage)
                        if viewModel.settings?.credentialsPage != nil
                        { Button("Reset Link") { viewModel.setCredentialsPage(nil) } }
                    }
                    .disabled(viewModel.settings == nil)
                    if let error = viewModel.pageError { EarthErrorMessage(error) }
                }
            }
            Section("Export Filenames")
            {
                let naming = viewModel.naming
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 175), alignment: .leading)], spacing: 8)
                {
                    ForEach(EarthExportFilename.Field.allCases, id: \.self)
                    { field in
                        Toggle(field.rawValue, isOn: Binding(get: { naming.fields.contains(field) }, set: { enabled in
                            var next = viewModel.naming
                            if enabled { next.fields.insert(field) }
                            else { next.fields.remove(field) }
                            viewModel.setNaming(next)
                        }))
                        .toggleStyle(.checkbox)
                        .disabled(naming.fields == [field])
                    }
                }
                Picker("Separator", selection: Binding(get: { naming.separator }, set: { value in
                    var next = viewModel.naming
                    next.separator = value
                    viewModel.setNaming(next)
                }))
                {
                    Text("Underscore").tag(EarthExportFilename.Separator.underscore)
                    Text("Hyphen").tag(EarthExportFilename.Separator.hyphen)
                    Text("Space").tag(EarthExportFilename.Separator.space)
                }
                LabeledContent("Example", value: naming.example).textSelection(.enabled)
                Text("Applies to future automatic names. Manual names, queued exports and saved files stay unchanged.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Restore Defaults") { viewModel.setNaming(.init()) }
                    .disabled(naming == EarthExportFilename())
            }
            .disabled(viewModel.settings == nil)
            Section("Request History")
            {
                EarthRequestUsageView(viewModel: viewModel.usage, showsDetails: Binding(get: { viewModel.settings?.showsUsageDetails == true }, set: viewModel.setShowsUsageDetails))
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
    }
}
