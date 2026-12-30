// A C entry point for the Delaunay triangulation of the CDT library
// (third_party/CDT), which skeleton.zig calls. CDT is C++ templates; this
// file is what instantiates them for the app. The map baker has an entry
// point of its own for the constrained triangulation (tools/triangulate.cpp).
#include <cstdint>
#include <cstdio>
#include <exception>
#include <vector>

#include "CDT/CDT.h"

// The Delaunay triangulation of `num_points` distinct points: of their
// convex hull, with no constraint edges. `triangles` takes three indices
// into the points per triangle and must have room for 2 * num_points
// triangles, which is more than the 2n - 2 - h a triangulation of n points
// with h of them on the hull has.
// Returns 0 on success. CDT reports two equal points, and anything else it
// cannot triangulate, by an exception; that is -1 here.
extern "C" int32_t delaunay_triangulate(
    const double* xy, // x0, y0, x1, y1, ...
    uint32_t num_points,
    uint32_t* triangles,
    uint32_t* out_num_triangles)
{
    try {
        std::vector<CDT::V2d<double>> vertices(num_points);
        for (uint32_t i = 0; i < num_points; i++) {
            vertices[i] = CDT::V2d<double>(xy[2 * i], xy[2 * i + 1]);
        }
        CDT::Triangulation<double> cdt;
        cdt.insertVertices(vertices);
        // Removes the three vertices CDT starts from and renumbers the
        // rest, so that a vertex's index is its index in `xy` again.
        cdt.eraseSuperTriangle();
        if (cdt.triangles.size() > 2 * static_cast<std::size_t>(num_points)) return -1;

        uint32_t count = 0;
        for (const auto& t : cdt.triangles) {
            for (int corner = 0; corner < 3; corner++) {
                triangles[3 * count + corner] = static_cast<uint32_t>(t.vertices[corner]);
            }
            count++;
        }
        *out_num_triangles = count;
        return 0;
    } catch (const std::exception& e) {
        std::fprintf(stderr, "Delaunay triangulation failed: %s\n", e.what());
        return -1;
    } catch (...) {
        // Nothing may be thrown across the boundary to the caller, which is not C++.
        return -1;
    }
}
