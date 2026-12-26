// A C entry point for the CDT library (constrained Delaunay triangulation),
// so the Zig baker can call it. This is the only C++ in the project, and it is
// only used by the offline baking tool, never by the app.
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <exception>
#include <vector>

#include "CDT/CDT.h"

static std::vector<double> result_xy;
static std::vector<uint32_t> result_triangles;

// Triangulates the area enclosed by `edges` (closed outlines; outlines inside
// outlines are holes). Loose points inside the area become mesh vertices too.
// Returns 0 on success; fetch the mesh with triangulate_result().
extern "C" int32_t triangulate(
    const double* xy, // x0, y0, x1, y1, ...
    uint32_t num_points,
    const uint32_t* edges, // pairs of point indices
    uint32_t num_edges,
    uint32_t* out_num_vertices,
    uint32_t* out_num_triangles)
{
    try {
        std::vector<CDT::V2d<double>> vertices(num_points);
        for (uint32_t i = 0; i < num_points; i++) {
            vertices[i] = CDT::V2d<double>(xy[2 * i], xy[2 * i + 1]);
        }
        std::vector<CDT::Edge> constraints;
        constraints.reserve(num_edges);
        for (uint32_t i = 0; i < num_edges; i++) {
            constraints.emplace_back(edges[2 * i], edges[2 * i + 1]);
        }

        // Outlines may touch themselves or each other; CDT wants unique points.
        CDT::RemoveDuplicatesAndRemapEdges(vertices, constraints);
        constraints.erase(
            std::remove_if(
                constraints.begin(), constraints.end(),
                [](const CDT::Edge& e) { return e.v1() == e.v2(); }),
            constraints.end());

        CDT::Triangulation<double> cdt(
            CDT::VertexInsertionOrder::Auto,
            CDT::IntersectingConstraintEdges::TryResolve,
            0.0);
        cdt.insertVertices(vertices);
        cdt.insertEdges(constraints);
        cdt.eraseOuterTrianglesAndHoles();

        result_xy.clear();
        for (const auto& v : cdt.vertices) {
            result_xy.push_back(v.x);
            result_xy.push_back(v.y);
        }
        result_triangles.clear();
        for (const auto& t : cdt.triangles) {
            for (int corner = 0; corner < 3; corner++) {
                result_triangles.push_back(static_cast<uint32_t>(t.vertices[corner]));
            }
        }
        *out_num_vertices = static_cast<uint32_t>(cdt.vertices.size());
        *out_num_triangles = static_cast<uint32_t>(cdt.triangles.size());
        return 0;
    } catch (const std::exception& e) {
        std::fprintf(stderr, "triangulation failed: %s\n", e.what());
        return -1;
    }
}

// Copies out the mesh produced by the last successful triangulate() call.
extern "C" void triangulate_result(double* xy, uint32_t* triangles)
{
    std::copy(result_xy.begin(), result_xy.end(), xy);
    std::copy(result_triangles.begin(), result_triangles.end(), triangles);
}
