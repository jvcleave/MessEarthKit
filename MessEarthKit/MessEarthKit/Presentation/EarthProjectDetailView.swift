import SwiftUI

struct EarthProjectDetailView: View
{
    let project: EarthProjectViewModel
    let library: EarthProjectLibraryViewModel

    @State private var layout = EarthWorkspaceLayout.wide
    @State private var narrowInspector = false
    @State private var chooser = false
    private var workspace: EarthProjectWorkspaceState { project.workspace }

    private var inspector: Binding<Bool>
    {
        Binding(get: { layout == .wide ? workspace.showsInspector : narrowInspector }, set: { value in
            if layout == .wide { workspace.showsInspector = value }
            else
            {
                if value { chooser = false }
                narrowInspector = value
            }
        })
    }

    private var showsNavigator: Bool
    {
        layout == .wide ? workspace.showsNavigator : layout == .paired && !narrowInspector
    }

    private func toggleNavigator()
    {
        switch layout
        {
            case .wide: workspace.showsNavigator.toggle()
            case .paired: narrowInspector.toggle()
            case .compact: chooser.toggle()
        }
    }

    private func filterLocations()
    {
        if !showsNavigator { toggleNavigator() }
        workspace.filterRequest &+= 1
    }

    private var navigator: some View
    {
        VStack(alignment: .leading, spacing: 0)
        {
            InspectorTextField("Project name", text: Binding(get: { project.title }, set: project.setTitle), prompt: "Untitled Project", validation: project.titleValidation)
                .disabled(project.isBusy).padding()
            EarthLocationNavigator(project: project, library: library)
            Divider()
            Button("Add Location", systemImage: "plus", action: project.addLocation)
                .disabled(!library.canStartWork || !project.canAddLocation)
                .padding()
        }
    }

    var body: some View
    {
        GeometryReader
        { size in
            let available = max(0, size.size.width - 402)
            let right = layout != .compact && inspector.wrappedValue
            let navigatorMax = min(340, available - (right ? 340 : 0))
            let leftWidth = showsNavigator ? min(workspace.navigatorWidth, max(200, navigatorMax)) : 0
            let inspectorMax = max(340, min(500, available - leftWidth))
            HStack(spacing: 0)
            {
                if showsNavigator
                {
                    navigator.frame(width: leftWidth)
                    EarthPaneDivider(workspace: workspace, width: leftWidth, maximum: max(200, navigatorMax), inspector: false)
                }
                VStack(spacing: 0)
                {
                    EarthProjectMapView(project: project, library: library)
                    projectMessages
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if right
                {
                    let width = min(workspace.inspectorWidth, inspectorMax)
                    EarthPaneDivider(workspace: workspace, width: width, maximum: inspectorMax, inspector: true)
                    EarthSelectionInspector(project: project, library: library).frame(width: width)
                }
            }
        }
        .onGeometryChange(for: EarthWorkspaceLayout.self) { EarthWorkspaceLayout(width: $0.size.width) } action: {
            layout = $0
            chooser = false
            narrowInspector = false
        }
        .onChange(of: library.path)
        {
            if library.path.last != .project(project.id) { narrowInspector = false; chooser = false }
        }
        .onChange(of: workspace.inspectorRequest) { inspector.wrappedValue = true }
        .onChange(of: workspace.selection)
        {
            if layout == .compact { chooser = false; narrowInspector = workspace.selection != nil }
        }
        .focusedSceneValue(\.earthFilter, EarthMenuAction(perform: filterLocations))
        .focusedSceneValue(\.earthInspector, library.path.last == .project(project.id) ? inspector : nil)
        .sheet(isPresented: Binding(get: { layout == .compact && narrowInspector }, set: { if !$0 { narrowInspector = false } }))
        {
            VStack
            {
                EarthSelectionInspector(project: project, library: library)
                Button("Done") { narrowInspector = false }.keyboardShortcut(.cancelAction).padding()
            }
            .frame(width: 460, height: 480)
            .safeAreaInset(edge: .bottom) { EarthShareStatus(sharing: library.sharing) }
        }
        .background { EarthWindowCloseGuard(project: project).frame(width: 0, height: 0) }
        .task { await project.refreshCaptureStatuses() }
        .navigationTitle(project.displayTitle)
        .toolbar
        {
            ToolbarItem(placement: .navigation)
            {
                Button("Locations", systemImage: "sidebar.left", action: toggleNavigator)
                    .popover(isPresented: $chooser) { navigator.frame(width: 300, height: 420) }
            }
            if project.isSaving { ToolbarItem { ProgressView().controlSize(.small) } }
            ToolbarItem { EarthActivityButton(library: library) }
            ToolbarItem { Button(library.exportQueue.buttonTitle, action: library.showExportQueue) }
            ToolbarItem { Button("Settings", systemImage: "gearshape", action: library.showSettings) }
            ToolbarItem
            {
                Button("Refresh Project", systemImage: "arrow.clockwise") { library.refreshProject(project.id) }
                    .disabled(!library.canStartWork || project.isBusy || project.hasAreaDraft)
            }
            ToolbarItem
            {
                Button("Toggle Inspector", systemImage: "sidebar.right") { inspector.wrappedValue.toggle() }
            }
        }
    }

    @ViewBuilder
    private var projectMessages: some View
    {
        if project.phase != .idle, project.operationCaptureID == nil
        {
            HStack
            {
                ProgressView(project.progressText).controlSize(.small)
                if project.phase != .deleting { Button("Cancel", action: project.pause) }
            }.padding()
        }
        if project.operationCaptureID == nil, let error = project.jobError
        { EarthErrorMessage(error).padding() }
        if let error = project.persistenceError
        {
            HStack
            {
                EarthErrorMessage(error)
                Button("Retry Save", action: project.retrySave)
            }.padding()
        }
        if project.hasAreaDraft, !inspector.wrappedValue
        {
            Button("Show Area Details") { inspector.wrappedValue = true }.padding()
        }
    }
}

/// Keep the map in one stable position in the view tree. Only explicit divider
/// moves change the stored preference, never a window's temporary width.
private struct EarthPaneDivider: View
{
    let workspace: EarthProjectWorkspaceState
    let width: CGFloat
    let maximum: CGFloat
    let inspector: Bool
    @State private var initial: CGFloat?

    var body: some View
    {
        Divider()
            .overlay
            {
                Color.clear.frame(width: 9).contentShape(Rectangle())
                    .onHover { inside in
                        if inside { NSCursor.resizeLeftRight.push() }
                        else { NSCursor.pop() }
                    }
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            if initial == nil { initial = width }
                            resize((initial ?? width) + (inspector ? -1 : 1) * value.translation.width)
                        }
                        .onEnded { _ in initial = nil })
            }
            .zIndex(1)
            .accessibilityElement()
            .accessibilityLabel(inspector ? "Inspector width" : "Locations width")
            .accessibilityValue("\(Int(width)) points")
            .accessibilityAdjustableAction { resize(width + ($0 == .increment ? 10 : -10)) }
    }

    private func resize(_ value: CGFloat)
    {
        workspace.setWidth(min(maximum, max(inspector ? 340 : 200, value.rounded())), inspector: inspector)
    }
}
