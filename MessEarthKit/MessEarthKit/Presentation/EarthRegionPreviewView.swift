import SwiftUI

/// A single region scene; prepared part counts and selection stay internal.
struct EarthRegionPreviewView: View
{
    let viewModel: EarthRegionPreviewViewModel

    var body: some View
    {
        VStack(spacing: 0)
        {
            if viewModel.isLoading || !viewModel.hasPreview || viewModel.appearanceNotice != nil || viewModel.errorMessage != nil
            {
                status
                Divider()
            }
            viewport
            Divider()
            VStack(alignment: .leading, spacing: 4)
            {
                Text("Drag to orbit · Shift-drag to pan · Scroll to zoom").foregroundStyle(.secondary)
                if !viewModel.attribution.isEmpty { Text(viewModel.attribution).textSelection(.enabled) }
            }
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
        .toolbar
        {
            ToolbarItem(placement: .primaryAction)
            {
                Button("Reset View", action: viewModel.resetCamera).disabled(!viewModel.hasPreview)
            }
        }
    }

    private var status: some View
    {
        VStack(alignment: .leading, spacing: 6)
        {
            if viewModel.isLoading { ProgressView(viewModel.status).controlSize(.small) }
            else if !viewModel.hasPreview { Text(viewModel.status).foregroundStyle(.secondary) }
            if let notice = viewModel.appearanceNotice { Text(notice).foregroundStyle(.orange) }
            if let error = viewModel.errorMessage { EarthErrorMessage(error) }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    @ViewBuilder
    private var viewport: some View
    {
        if viewModel.hasPreview, let renderer = viewModel.renderer
        {
            EarthPreviewView(renderer: renderer, revision: viewModel.revision, allowsPanning: true)
                .id(ObjectIdentifier(renderer))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        else
        {
            ContentUnavailableView(viewModel.isLoading ? "Preparing Preview" : "Preview Unavailable", systemImage: "globe.americas")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
