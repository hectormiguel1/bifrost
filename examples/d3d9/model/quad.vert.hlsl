float4 row0 : register(c0);
float4 row1 : register(c1);
float4 row2 : register(c2);
float4 view : register(c3);
struct I { float3 p : POSITION0; float3 n : NORMAL0; };
struct O { float4 p : POSITION0; float3 n : TEXCOORD0; float3 pos : TEXCOORD1; };
O main(I v) {
    O o;
    float3 p = float3(dot(row0.xyz,v.p), dot(row1.xyz,v.p), dot(row2.xyz,v.p));
    o.n = float3(dot(row0.xyz,v.n), dot(row1.xyz,v.n), dot(row2.xyz,v.n));
    o.pos = p;
    float z = p.z * 0.42 + 3.2;
    o.p = float4(p.x * 2.25 / view.x, p.y * 2.25, z - 0.15, z);
    return o;
}
