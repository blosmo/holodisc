/// Metal Shading Language source for the BD-R optical bench, compiled at
/// runtime with `MTLDevice.makeLibrary(source:options:)`.
///
/// Per fragment: local radial/tangential basis (r̂, θ̂) on the disc, the
/// in-plane momentum transfer Δu∥ = V∥ + L∥, and for 16 wavelengths the
/// tangential carrier orders m = ±1 (λ = m Δu·θ̂ Λt) plus the radial track
/// orders (λ = |Δu·r̂| Λr). Light inside the 1 ≤ |u∥| < n window never reaches
/// the eye, leaving the TIR dark field near #020306. Colour science mirrors
/// `BDOptics.swift` (Wyman–Sloan–Shirley CIE 1931 fit, XYZ → linear sRGB).
/// The disc lies in the XY plane (mm), +Z toward the viewer.
public enum DiscMetalShaderSource {
    public static let discVertex = "disc_vertex"
    public static let discFragment = "disc_fragment"
    public static let meshVertex = "mesh_vertex"
    public static let meshFragment = "mesh_fragment"

    public static let source = #"""
#include <metal_stdlib>
using namespace metal;

struct DiscUniforms {
    float4x4 viewProj;
    float4x4 discModel;
    float4 cameraPos;   // xyz
    float4 lightPos;    // xyz
    float4 field;       // rMin, rMax, trackPitchUm, periodScale
    float4 flags;       // twin, dvd, darkPeriodUm, time
    float4 media;       // rMin, rMax, active, overlayLift
    float4 overlay;     // overlay alpha, flat picture, unused…
};

struct DiscOut {
    float4 position [[position]];
    float3 world;
    float2 local;
};

constant float PI = 3.14159265359;
constant float INNER = 24.0;
constant float OUTER = 58.0;
constant float RIM = 60.0;
constant float HUB = 7.5;
constant float CLAMP_R = 16.5;

vertex DiscOut disc_vertex(uint vid [[vertex_id]], constant DiscUniforms &u [[buffer(1)]]) {
    float2 corners[6] = { float2(-1,-1), float2(1,-1), float2(1,1), float2(-1,-1), float2(1,1), float2(-1,1) };
    float2 local = corners[vid] * RIM;
    float4 world = u.discModel * float4(local, 0.0, 1.0);
    DiscOut o;
    o.position = u.viewProj * world;
    o.world = world.xyz;
    o.local = local;
    return o;
}

static float lobe(float x, float mu, float s1, float s2) {
    float t = (x - mu) / (x < mu ? s1 : s2);
    return exp(-0.5 * t * t);
}

static float3 cmf(float nm) {
    float x = 1.056 * lobe(nm, 599.8, 37.9, 31.0) + 0.362 * lobe(nm, 442.0, 16.0, 26.7) - 0.065 * lobe(nm, 501.1, 20.4, 26.2);
    float y = 0.821 * lobe(nm, 568.8, 46.9, 40.5) + 0.286 * lobe(nm, 530.9, 16.3, 31.1);
    float z = 1.217 * lobe(nm, 437.0, 11.8, 36.0) + 0.681 * lobe(nm, 459.0, 26.0, 13.8);
    return float3(x, y, z);
}

static float3 xyzToRgb(float3 c) {
    return float3(
        3.2406 * c.x - 1.5372 * c.y - 0.4986 * c.z,
       -0.9689 * c.x + 1.8758 * c.y + 0.0415 * c.z,
        0.0557 * c.x - 0.2040 * c.y + 1.0570 * c.z);
}

fragment float4 disc_fragment(DiscOut in [[stage_in]],
                              constant DiscUniforms &u [[buffer(1)]],
                              texture2d<float> fieldTex [[texture(0)]],
                              sampler fieldSampler [[sampler(0)]]) {
    float r = length(in.local);
    if (r < HUB || r > RIM) discard_fragment();

    // Work in the disc's own frame so spin and tilt both move the grating.
    float3x3 R = float3x3(u.discModel[0].xyz, u.discModel[1].xyz, u.discModel[2].xyz);
    float3x3 Rt = transpose(R);
    float3 L = Rt * normalize(u.lightPos.xyz - in.world);
    float3 V = Rt * normalize(u.cameraPos.xyz - in.world);
    float3 N = float3(0.0, 0.0, 1.0);

    float2 rHat = normalize(in.local + float2(1e-5));
    float2 tHat = float2(-rHat.y, rHat.x);
    float2 du = V.xy + L.xy;
    float dr = dot(du, rHat);
    float dt = dot(du, tHat);

    float fres = pow(1.0 - max(dot(N, V), 0.0), 5.0);
    float3 base = float3(0.006, 0.008, 0.014) + float3(0.04, 0.055, 0.08) * fres;
    float3 H = normalize(L + V);
    float spec = pow(max(dot(N, H), 0.0), 420.0);
    float3 color = base + float3(0.55, 0.62, 0.72) * spec * 0.35;

    float rMin = u.field.x, rMax = u.field.y;
    float trackPitch = u.field.z, periodScale = u.field.w;
    float twin = u.flags.x, dvd = u.flags.y, darkPeriod = u.flags.z;

    if (r >= INNER && r <= OUTER) {
        float theta = atan2(in.local.y, in.local.x);
        float fu = fract(theta / (2.0 * PI) + 1.0);
        float fv = clamp((r - rMin) / max(rMax - rMin, 1e-3), 0.0, 1.0);
        float4 cell = fieldTex.sample(fieldSampler, float2(fu, fv));
        bool inMedia = u.media.z > 0.5 && r >= u.media.x && r <= u.media.y;
        if (inMedia) {
            // Real data band: satin dye sheen with a faint iridescent sweep.
            float3 satin = float3(0.030, 0.034, 0.042) + float3(0.10, 0.11, 0.13) * spec;
            float sweep = 0.5 + 0.5 * sin(theta * 3.0 + dot(du, float2(4.0, 3.0)) * 6.0);
            float3 iri = max(xyzToRgb(cmf(420.0 + 260.0 * sweep)), 0.0) * 0.05 * (0.4 + fres);
            float trackGlow = exp(-pow((abs(dr) - 0.405 / mix(trackPitch, 0.74, dvd)) / 0.12, 2.0));
            color = satin + iri + float3(0.10, 0.12, 0.16) * trackGlow * mix(0.25, 1.0, dvd);
            float edge = min(abs(r - u.media.x), abs(r - u.media.y));
            color += float3(0.22, 0.74, 0.97) * 0.35 * (1.0 - smoothstep(0.0, 0.35, edge));
        } else {
            float inField = step(rMin, r) * step(r, rMax);
            float amp = mix(0.06, 1.0, cell.r) * inField + 0.06 * (1.0 - inField);
            float period = mix(darkPeriod, 0.25 + cell.g * 1.2, step(0.04, cell.r) * inField) * periodScale;

            float3 plusXYZ = float3(0.0), minusXYZ = float3(0.0), trackXYZ = float3(0.0);
            float glint = exp(-pow(dr / 0.09, 2.0));
            float pitch = mix(trackPitch, 0.74, dvd);
            for (int i = 0; i < 16; i++) {
                float lambda = 0.40 + 0.02 * float(i);
                float3 c = cmf(lambda * 1000.0);
                float g = lambda / period;
                plusXYZ += c * exp(-pow((dt - g) / 0.035, 2.0));
                minusXYZ += c * exp(-pow((dt + g) / 0.035, 2.0));
                float gr = lambda / pitch;
                trackXYZ += c * exp(-pow((abs(dr) - gr) / 0.03, 2.0)) * exp(-pow(dt / 0.14, 2.0));
            }
            plusXYZ *= glint * amp / 3.0;
            minusXYZ *= glint * amp / 3.0;
            trackXYZ *= mix(0.25, 1.1, dvd) / 4.0;

            float3 plusRgb = max(xyzToRgb(plusXYZ), 0.0);
            float3 minusRgb = max(xyzToRgb(minusXYZ), 0.0);
            float3 trackRgb = max(xyzToRgb(trackXYZ), 0.0);
            if (twin > 0.5) {
                float pl = dot(plusRgb, float3(0.3, 0.6, 0.1));
                float ml = dot(minusRgb, float3(0.3, 0.6, 0.1));
                plusRgb = mix(plusRgb, float3(0.22, 0.74, 0.97) * pl * 1.6, 0.65);
                minusRgb = mix(minusRgb, float3(0.96, 0.31, 0.71) * ml * 1.6, 0.65);
            }
            float3 tirBlack = float3(0.0078, 0.0118, 0.0235);
            // Subtle ambient satin scatter on burned grating cells (matching real BD-R
            // phase-change dye contrast in room light) so artwork stays faintly legible
            // outside the narrow rainbow diffraction angle without faking spectral color.
            float etched = pow(clamp(cell.r, 0.0, 1.0), 0.75) * inField;
            float3 etchedSheen = float3(0.028, 0.036, 0.048) * etched * (0.65 + 0.35 * max(dot(N, V), 0.0));
            if (u.overlay.y > 0.5) {
                // A flat picture on a CD: matte bright areas, seen from every side, without a carrier's colours.
                etchedSheen = float3(0.60, 0.66, 0.74) * pow(clamp(cell.r, 0.0, 1.0), 2.2) * inField;
                plusRgb = minusRgb = float3(0.0);
            }
            color = mix(color, tirBlack, 0.7) + etchedSheen + plusRgb + minusRgb + trackRgb;
        }
        float band = smoothstep(INNER, INNER + 0.25, r) * (1.0 - smoothstep(OUTER - 0.25, OUTER, r));
        color += float3(0.012, 0.016, 0.024) * (1.0 - band);
    } else if (r > OUTER) {
        float edge = smoothstep(OUTER, OUTER + 0.6, r) * (1.0 - smoothstep(RIM - 0.4, RIM, r));
        color += float3(0.20, 0.23, 0.28) * edge + float3(0.9) * spec * edge;
    } else if (r < CLAMP_R) {
        float rib = smoothstep(CLAMP_R - 2.2, CLAMP_R - 2.0, r) * (1.0 - smoothstep(CLAMP_R - 1.6, CLAMP_R - 1.4, r));
        color = float3(0.045, 0.05, 0.06) + float3(0.06, 0.07, 0.08) * rib + float3(0.3) * spec;
    } else if (r > 21.0 && r < 22.2) {
        float theta = atan2(in.local.y, in.local.x);
        float bars = step(0.55, fract(theta * 60.0 + sin(theta * 13.0) * 0.4));
        color += float3(0.03, 0.035, 0.045) * bars;
    }
    return float4(pow(clamp(color, 0.0, 1.0), float3(1.0 / 2.2)), 1.0);
}

struct MeshOut {
    float4 position [[position]];
    float3 world;
    float height;
};

vertex MeshOut mesh_vertex(uint vid [[vertex_id]],
                           const device float3 *positions [[buffer(0)]],
                           constant DiscUniforms &u [[buffer(1)]]) {
    float3 p = positions[vid];
    float4 world = u.discModel * float4(p.x, p.y, p.z + u.media.w, 1.0);
    MeshOut o;
    o.position = u.viewProj * world;
    o.world = world.xyz;
    o.height = p.z;
    return o;
}

fragment float4 mesh_fragment(MeshOut in [[stage_in]], constant DiscUniforms &u [[buffer(1)]]) {
    // Flat facet normal from screen-space derivatives.
    float3 n = normalize(cross(dfdx(in.world), dfdy(in.world)));
    float3 V = normalize(u.cameraPos.xyz - in.world);
    if (dot(n, V) < 0.0) n = -n;
    float3 L = normalize(u.lightPos.xyz - in.world);
    float diff = max(dot(n, L), 0.0);
    float3 H = normalize(L + V);
    float spec = pow(max(dot(n, H), 0.0), 64.0);
    // Holographic iridescence keyed to the viewing angle.
    float nv = clamp(dot(n, V), 0.0, 1.0);
    float3 iri = max(xyzToRgb(cmf(420.0 + 260.0 * fract(nv * 1.7 + in.height * 0.12))), 0.0);
    float3 base = float3(0.06, 0.08, 0.11) + float3(0.13, 0.42, 0.56) * diff;
    float3 color = base + iri * 0.18 + float3(0.85, 0.92, 1.0) * spec * 0.6;
    // Recessed hologram geometry (z < 0, sitting inside/behind the disc plane) stays
    // clearly visible with subtle depth translucency so it reads as sitting behind the glass.
    float alpha = in.height < 0.0 ? u.overlay.x * 0.76 : u.overlay.x;
    return float4(pow(clamp(color, 0.0, 1.0), float3(1.0 / 2.2)), alpha);
}
"""#
}
