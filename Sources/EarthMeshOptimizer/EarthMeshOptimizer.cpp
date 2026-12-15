#include "EarthMeshOptimizer.h"
#include "vendor/meshoptimizer.h"
#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <utility>
#include <vector>

// Count directed edges by position, across UV splits. The native border
// classifier accepts any opposite edge, even if several faces share it.
// A surplus in either direction is still an open edge for this page.
static void lockOpenEdges(const std::vector<EMOVertex>& vertices,
    const std::vector<unsigned int>& indices, std::vector<unsigned char>& locks)
{
    std::vector<unsigned int> position(vertices.size());
    meshopt_generatePositionRemap(position.data(), vertices[0].position, vertices.size(), sizeof(EMOVertex));
    std::vector<std::pair<uint64_t, int>> edges;
    edges.reserve(indices.size());
    for (size_t i = 0; i < indices.size(); i += 3) {
        for (size_t j = 0; j < 3; ++j) {
            unsigned int a = position[indices[i + j]];
            unsigned int b = position[indices[i + (j + 1) % 3]];
            if (a == b) continue;
            uint64_t key = (uint64_t(std::min(a, b)) << 32) | std::max(a, b);
            edges.emplace_back(key, a < b ? 1 : -1);
        }
    }
    std::sort(edges.begin(), edges.end());
    for (size_t i = 0; i < edges.size();) {
        uint64_t key = edges[i].first;
        int64_t balance = 0;
        while (i < edges.size() && edges[i].first == key)
            balance += edges[i++].second;
        if (balance != 0) {
            locks[key >> 32] = meshopt_SimplifyVertex_Lock;
            locks[uint32_t(key)] = meshopt_SimplifyVertex_Lock;
        }
    }
}

EMOResult EMOOptimize(const EMOVertex *vertices, size_t vertexCount,
    const uint32_t *indices, size_t indexCount, float fraction,
    float error, int preservesTriangleOrder, int overviewCopy)
{
    EMOResult result = {};
    if (!vertices || !indices || !vertexCount || !indexCount || indexCount % 3
        || !std::isfinite(fraction) || fraction <= 0 || fraction > 1
        || !std::isfinite(error) || error < 0) { result.status = 1; return result; }
    for (size_t i = 0; i < indexCount; ++i)
        if (indices[i] >= vertexCount) { result.status = 1; return result; }
    try {
        std::vector<unsigned int> remap(vertexCount);
        size_t unique = meshopt_generateVertexRemap(remap.data(), indices, indexCount,
            vertices, vertexCount, sizeof(EMOVertex));
        std::vector<EMOVertex> compact(unique);
        std::vector<unsigned int> topology(indexCount);
        meshopt_remapVertexBuffer(compact.data(), vertices, vertexCount, sizeof(EMOVertex), remap.data());
        meshopt_remapIndexBuffer(topology.data(), indices, indexCount, remap.data());
        // Alpha-blended meshes keep their authored triangle order and topology.
        if (!preservesTriangleOrder && fraction < 1 && error > 0) {
            size_t target = std::max(size_t(3), size_t(double(indexCount / 3) * fraction) * 3);
            std::vector<unsigned int> simplified(indexCount);
            const float uvWeight = overviewCopy == 1 ? 0.25f : 10.f;
            const float weights[9] = {1, 1, 1, uvWeight, uvWeight, 1, 1, 1, 1};
            unsigned int flags = meshopt_SimplifyLockBorder | meshopt_SimplifyErrorAbsolute;
            std::vector<unsigned char> locks;
            if (overviewCopy) {
                // Only the independent preview permits crossing UV seams.
                // City levels share the native boundaries and texture islands.
                if (overviewCopy == 1) flags |= meshopt_SimplifyPermissive;
                locks.resize(unique, 0);
                lockOpenEdges(compact, topology, locks);
                for (int axis = 0; axis < 3; ++axis) {
                    size_t lo = 0, hi = 0;
                    for (size_t v = 1; v < unique; ++v) {
                        if (compact[v].position[axis] < compact[lo].position[axis]) lo = v;
                        if (compact[v].position[axis] > compact[hi].position[axis]) hi = v;
                    }
                    // An immobile point can still lose every incident face.
                    // Keep one complete triangle for each extreme so vertex
                    // fetch compaction cannot drop a roof or thin spire.
                    for (size_t extreme : {lo, hi}) {
                        auto corner = std::find(topology.begin(), topology.end(), extreme);
                        if (corner == topology.end()) { result.status = 1; return result; }
                        size_t start = size_t(corner - topology.begin()) / 3 * 3;
                        for (size_t i = start; i < start + 3; ++i)
                            locks[topology[i]] = meshopt_SimplifyVertex_Lock;
                    }
                }
            }
            size_t count = meshopt_simplifyWithAttributes(simplified.data(), topology.data(),
                topology.size(), compact[0].position, compact.size(), sizeof(EMOVertex),
                compact[0].normal, sizeof(EMOVertex), weights, 9, locks.empty() ? nullptr : locks.data(),
                target, error, flags, &result.errorMeters);
            if (count >= 3) { simplified.resize(count); topology.swap(simplified); }
            // Edge collapse can leave distinct but exactly collinear vertices.
            // Test delivered positions in Double, without an area threshold,
            // so tiny valid faces survive and consumers can generate normals.
            size_t write = 0;
            for (size_t i = 0; i < topology.size(); i += 3) {
                const float *a = compact[topology[i]].position;
                const float *b = compact[topology[i + 1]].position;
                const float *c = compact[topology[i + 2]].position;
                double ab[3], ac[3];
                for (int axis = 0; axis < 3; ++axis) {
                    ab[axis] = double(b[axis]) - double(a[axis]);
                    ac[axis] = double(c[axis]) - double(a[axis]);
                }
                if (ab[1] * ac[2] == ab[2] * ac[1]
                    && ab[2] * ac[0] == ab[0] * ac[2]
                    && ab[0] * ac[1] == ab[1] * ac[0]) continue;
                for (size_t corner = 0; corner < 3; ++corner)
                    topology[write++] = topology[i + corner];
            }
            topology.resize(write);
            if (topology.empty()) { result.status = 1; return result; }
        }
        if (!preservesTriangleOrder)
            meshopt_optimizeVertexCache(topology.data(), topology.data(), topology.size(), compact.size());
        std::vector<EMOVertex> fetched(compact.size());
        size_t used = meshopt_optimizeVertexFetch(fetched.data(), topology.data(), topology.size(),
            compact.data(), compact.size(), sizeof(EMOVertex));
        result.vertices = static_cast<EMOVertex *>(std::malloc(used * sizeof(EMOVertex)));
        result.indices = static_cast<uint32_t *>(std::malloc(topology.size() * sizeof(uint32_t)));
        if (!result.vertices || !result.indices) { EMORelease(result); return {nullptr, nullptr, 0, 0, 0, 2}; }
        std::memcpy(result.vertices, fetched.data(), used * sizeof(EMOVertex));
        std::memcpy(result.indices, topology.data(), topology.size() * sizeof(uint32_t));
        result.vertexCount = used; result.indexCount = topology.size();
        return result;
    } catch (...) { EMORelease(result); return {nullptr, nullptr, 0, 0, 0, 2}; }
}

void EMORelease(EMOResult result) { std::free(result.vertices); std::free(result.indices); }
