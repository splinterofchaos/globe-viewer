# The flagpole model

The flag cursor's pole is read from `flagpole.obj` in this folder. Replace
that file to use a pole of your own. A file that does not meet every
requirement below is not used: the app draws its built-in pole instead and
writes the unmet requirement to its log.

## The file

- **Format:** Wavefront OBJ: vertices, vertex normals, faces, loose edges,
  object names and material names are read. Texture coordinates are
  ignored.
- **Materials:** each face is drawn in the base colour (`Kd`) of its
  material, read from `flagpole.mtl` beside the model, which Blender
  writes with it. A material with a specular colour (`Ks`) has a
  highlight, as glossy as its specular exponent (`Ns`) makes it; in
  Blender that is the material's roughness, and the lower the glossier.
  A face with no material is drawn in the built-in pole's colour, matte.
- **Units:** metres.
- **Axes:** Z is up and Y is forward. In Blender's OBJ export dialog that
  is *Forward Axis: Y* and *Up Axis: Z*, with *Scale* 1.
- **Faces:** triangles, quads or n-gons. A face without normals is shaded
  flat.

## Placement

- **The pole stands on the origin.** The shaft's axis is the Z axis.
- **The ground is z = 0.** The model's lowest point, of whichever object,
  is at z = 0, within 1% of the shaft's height. A base plate stands on
  the ground with the shaft on top of it.
- **The halyard's side is +Y.** The truck's arm, the sheave, the cleat
  and the halyard are all on the +Y side of the shaft. The "Halyard (rope), Side"
  setting turns that side about the pole.

## Objects

Names are matched by how they start, whatever the case, so `Pole.001`
is read as `Pole`. Blender writes a space in a name as an underscore: its
"Finial Base" is `Finial_Base` here.

| Object | Required | What it is |
|---|---|---|
| `Pole` | yes | The shaft, round about the Z axis, of any profile: straight, tapered, stepped, with a base plate. |
| `Halyard` | yes | The rope's route, as loose edges with no faces. See below. |
| `Finial_Base` | no | One vertex alone, with no edges or faces: the place of the finial's foot. While the "Finial" setting is on, the app draws its gilded ball standing on this point, sized by the "Finial diameter percentage" setting. Without this object the model has no finial. |
| `Finial_Bolt` | no | What joins the finial to the truck, for a finial that stands off from it. Drawn only while the finial is. |
| any other | no | Drawn as it is: truck, sheave, cleat, base. |

## The halyard's route

The `Halyard` object is a polyline of loose edges: one chain from end to
end with no branches. It may be left open or closed into a loop; both are
read as a loop.

- **Two long spans**, the two falls, each a single edge from the top of
  the pole to the cleat. Every other edge is shorter than half the longer
  fall.
- **The object's first vertex is the halyard's origin**: the upper end of
  the fall that carries the flags, where the halyard leaves the sheave.
  It is the first `v` line under the object's `o` line, which in Blender
  is the vertex with index 0. The order of the edges does not matter. The
  lower end of that fall is where the halyard comes to the cleat. If both
  falls hang from the first vertex, the one farther from the pole's axis
  carries the flags.
- **The other fall returns** from the cleat to the sheave.
- **At most 32 points**, no two neighbours in the same place.
- **The remaining points** say where the rope passes between the falls:
  under and round the cleat at the bottom, over the sheave at the top.

Place each point on the surface of what the rope goes round there: the
sheave's groove, the cleat's horn, the shaft. The points give the bounds
of the rope, not its centre line. The app adds the rope's thickness: it
moves each point out by half the "Halyard (rope), Diameter" setting, away from the
inside of the bend that the route makes there, and clear of the `Pole`
shape.

Both falls are simulated as rope between their two ends, so they hang
and take the wind. The carrying fall is one rope from the origin to the
cleat, and every flag is held on it at a distance along it from the
origin: 0.7 feet of rope above the uppermost flag, which is 5 feet tall,
and 1.05 feet between one flag and the next, each 4 feet tall. A flag is
hoisted and hauled down by
sliding along that rope, to and from the cleat. A fall too short for its
flags holds what would be past the cleat at the cleat.

The returning fall collides with the model itself, every object of it,
face by face. Faces must be wound so that their normals point out of the
solid, as Blender's "Recalculate Outside" leaves them. The carrying fall
collides with the `Pole` as a round shaft of the radius that the `Pole`
has at each height, and the cloth with the `Pole` as a cylinder of the
shaft's radius at the cleat.
