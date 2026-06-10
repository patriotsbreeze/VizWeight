#include <metal_stdlib>
using namespace metal;

struct VertexIn {
    float3 position [[attribute(0)]];
    float3 color    [[attribute(1)]];
};

struct VertexOut {
    float4 position [[position]];
    float3 color;
    float  pointSize [[point_size]];
};

vertex VertexOut pointCloudVertex(
    VertexIn in [[stage_in]],
    constant float4x4 &mvp [[buffer(1)]]
) {
    VertexOut out;
    out.position = mvp * float4(in.position, 1.0);
    out.color = in.color;
    out.pointSize = 3.0;
    return out;
}

fragment float4 pointCloudFragment(
    VertexOut in [[stage_in]],
    float2 pointCoord [[point_coord]]
) {
    float2 centered = pointCoord - float2(0.5);
    float dist = length(centered);
    if (dist > 0.5) discard_fragment();

    float alpha = 1.0 - smoothstep(0.3, 0.5, dist);
    return float4(in.color, alpha * 0.9);
}
