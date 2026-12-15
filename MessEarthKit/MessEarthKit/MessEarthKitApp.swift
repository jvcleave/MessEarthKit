//
//  MessEarthKitApp.swift
//  MessEarthKit
//
//  Created by jason van cleave on 10/27/26.
//

import MessEarthKit
import SwiftUI

@MainActor
final class EarthApplicationDelegate: NSObject, NSApplicationDelegate
{
    weak var application: EarthApplicationViewModel?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply
    {
        if let sharing = application?.library?.sharing, sharing.isBusy
        {
            let alert = NSAlert()
            alert.messageText = "Sharing is still in progress."
            alert.informativeText = "Finish or cancel sharing before quitting."
            alert.runModal()
            return .terminateCancel
        }
        if let owner = application?.library?.projects.first(where: { $0.hasAreaDraft })
        {
            Task { owner.leaveArea { Task { sender.terminate(nil) } } }
            return .terminateCancel
        }
        guard let settings = application?.library?.settings, settings.hasPendingSave else { return .terminateNow }
        Task
        {
            await settings.finishSaving()
            if settings.hasPendingSave
            {
                let alert = NSAlert()
                alert.messageText = "Workspace settings could not be saved."
                alert.informativeText = settings.settingsError ?? "Try saving again in Settings."
                alert.addButton(withTitle: "Cancel Quit")
                alert.addButton(withTitle: "Quit Without Saving")
                sender.reply(toApplicationShouldTerminate: alert.runModal() == .alertSecondButtonReturn)
            }
            else { sender.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }
}

@main
struct MessEarthKitApp: App
{
    @NSApplicationDelegateAdaptor(EarthApplicationDelegate.self) private var delegate
    @State private var application = EarthApplicationViewModel()

    var body: some Scene
    {
        Window("MessEarthKit", id: "workspace")
        {
            ZStack
            {
                Group
                {
                    if let library = application.library
                    {
                        EarthProjectLibraryView(viewModel: library)
                            .environment(library.exportViewer)
                            .environment(library.sharing)
                            .safeAreaInset(edge: .bottom) { EarthShareStatus(sharing: library.sharing) }
                            .id(ObjectIdentifier(library))
                    }
                    else if let error = application.openingError
                    {
                        ContentUnavailableView
                        {
                            Label("Storage unavailable", systemImage: "folder.badge.questionmark")
                        } description: {
                            EarthErrorMessage(error)
                        } actions: {
                            Button("Retry", action: application.retryOpening)
                        }
                    }
                    else
                    {
                        ProgressView("Opening project storage…")
                            .task { await application.openLibrary() }
                    }
                }
                .disabled(application.isMovingStorage)
                if application.isMovingStorage
                {
                    VStack(spacing: 12)
                    {
                        ProgressView(application.storageStatus)
                        Button("Cancel Move", action: application.cancelStorageMove)
                    }
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .environment(application)
            .onAppear { delegate.application = application }
        }
        .defaultSize(width: 1440, height: 900)
        .commands { EarthWorkspaceCommands() }

        Window("Exported Model", id: "export-viewer")
        {
            if let library = application.library
            {
                EarthExportViewerView(viewModel: library.exportViewer)
                    .environment(library.sharing)
                    .safeAreaInset(edge: .bottom) { EarthShareStatus(sharing: library.sharing) }
                    .disabled(application.isMovingStorage)
            }
            else { ProgressView("Opening project storage…") }
        }
        .defaultSize(width: 1000, height: 760)
        .defaultLaunchBehavior(.suppressed)
    }
}
