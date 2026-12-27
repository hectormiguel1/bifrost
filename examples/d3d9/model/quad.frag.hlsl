float4 main(float3 n : TEXCOORD0, float3 p : TEXCOORD1) : COLOR0 {
    n = normalize(n);
    float key = saturate(dot(n, normalize(float3(-0.45, 0.7, -1.0))));
    float fill = saturate(dot(n, normalize(float3(0.8, -0.15, -0.7))));
    float rim = pow(1.0 - saturate(abs(n.z)), 2.5);
    float3 base = lerp(float3(0.025, 0.17, 0.30), float3(0.04, 0.64, 0.67), saturate(p.y * 0.5 + 0.5));
    float3 c = base * (0.28 + 0.82 * key) + float3(0.12, 0.25, 0.47) * fill * 0.38 + float3(0.08, 0.48, 0.65) * rim * 0.42;
    return float4(saturate(c), 1.0);
}
