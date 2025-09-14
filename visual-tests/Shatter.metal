#include <metal_stdlib>
using namespace metal;

struct Uniforms {
    float4x4 ortho;        // pixel -> clip
    float2   cardOrigin;   // pixels, bottom-left
    float2   cardSizePx;   // pixels
    float2   texSize;      // texture size in pixels
    uint     cols;
    uint     rows;
    float    rotation;     // radians, rotate around card center
};

struct Instance {
    float2 origin;   // tile offset from card origin (pixels)
    float2 size;     // tile size (pixels)
    float4 uvRect;   // u0,v0,u1,v1 in texture
    float  alpha;    // 0..1
};

// 16-byte aligned per-tile dynamic data
struct Dyn {
    float2 disp;   // per-frame displacement from origin (pixels)
    float  alpha;  // per-frame alpha (0..1)
    float  pad;    // padding to 16 bytes
};

struct VSOut {
    float4 position [[position]];
    float2 uv;
    float  alpha;
};

vertex VSOut vs_main(uint vid [[vertex_id]],
                     uint iid [[instance_id]],
                     constant Uniforms& u [[buffer(0)]],
                     constant Dyn* dyn [[buffer(1)]]) {
    VSOut out;
    // Tile index
    uint col = iid % u.cols;
    uint row = iid / u.cols;
    // Unit quad positions (two triangles: 0..5)
    float2 quadPos;
    float2 lc; // local corner (0..1) for expansion
    switch (vid) {
        case 0: lc=float2(0,0); break;
        case 1: lc=float2(1,0); break;
        case 2: lc=float2(0,1); break;
        case 3: lc=float2(1,0); break;
        case 4: lc=float2(1,1); break;
        default: lc=float2(0,1); break;
    }

    // Exact pixel-snapped tiling using floor of proportional positions
    float x0 = round(u.cardSizePx.x * (float)col / (float)u.cols);
    float x1 = round(u.cardSizePx.x * (float)(col + 1) / (float)u.cols);
    float y0 = round(u.cardSizePx.y * (float)row / (float)u.rows);
    float y1 = round(u.cardSizePx.y * (float)(row + 1) / (float)u.rows);
    // Clamp to card bounds to avoid rounding overflow
    x0 = clamp(x0, 0.0, u.cardSizePx.x);
    x1 = clamp(x1, 0.0, u.cardSizePx.x);
    y0 = clamp(y0, 0.0, u.cardSizePx.y);
    y1 = clamp(y1, 0.0, u.cardSizePx.y);
    float2 tileSize = float2(x1 - x0, y1 - y0);
    quadPos = lc * tileSize;

    // Position in pixels (origin at bottom-left of screen)
    // Slightly expand quad outwards (~0.75 px) to avoid subpixel gaps at edges
    const float2 expand = float2(0.75, 0.75);
    float2 expandOffset = (lc * 2.0 - 1.0) * expand;
    float2 base = float2(x0, y0);
    float2 posPx = u.cardOrigin + base + quadPos + expandOffset + dyn[iid].disp;

    // Apply rotation around card center if any
    if (u.rotation != 0.0) {
        float2 pivot = u.cardOrigin + u.cardSizePx * 0.5;
        float s = sin(u.rotation);
        float c = cos(u.rotation);
        float2 p = posPx - pivot;
        float2 r = float2(
            p.x * c - p.y * s,
            p.x * s + p.y * c
        );
        posPx = r + pivot;
    }

    // Convert to clip space via ortho
    float4 p = float4(posPx.x, posPx.y, 0, 1);
    out.position = u.ortho * p;
    // UV derived from exact pixel bounds with half-texel inset horizontally only
    float padU = 0.5 / u.texSize.x;
    float padV = 0.0;
    float2 uv0 = float2((x0 + padU) / u.texSize.x, 1.0 - (y1 - padV) / u.texSize.y);
    float2 uv1 = float2((x1 - padU) / u.texSize.x, 1.0 - (y0 + padV) / u.texSize.y);
    out.uv = mix(uv0, uv1, lc);
    out.alpha = dyn[iid].alpha;
    return out;
}

fragment float4 fs_main(VSOut in [[stage_in]],
                        texture2d<float> tex [[texture(0)]],
                        constant float4& baseColor [[buffer(1)]],
                        constant uint& useTextureColor [[buffer(2)]]) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    float4 ts = tex.sample(s, in.uv);
    float a = ts.a * in.alpha;
    if (useTextureColor != 0) {
        return float4(ts.rgb, a);
    } else {
        return float4(baseColor.rgb, baseColor.a * a);
    }
}

// ---- Compute path (GPU physics) ----
struct ComputeUniforms {
    float2 tileSize;     // pixels
    uint   cols;
    uint   rows;
    float2 vacuumDir;    // normalized
    float  dt;
    float  time;         // seconds since start (for noise)
    float  vacuumStrength;
    float  verticalSpread;
    float  dragCoeff;    // per-second damping base
    float  fadePerSecond;
    float  releaseProgress; // 0..1
    uint   committed;
    // Release shaping
    float  releaseBase;       // base fraction released at progress 0
    float  releaseBiasScale;  // extra weight toward swipe side
    float  releaseCurve;      // >1 for ease-out, 1 linear
    float  releaseJitter;     // random threshold jitter amplitude (0..1)
    float  releaseImpulse;    // scale of one-time random impulse (0..1)
    uint   forceRelease;      // when non-zero, release all remaining
    float  angularJitterRad;  // radians of angle jitter around vacuumDir
    float  lateralNoiseAmp;   // px/s^2 amplitude of lateral noise
    float  noiseFreq;         // Hz for lateral noise
};

struct State {
    float2 disp;    // pixels
    float2 vel;     // px/s
    float  alpha;   // 0..1
    float  vSign;   // +1 or -1
    uint   released; // 0/1
    float  rand;    // 0..1 per-tile randomness
};

kernel void integrate(uint gid [[thread_position_in_grid]],
                      device State* states [[buffer(0)]],
                      device Dyn* dyn      [[buffer(1)]],
                      constant ComputeUniforms& cu [[buffer(2)]]) {
    uint count = cu.cols * cu.rows;
    if (gid >= count) return;
    device State& s = states[gid];
    uint col = gid % cu.cols;
    uint row = gid / cu.cols;

    if (s.released == 0) {
        // Release all shards together as soon as user starts dragging (progress > 0)
        float prog = clamp(cu.releaseProgress, 0.0, 1.0);
        float eased = 1.0 - pow(max(0.0, 1.0 - prog), max(1.0, cu.releaseCurve));
        // Randoms for impulse direction
        float2 seed1 = float2((float)col, (float)row);
        float h1 = fract(sin(dot(seed1, float2(12.9898, 78.233))) * 43758.5453);
        float2 seed2 = float2((float)row + 0.5, (float)col + 0.5);
        float h2 = fract(sin(dot(seed2, float2(93.9898, 67.345))) * 15731.7431);
        if (prog > 0.0 || cu.committed != 0 || cu.forceRelease != 0) {
            s.released = 1;
            s.alpha = max(s.alpha, 0.95);
            // Small randomized impulse to break uniform sheets
            float2 rdir = normalize(float2(h1 - 0.5, h2 - 0.5) + float2(1e-3, -1e-3));
            s.vel += rdir * (cu.vacuumStrength * cu.releaseImpulse * eased);
        }
    }

    if (s.released == 1) {
        float damp = pow(cu.dragCoeff, cu.dt);
        float vf = cu.vacuumStrength * (0.8 + 0.4 * s.rand);
        float spread = cu.verticalSpread * (0.6 + 0.6 * s.rand) * (cu.committed != 0 ? 0.5 : 0.6);
        // Jitter vacuum direction slightly per tile, time-varying per bucket to decorrelate
        int bucket = int(floor(cu.time * cu.noiseFreq));
        float hb = fract(sin(dot(float2((float)col + (float)bucket * 0.37,
                                        (float)row + (float)bucket * 1.23),
                                   float2(21.417, 47.853))) * 196613.0);
        float ang = ((hb * 2.0) - 1.0) * cu.angularJitterRad;
        float2 vdir = float2(
            cu.vacuumDir.x * cos(ang) - cu.vacuumDir.y * sin(ang),
            cu.vacuumDir.x * sin(ang) + cu.vacuumDir.y * cos(ang)
        );
        s.vel += vdir * (vf * cu.dt);
        // Per-tile lateral white-noise-like acceleration, perpendicular to vdir, bucketed by time
        float2 perp = float2(-vdir.y, vdir.x);
        float hn = fract(sin(dot(float2((float)col * 5.13 + (float)bucket * 2.73,
                                        (float)row * 7.31 + (float)bucket * 1.91),
                                   float2(13.135, 91.773))) * 104729.0);
        float n = (hn * 2.0 - 1.0); // [-1,1]
        s.vel += perp * (cu.lateralNoiseAmp * n * cu.dt);
        s.vel.y += s.vSign * (spread * cu.dt);
        s.vel *= damp;
        s.disp += s.vel * cu.dt;
        s.alpha = (cu.committed != 0) ? max(0.0, s.alpha - cu.fadePerSecond * cu.dt)
                                      : max(0.90, s.alpha - 0.4 * cu.dt);
    }

    // Write out per-vertex dynamic data read by the vertex shader
    dyn[gid].disp = s.disp;
    dyn[gid].alpha = s.alpha;
}
