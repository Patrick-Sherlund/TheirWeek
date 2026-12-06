#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>

using namespace metal;

// Test the paper's original edges in material coordinates. The two bottom
// corners stay rounded even as the back of the page turns towards the reader.
static float edgeDistance(float2 point, float2 size, float leftRadius, float rightRadius) {
    float2 edges = min(point, size - point);
    float cornerRadius = point.x < size.x * 0.5 ? leftRadius : rightRadius;
    float2 corner = cornerRadius - float2(edges.x, size.y - point.y);
    return all(corner > 0.0) ? cornerRadius - length(corner) : min(edges.x, edges.y);
}

// At zero the turning sheet lies flat. At one it has entirely left the surface.
[[ stitchable ]] half4 calendarPagePeel(float2 position, SwiftUI::Layer page, float4 bounds,
                                        float progress, float dark, half4 paper, float bottomRadius, float weekMaterial) {
    if (progress <= 0.0) return page.sample(position);
    if (progress >= 1.0) return half4(0.0h);

    const float pi = 3.14159265;
    const float2 normal = normalize(float2(1.0, 0.66));
    const float2 size = bounds.zw;
    const float2 point = position - bounds.xy;
    // The short Week sheet lifts into a more upright flap. Keep a broad curve
    // on that strip while the taller Month grid wraps fully over its cylinder.
    const float shallow = weekMaterial * smoothstep(1.5, 2.8, size.x / size.y);
    const float radius = mix(0.093, 0.19, shallow) * min(size.x, size.y);
    const float wrapAngle = mix(pi, 2.215, shallow);
    const float leftRadius = min(bottomRadius, min(size.x, size.y) * 0.5);
    const float rightRadius = max(leftRadius, radius * 0.38 * smoothstep(0.0, 0.14, progress));
    const float shadowWidth = radius * 0.60;
    const float crease = mix(dot(size, normal), -radius - shadowWidth - 1.0, progress);
    const float distance = dot(point, normal) - crease;
    const float2 axis = point - distance * normal;

    // A circular cross-section projects material angle θ to radius * sin(θ).
    // The two inverse solutions address the front face and the nearer reverse face.
    float frontAngle = asin(clamp(distance / radius, 0.0, 1.0));
    float2 frontSource = distance <= 0.0 ? point : axis + normal * (radius * frontAngle);
    float backTangent = radius * sin(wrapAngle);
    float backLength = distance <= backTangent
        ? radius * wrapAngle + (distance - backTangent) / cos(wrapAngle)
        : radius * (pi - frontAngle);
    float2 backSource = axis + normal * backLength;
    float2 rimSource = axis + normal * (radius * pi * 0.5);

    const float antialias = 0.4;
    float backBoundary = edgeDistance(backSource, size, leftRadius, rightRadius);
    float foldedShadow = 1.0 - smoothstep(0.0, radius * 0.32, -backBoundary);
    // Most of the source is still flat. Sample it directly, including the small
    // contact shadow where the lifted corner lies over the face of the sheet.
    if (distance <= 0.0 && backBoundary <= -antialias) {
        half4 flat = page.sample(position);
        flat.rgb *= half(1.0 - 0.16 * foldedShadow);
        return flat;
    }

    // Only the narrow strip beyond the curved silhouette receives a cast shadow.
    half4 below = half4(0.0h);
    if (distance > radius - antialias && distance < radius + shadowWidth) {
        float shadow = (1.0 - smoothstep(radius, radius + shadowWidth, distance))
            * smoothstep(-shadowWidth, 0.0, edgeDistance(rimSource, size, leftRadius, rightRadius));
        below.a = half(shadow * mix(0.26, 0.38, dark));
    }
    if (distance >= radius + antialias) return below;

    float frontCoverage = smoothstep(-antialias, antialias, edgeDistance(frontSource, size, leftRadius, rightRadius));
    float backCoverage = smoothstep(-antialias, antialias, backBoundary);
    float silhouette = 1.0 - smoothstep(radius - antialias, radius + antialias, distance);

    half4 front = page.sample(bounds.xy + clamp(frontSource, float2(0.0), size));
    float frontLight = 1.0 - 0.20 * (1.0 - cos(frontAngle)) - 0.16 * foldedShadow;
    front.rgb *= half(frontLight);
    front *= half(frontCoverage);

    // The reverse side carries a trace of the mirrored ink. A broad satin highlight
    // turns with its normal and a narrow rim catches the light at grazing angles.
    half4 ink = page.sample(bounds.xy + clamp(backSource, float2(0.0), size));
    float facing = sin(frontAngle);
    half3 stock = mix(paper.rgb, half3(1.0h), half(0.055 * dark));
    half3 reverse = mix(stock, ink.rgb, half(mix(0.052, 0.037, dark)));
    reverse *= half(1.0 - 0.21 * sin(pi * facing));
    reverse = mix(reverse, half3(1.0h), half((0.08 + 0.08 * dark) * facing * facing));
    float cutEdge = 1.0 - smoothstep(0.0, 0.75, backBoundary);
    reverse = mix(reverse, half3(1.0h), half(shallow * cutEdge * 0.11));
    half sourceAlpha = bottomRadius > 0.0 ? ink.a : 1.0h;
    half4 back = half4(reverse, 1.0h) * (half(backCoverage) * sourceAlpha);

    half4 sheet = (back + front * (1.0h - back.a)) * half(silhouette);
    return sheet + below * (1.0h - sheet.a);
}
