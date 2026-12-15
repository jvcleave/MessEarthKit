import SwiftUI

struct EarthExportViewerView: View
{
    let viewModel: EarthExportViewerViewModel
    @Environment(EarthShareCoordinator.self) private var sharing
    @SceneStorage("viewer.inspectorWidth") private var inspectorWidth = 280.0
    @State private var showsInspector = true

    var body: some View
    {
        VStack(spacing: 0)
        {
            HStack
            {
                if let request = viewModel.request, !viewModel.choices.isEmpty
                {
                    Picker("Export", selection: Binding(get: { request.exportID }, set: viewModel.selectExport))
                    {
                        ForEach(viewModel.choices) { choice in Text(choice.title).tag(choice.id).disabled(!choice.isAvailable) }
                    }
                }
                else { Text(viewModel.fileName).font(.headline) }
                Spacer()
                Button("Frame All", action: viewModel.frameAll).disabled(viewModel.renderer == nil)
            }
            .padding(12)
            Divider()
            if let renderer = viewModel.renderer
            {
                EarthPreviewView(renderer: renderer, revision: viewModel.revision, allowsPanning: true)
                    .id(ObjectIdentifier(renderer))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            else
            {
                VStack(spacing: 12)
                {
                    if viewModel.isLoading
                    {
                        ProgressView(viewModel.status)
                        Button("Cancel", action: viewModel.cancel)
                    }
                    else
                    {
                        Text(viewModel.status).foregroundStyle(.secondary)
                        if let error = viewModel.errorMessage { EarthErrorMessage(error) }
                        if viewModel.request != nil { Button("Retry", action: viewModel.retry) }
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            VStack(alignment: .leading, spacing: 4)
            {
                Text("Drag to orbit - Shift-drag or right-drag to pan - Scroll to zoom").foregroundStyle(.secondary)
                if !viewModel.attribution.isEmpty { Text(viewModel.attribution).textSelection(.enabled) }
            }
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
        .frame(minWidth: 640, minHeight: 480)
        .toolbar
        {
            ToolbarItem
            {
                Button("Model Inspector", systemImage: "sidebar.right") { showsInspector.toggle() }
            }
        }
        .focusedSceneValue(\.earthInspector, $showsInspector)
        .focusedSceneValue(\.earthResetCamera, viewModel.renderer == nil ? nil : EarthMenuAction(perform: viewModel.frameAll))
        .inspector(isPresented: $showsInspector)
        {
            Form
            {
                Section("Exported Model")
                {
                    Text(viewModel.fileName).textSelection(.enabled)
                    if let facts = viewModel.facts
                    {
                        LabeledContent("Format", value: facts.format)
                        LabeledContent("File size", value: facts.size)
                        LabeledContent("Vertices", value: facts.vertices)
                        LabeledContent("Triangles", value: facts.triangles)
                        LabeledContent("Location", value: facts.location)
                        LabeledContent("Variant", value: facts.variant)
                        LabeledContent("Origin", value: facts.origin)
                        Text(facts.dimensions)
                        Text(facts.channels)
                        LabeledContent("Source triangles", value: facts.sourceTriangles)
                        LabeledContent("Reduction", value: facts.reduction)
                        LabeledContent("Maximum error", value: facts.error)
                    }
                }
                if let request = viewModel.request, viewModel.renderer != nil
                {
                    let item = EarthShareItem(request: request, name: viewModel.fileName)
                    Section("File Actions")
                    {
                        Button("Show in Finder") { sharing.reveal(item) }
                        EarthShareControls(items: [item])
                    }
                }
            }
            .formStyle(.grouped)
            .inspectorColumnWidth(min: 240, ideal: inspectorWidth, max: 400)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                if (240...400).contains(width), NSApp.currentEvent?.type == .leftMouseDragged,
                   NSApp.keyWindow?.inLiveResize != true { inspectorWidth = width.rounded() }
            }
        }
        .onAppear { showsInspector = true }
        .onDisappear(perform: viewModel.close)
    }
}
