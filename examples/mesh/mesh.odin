package mesh

import "core:math"

FACE_COUNT :: 80
VERTEX_COUNT :: FACE_COUNT * 3
Vertex :: struct {position, normal: [3]f32}
Geometry :: [VERTEX_COUNT]Vertex

// Same four float4 rows for the Vulkan push constants and D3D9 shader registers.
transform :: proc(angle, aspect: f32) -> [16]f32 {
	cy, sy := math.cos(angle), math.sin(angle)
	cx, sx := math.cos(angle * 0.63 + 0.34), math.sin(angle * 0.63 + 0.34)
	return {
		cy, sy*sx, sy*cx, 0,
		0, cx, -sx, 0,
		-sy, cy*sx, cy*cx, 0,
		aspect, 0, 0, 0,
	}
}

@(private)
normalize :: proc(v: [3]f32) -> [3]f32 {
	inv := 1 / math.sqrt(v.x*v.x + v.y*v.y + v.z*v.z)
	return v * inv
}

@(private)
cross :: proc(a, b: [3]f32) -> [3]f32 {
	return {a.y*b.z - a.z*b.y, a.z*b.x - a.x*b.z, a.x*b.y - a.y*b.x}
}

@(private)
triangle :: proc(vertices: ^Geometry, offset: ^int, a, b, c: [3]f32) {
	n := normalize(cross(b - a, c - a))
	vertices^[offset^] = {a, n}
	vertices^[offset^ + 1] = {b, n}
	vertices^[offset^ + 2] = {c, n}
	offset^ += 3
}

make_geometry :: proc(vertices: ^Geometry) {
	phi: f32 = 1.61803398875
	points := [12][3]f32{
		{-1, phi, 0}, {1, phi, 0}, {-1, -phi, 0}, {1, -phi, 0},
		{0, -1, phi}, {0, 1, phi}, {0, -1, -phi}, {0, 1, -phi},
		{phi, 0, -1}, {phi, 0, 1}, {-phi, 0, -1}, {-phi, 0, 1},
	}
	for &p in points do p = normalize(p)
	faces := [20][3]int{
		{0,11,5}, {0,5,1}, {0,1,7}, {0,7,10}, {0,10,11},
		{1,5,9}, {5,11,4}, {11,10,2}, {10,7,6}, {7,1,8},
		{3,9,4}, {3,4,2}, {3,2,6}, {3,6,8}, {3,8,9},
		{4,9,5}, {2,4,11}, {6,2,10}, {8,6,7}, {9,8,1},
	}
	offset := 0
	for face in faces {
		a, b, c := points[face[0]], points[face[1]], points[face[2]]
		ab, bc, ca := normalize(a+b), normalize(b+c), normalize(c+a)
		triangle(vertices, &offset, a, ab, ca)
		triangle(vertices, &offset, b, bc, ab)
		triangle(vertices, &offset, c, ca, bc)
		triangle(vertices, &offset, ab, bc, ca)
	}
	assert(offset == VERTEX_COUNT)
}
