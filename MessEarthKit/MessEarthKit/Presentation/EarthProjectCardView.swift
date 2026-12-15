import SwiftUI

struct EarthProjectCardView: View
{
    let project: EarthProjectViewModel
    let library: EarthProjectLibraryViewModel
    let focus: FocusState<UUID?>.Binding
    let moveFocus: (MoveCommandDirection) -> Void
    @State private var renaming = false
    @State private var name = ""

    private var canRename: Bool { library.canStartWork && !project.isBusy }
    private var counts: String
    {
        let locations = project.locations.count
        let variants = project.variantCount
        return "\(locations) \(locations == 1 ? "location" : "locations") · \(variants) \(variants == 1 ? "variant" : "variants")"
    }

    var body: some View
    {
        VStack(alignment: .leading)
        {
            Button { library.openProject(project.id) } label: {
                VStack(alignment: .leading)
                {
                    EarthCardMap(project: project, service: library.thumbnails)
                        .frame(height: 150)
                    Text(project.displayTitle).font(.headline)
                    Text(counts)
                    Text("Last modified \(project.modifiedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(project.status).foregroundStyle(.secondary).padding(.trailing, 36)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(library.isDeleting)
            .focusable(true, interactions: .edit)
            .focused(focus, equals: project.id)
            .onMoveCommand(perform: moveFocus)
            .onKeyPress(.return)
            {
                library.openProject(project.id)
                return .handled
            }
            .contextMenu { actions }
            .overlay(alignment: .bottomTrailing)
            {
                Menu("Project Actions", systemImage: "ellipsis.circle") { actions }
                    .labelStyle(.iconOnly).menuStyle(.borderlessButton).fixedSize()
                    .accessibilityLabel("Actions for \(project.displayTitle)")
                    .menuIndicator(.hidden)
            }
        }
        .sheet(isPresented: $renaming)
        {
            VStack(alignment: .leading, spacing: 14)
            {
                Text("Rename Project").font(.headline)
                let validation = InspectorNameValidation.required(name)
                InspectorTextField("Project name", text: $name, validation: validation)
                    .disabled(!canRename)
                HStack
                {
                    Spacer()
                    Button("Cancel") { renaming = false }.keyboardShortcut(.cancelAction)
                    Button("Save") { project.setTitle(name); renaming = false }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canRename || validation != nil)
                }
            }
            .padding(20).frame(width: 400)
        }
    }

    @ViewBuilder
    private var actions: some View
    {
        if !project.savedQuery.isEmpty
        {
            Text("Last search: \(project.savedQuery)")
            Divider()
        }
        Button("Rename…") { name = project.title; renaming = true }.disabled(!canRename)
        Button("Delete Project…", role: .destructive) { library.requestProjectDeletion(project.id) }
            .disabled(!library.canDeleteProject(project.id))
    }
}

private struct EarthCardMap: View
{
    let project: EarthProjectViewModel
    let service: EarthProjectThumbnailService
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @State private var finished: EarthProjectThumbnailService.Request?
    @State private var thumbnail: EarthProjectThumbnailService.Thumbnail?

    var body: some View
    {
        GeometryReader
        { proxy in
            if let location = project.cardLocation
            {
                let request = EarthProjectThumbnailService.Request(
                    projectID: project.id, locationID: location.id, area: location.area,
                    size: proxy.size, scale: scale, dark: scheme == .dark
                )
                ZStack
                {
                    if finished != request { ProgressView().controlSize(.small) }
                    else if let thumbnail
                    {
                        Image(nsImage: thumbnail.image).resizable()
                            .overlay(alignment: .topLeading)
                            {
                                Rectangle().stroke(Color.accentColor, lineWidth: 2)
                                    .frame(width: thumbnail.boundary.width, height: thumbnail.boundary.height)
                                    .offset(x: thumbnail.boundary.minX, y: thumbnail.boundary.minY)
                            }
                            .accessibilityLabel("Saved area for \(location.displayTitle)")
                    }
                    else { Label("Map unavailable", systemImage: "map") }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .task(id: request)
                {
                    guard finished != request || thumbnail == nil else { return }
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled else { return }
                    let result = await service.thumbnail(request)
                    guard !Task.isCancelled else { return }
                    thumbnail = result
                    finished = request
                }
            }
            else
            {
                Label("No locations yet", systemImage: "map")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(.secondary)
    }
}
