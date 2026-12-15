import MessEarthKit
import SwiftUI

struct EarthProjectPreviewView: View
{
    let project: EarthProjectViewModel
    let library: EarthProjectLibraryViewModel
    @SceneStorage("preview.inspectorWidth") private var inspectorWidth = 290.0
    @State private var showsInspector = true
    private var preview: EarthRegionPreviewViewModel { project.preview }
    private var canReload: Bool { library.canStartWork && !project.isBusy && preview.memoryBudgetError == nil }

    var body: some View
    {
        VStack(spacing: 0)
        {
            if project.phase != .idle
            {
                HStack
                {
                    ProgressView(project.progressText).controlSize(.small)
                    Button("Cancel", action: project.pause)
                }.padding()
            }
            if let error = project.jobError { EarthErrorMessage(error).padding() }
            if !showsInspector, let error = preview.memoryBudgetError
            {
                HStack
                {
                    EarthErrorMessage(error)
                    Button("Show Memory Settings") { showsInspector = true }
                }.padding()
            }
            if project.phase == .idle, !preview.isLoading, !preview.hasPreview
            {
                HStack
                {
                    Button("Refresh Preview") { library.refreshProject(project.id) }.disabled(!library.canStartWork)
                    if !showsInspector { Button("Show Memory Settings") { showsInspector = true } }
                }.padding()
            }
            if preview.memoryReport != nil, let collection = project.prepared
            {
                VStack(alignment: .leading)
                {
                    Text("Downloaded and prepared files are safe. Preview limits do not change export quality.")
                    HStack
                    {
                        if preview.canSkipTextures
                        {
                            Button("Try Wireframe") { preview.setDisplayMode(.wireframe, collection: collection) }
                            Button("Try Solid") { preview.setDisplayMode(.solid, collection: collection) }
                        }
                        if collection.modelCount > 1, preview.selectedPartOffset == nil
                        { Button("View Model Parts") { preview.showPart(collection, offset: 0) } }
                    }.disabled(!canReload)
                }.padding(.horizontal)
            }
            if preview.isLoading { Button("Cancel Preview", action: project.pause) }
            if project.prepared != nil || preview.isLoading
            { EarthRegionPreviewView(viewModel: preview) }
            else
            {
                ContentUnavailableView(project.phase == .preparing ? "Preparing Downloaded Models" : "Preview Unavailable", systemImage: "globe.americas")
            }
        }
        .toolbar
        {
            if let collection = project.prepared
            {
                if collection.modelCount > 1
                {
                    ToolbarItem
                    {
                        Picker("Preview", selection: Binding(
                            get: { preview.selectedPartOffset != nil },
                            set: { parts in
                                if parts { preview.showPart(collection, offset: 0) }
                                else { preview.showEntireRegion(collection) }
                            }
                        ))
                        {
                            Text("Entire Region").tag(false)
                            Text("Model Parts").tag(true)
                        }
                        .disabled(!canReload)
                    }
                    if let offset = preview.selectedPartOffset
                    {
                        ToolbarItemGroup
                        {
                            Button("Previous", systemImage: "chevron.left") { preview.showPart(collection, offset: offset - 1) }
                                .disabled(!canReload || offset == 0)
                            Text("Part \(offset + 1) of \(collection.modelCount)").monospacedDigit()
                            Button("Next", systemImage: "chevron.right") { preview.showPart(collection, offset: offset + 1) }
                                .disabled(!canReload || offset + 1 >= collection.modelCount)
                        }
                    }
                }
                ToolbarItem
                {
                    ViewThatFits(in: .horizontal)
                    {
                        modes(collection).pickerStyle(.segmented).fixedSize()
                        modes(collection).pickerStyle(.menu)
                    }
                    .disabled(!canReload)
                }
            }
            ToolbarItem
            {
                Button("Preview Inspector", systemImage: "sidebar.right") { showsInspector.toggle() }
            }
        }
        .focusedSceneValue(\.earthInspector, $showsInspector)
        .focusedSceneValue(\.earthResetCamera, preview.hasPreview ? EarthMenuAction(perform: preview.resetCamera) : nil)
        .inspector(isPresented: $showsInspector)
        {
            Form
            {
                if let location = project.browsedLocation, let variant = project.selectedCapture
                {
                    Section(location.displayTitle)
                    {
                        Text(location.variantLabel(variant))
                        if !preview.summary.isEmpty { Text(preview.summary) }
                        Button("Reveal Models") { project.revealCapture(variant.id, preparedModels: true) }
                            .disabled(!library.canStartWork || project.isBusy || variant.preparation == nil)
                    }
                }
                if let collection = project.prepared
                {
                    Section("Preview Memory")
                    {
                        if let budget = preview.appliedBudget { LabeledContent("Applied", value: budget) }
                        Toggle("Automatic", isOn: Binding(get: { preview.usesAutomaticMemoryBudget }, set: preview.setUsesAutomaticMemoryBudget))
                        if !preview.usesAutomaticMemoryBudget
                        {
                            InspectorNumericField(title: "Memory budget", text: Binding(get: { preview.customMemoryBudgetGiB }, set: preview.setCustomMemoryBudgetGiB),
                                                  unit: "GiB", validation: preview.memoryBudgetError)
                                .onSubmit { if canReload { preview.reload(collection) } }
                        }
                        Button("Reload Preview") { preview.reload(collection) }.disabled(!canReload)
                        Text("Changes apply on the next load. Changing display or part reloads the scene and resets the camera.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .disabled(!library.canStartWork || project.isBusy)
                    if let report = preview.memoryReport
                    {
                        Section("Failed Load")
                        {
                            LabeledContent("Applied budget", value: report.bytes(report.budget.limitBytes))
                            LabeledContent("Existing allocations", value: report.bytes(report.budget.existingBytes))
                            LabeledContent("Viewport reserve", value: report.bytes(report.budget.viewportReserveBytes))
                            LabeledContent("Upload headroom", value: report.bytes(report.headroom))
                        }
                        Section(report.estimateLabel)
                        {
                            LabeledContent("Geometry", value: report.bytes(report.estimate?.geometryBytes))
                            LabeledContent("Textures", value: report.bytes(report.estimate?.textureBytes))
                        }
                        Section("Measured Allocations")
                        {
                            LabeledContent("Scene uploaded", value: report.bytes(report.measuredUpload))
                            LabeledContent("App GPU total", value: report.bytes(report.measuredDevice))
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .inspectorColumnWidth(min: 250, ideal: inspectorWidth, max: 420)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                if (250...420).contains(width), NSApp.currentEvent?.type == .leftMouseDragged,
                   NSApp.keyWindow?.inLiveResize != true { inspectorWidth = width.rounded() }
            }
        }
    }

    private func modes(_ collection: EarthPreparedCollection) -> some View
    {
        Picker("Display", selection: Binding(get: { preview.displayMode }, set: { preview.setDisplayMode($0, collection: collection) }))
        {
            Text("Textured").tag(EarthPreviewDisplayMode.textured)
            Text("Solid").tag(EarthPreviewDisplayMode.solid)
            Text("Wireframe").tag(EarthPreviewDisplayMode.wireframe)
        }
    }
}
