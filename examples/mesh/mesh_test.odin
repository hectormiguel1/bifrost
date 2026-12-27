package mesh

import "core:testing"

@(test)
geometry_and_shared_transform :: proc(t: ^testing.T) {
	vertices: Geometry
	make_geometry(&vertices)
	for vertex, i in vertices {
		p, n := vertex.position, vertex.normal
		testing.expect(t, abs(p.x*p.x + p.y*p.y + p.z*p.z - 1) < 0.00001)
		testing.expect(t, abs(n.x*n.x + n.y*n.y + n.z*n.z - 1) < 0.00001)
		testing.expect(t, p.x*n.x + p.y*n.y + p.z*n.z > 0)
		testing.expect_value(t, n, vertices[i - i%3].normal)
	}
	rows := transform(0, 1.6)
	testing.expect_value(t, rows[0], f32(1))
	testing.expect_value(t, rows[12], f32(1.6))
	testing.expect(t, rows != transform(1, 1.6))
}
