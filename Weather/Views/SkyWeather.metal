//
//  SkyWeather.metal
//  Weather
//
//  The sky itself, drawn over the gradient, back to front: stars, a veil of
//  high cirrus, the main deck of cloud seen from
//  below (lit from the sun's side, receding toward the horizon, carried by
//  the wind), lightning and fog in one pass (skyWeather), then the far sheets
//  of rain or snow in another (skyFall), so the fall can be redrawn every
//  frame without redrawing the cloud. The nearest drops, the ones that land
//  on things, are PrecipitationOverlay's. Driven by SkyWeatherLayer from a
//  SkyScene.
//

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

static float hash11(float n) {
    // No sine: the fall asks for this a couple of dozen times a pixel.
    n = fract(n * 0.1031);
    n *= n + 33.33;
    n *= n + n;
    return fract(n);
}

static float hash21(float2 p) {
    float3 p3 = fract(float3(p.x, p.y, p.x) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

static float valueNoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = hash21(i);
    float b = hash21(i + float2(1, 0));
    float c = hash21(i + float2(0, 1));
    float d = hash21(i + float2(1, 1));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

static float fbm(float2 p, int octaves) {
    float v = 0.0;
    float amp = 0.5;
    for (int i = 0; i < octaves; i++) {
        v += amp * valueNoise(p);
        // Rotate as well as scale, so the octaves don't line up on the grid.
        p = float2(1.6 * p.x - 1.2 * p.y, 1.2 * p.x + 1.6 * p.y);
        amp *= 0.5;
    }
    return v;
}

/// Lays `c` at opacity `a` over what has been drawn so far (premultiplied).
static void over(thread float3 &rgb, thread float &alpha, float3 c, float a) {
    rgb = rgb * (1.0 - a) + c * a;
    alpha = alpha * (1.0 - a) + a;
}

/// One sheet of rain. Rain on camera is not long white lines: each drop is a
/// short, thin, faint smear, as long as it falls in one exposure, and there
/// are a great many of them. `z` is nearness (0…1): far sheets are a fine,
/// dense, dim grain; near ones are sparser, longer, faster and softer.
static float rainSheet(float2 pos, float t, float z, float amount, float slant, float seed) {
    float cellW = mix(3.2, 13.0, z);
    float len = mix(6.0, 34.0, z);
    float cellH = len * mix(3.0, 5.0, z);
    float speed = mix(360.0, 1050.0, z);
    slant += (hash11(seed * 3.7) - 0.5) * 0.05;     // sheets don't fall quite parallel
    pos.x -= pos.y * slant;
    float col = floor(pos.x / cellW);
    float h = hash11(col + seed * 71.0);
    float y = (pos.y - t * speed * (0.8 + 0.4 * h)) / cellH + h * 19.0;
    float row = floor(y);
    float fy = fract(y);
    float pick = hash21(float2(col + seed * 13.0, row));
    float present = step(1.0 - amount, pick);
    float fx = fract(pos.x / cellW) - 0.5 - (pick - 0.5) * 0.6;
    float halfWidth = mix(0.28, 0.75, z) / cellW;
    float line = smoothstep(halfWidth * 2.4, halfWidth * 0.3, abs(fx));
    float l = len / cellH * mix(0.6, 1.3, hash11(pick * 91.0));
    float tail = smoothstep(1.0 - l, 1.0, fy);
    float bright = mix(0.05, 0.19, z) * mix(0.45, 1.0, hash11(pick * 37.0));
    return present * line * tail * bright;
}

/// One sheet of snow. Flakes ride a slow turbulence, so they wander and
/// bunch the way real snow does instead of sinking in columns. Far sheets
/// are fine and crisp; the nearest flakes are large and out of focus.
static float snowSheet(float2 pos, float2 wander, float t, float z, float amount, float slant, float seed) {
    float zz = z * z;
    // Small cells, most of them empty, each flake anywhere inside its own,
    // and every sheet's lattice turned a different way: filled, centred cells
    // on an upright lattice read as the grid they are.
    float cell = mix(9.5, 46.0, zz);
    float speed = mix(18.0, 96.0, z);
    float turn = seed * 1.37;
    pos = float2(cos(turn) * pos.x - sin(turn) * pos.y, sin(turn) * pos.x + cos(turn) * pos.y);
    float2 down = float2(-sin(turn), cos(turn));         // which way is down, after the turn
    float2 across = float2(cos(turn), sin(turn));
    // One slow turbulence for the whole fall (the air is the same air), which
    // each sheet feels from its own side, so they don't wander in step.
    float swing = seed * 2.1;
    float2 flow = float2(cos(swing) * wander.x - sin(swing) * wander.y,
                         sin(swing) * wander.x + cos(swing) * wander.y);
    pos += flow * mix(10.0, 48.0, z);
    pos -= down * (t * speed);
    pos -= across * (speed * slant * 3.0 + t * 6.0 * sin(seed * 2.3));   // slant: wind's push so far
    float2 id = floor(pos / cell);
    float2 f = fract(pos / cell) - 0.5;
    float pick = hash21(id + seed * 17.0);
    float present = step(1.0 - amount * 0.38, pick);
    float2 offset = (float2(hash21(id + 3.1), hash21(id + 7.7)) - 0.5) * 0.78;
    float radius = mix(0.65, 3.8, zz) * mix(0.65, 1.25, hash11(pick * 57.0)) / cell;
    float d = length(f - offset);
    float focus = mix(0.55, 0.08, smoothstep(0.55, 1.0, z));   // near flakes blur out
    float bright = mix(0.24, 0.62, z) * mix(1.0, 0.55, smoothstep(0.75, 1.0, z));
    return present * smoothstep(radius, radius * focus, d) * bright;
}

[[ stitchable ]] half4 skyWeather(float2 position, half4 color,
                                  float4 bounds, float time,
                                  float coverage, float horizon, float cloudOpacity, float cirrus,
                                  float4 look,          // seed x, seed y, cell scale, edge softness
                                  float2 light, half4 lit, half4 shade,
                                  float stars,
                                  float storm, float fog,
                                  float2 drift)        // how far the wind has carried the cloud so far
{
    float2 size = bounds.zw;
    float2 uv = position / size;
    float aspect = size.x / size.y;
    float unit = min(size.x, size.y);

    float3 rgb = float3(0.0);
    float alpha = 0.0;

    // MARK: Stars — a few bright, many faint, all twinkling a little, and
    // thinning out toward the horizon where the air is thick.
    if (stars > 0.01) {
        float2 g = position / 24.0;
        float2 id = floor(g);
        float h = hash21(id + 11.0);
        if (h > 0.58) {
            float2 c = 0.15 + 0.7 * float2(hash21(id + 3.3), hash21(id + 8.1));
            float d = length(fract(g) - c) * 24.0;
            float mag = pow(hash21(id + 5.7), 7.0);
            float r = 0.55 + 1.0 * mag;
            float twinkle = 0.72 + 0.28 * sin(time * (0.8 + 3.0 * hash21(id + 1.9)) + h * 40.0);
            float s = smoothstep(r, r * 0.3, d) * (0.22 + 0.78 * mag) * twinkle;
            s *= stars * smoothstep(0.95, 0.40, uv.y);
            over(rgb, alpha, float3(0.92, 0.95, 1.0), saturate(s));
        }
    }

    // Light direction for the cloud, softly normalised: a hard unit vector
    // flips at the light itself and pinches the cloud into a visible point.
    float2 toLight = float2((light.x - uv.x) * aspect, light.y - uv.y);
    float lightDistance = length(toLight);
    toLight /= sqrt(lightDistance * lightDistance + 0.09);

    // MARK: Cirrus — thin, high, combed out along the wind.
    float cirrusHorizon = max(horizon, 0.80);
    if (cirrus > 0.03 && cirrusHorizon - uv.y > 0.0) {
        float elevation = cirrusHorizon - uv.y;
        float depth = 1.0 / (elevation + 0.50);
        float2 p = float2((uv.x - 0.5) * aspect * depth, depth) * 1.2 + look.yx * 0.7;
        p -= drift * 1.6;                       // high cloud moves faster
        float ang = look.x * 0.05;
        float2 q = float2(cos(ang) * p.x - sin(ang) * p.y, sin(ang) * p.x + cos(ang) * p.y);
        // The wind up there curls, so the strands do: they are combed along
        // it only a little, then bent a long way by a broad slow swirl. (Combed
        // hard and left unbent, they came out as straight parallel bands.)
        float2 w = float2(fbm(p * 0.62 + 2.0, 3), fbm(p * 0.62 + 9.0, 3)) - 0.5;
        float patches = fbm(p * 0.85 + w * 1.6 + 4.0, 3);
        float strands = fbm(float2(q.x * 0.95, q.y * 2.1) + w * 3.4, 5);
        float n = patches * 0.52 + strands * 0.48;
        float threshold = mix(0.56, 0.28, cirrus);
        float veil = smoothstep(threshold, threshold + 0.28, n);
        // Fine fibre inside the body of it, most where it is thickest.
        veil *= 0.72 + 0.56 * smoothstep(0.30, 0.68, strands);
        float3 c = mix(float3(shade.rgb), float3(lit.rgb), 0.82);
        c = mix(c, float3(lit.rgb), exp(-lightDistance * 2.5) * 0.6);
        over(rgb, alpha, c, saturate(veil) * mix(0.34, 0.70, cirrus) * smoothstep(0.0, 0.40, elevation));
    }

    // Sheet lightning timing, shared by the cloud glow and the bolt.
    float flash = 0.0;
    float slot = 0.0;
    if (storm > 0.0) {
        slot = floor(time / 7.0);
        // Plain products, not the sine hash: SkyWeatherLayer.flash works the
        // same sums on the CPU to light the near rain in step, and a sine
        // does not come out the same on both.
        float ft = time - slot * 7.0 - fract(slot * 0.61803) * 4.0;
        float strike = step(0.35, fract(slot * 0.38197 + 0.25)) * step(0.0, ft);
        flash = storm * strike * (exp(-ft * 7.0) + 0.6 * step(0.18, ft) * exp(-(ft - 0.18) * 10.0));
    }

    // MARK: The deck.
    //
    // A flat plane overhead: the top of the screen looks straight up at it,
    // and it runs away to the horizon further down, so clouds shrink and
    // bunch together with distance the way real ones do.
    float elevation = horizon - uv.y;
    if (coverage > 0.03 && elevation > 0.0) {
        float depth = 1.0 / (elevation + 0.30);
        float2 p = float2((uv.x - 0.5) * aspect * depth, depth) * look.z + look.xy;
        p -= drift;                              // carried by the wind

        // fbm pushed around by a slower fbm, which is what turns blobs of
        // noise into something with towers and wisps. The warp evolves, so
        // clouds change shape as they drift.
        float2 warp = float2(fbm(p * 0.7 + float2(0.0, time * 0.010), 3),
                             fbm(p * 0.7 + float2(5.2, 1.3 - time * 0.008), 3)) - 0.5;
        float n = fbm(p + 1.1 * warp, 5);
        float nLightward = fbm(p + toLight * 0.22 + 1.1 * warp, 3);

        float softness = look.w;
        float threshold = mix(0.64, 0.24, coverage) + (0.24 - softness) * 0.5;
        // A solid deck is solid: no stray holes of blue over a rainy sky.
        threshold -= smoothstep(0.82, 1.0, coverage) * 0.16;
        float density = smoothstep(threshold, threshold + softness, n);

        // Thinner toward the light means this side is catching it.
        float brightness = saturate(0.58 + (n - nLightward) * 2.4);
        // Thick cloud is dark underneath, seen from the ground.
        brightness *= mix(1.0, 0.70, smoothstep(0.45, 1.0, density) * coverage);
        float3 c = mix(float3(shade.rgb), float3(lit.rgb), brightness);
        // Silver lining: thin edges glow where the light sits behind them.
        float lining = (1.0 - density) * exp(-lightDistance * 3.2);
        c = mix(c, float3(lit.rgb), saturate(lining * 0.9));

        // The cloud lights from inside when lightning goes off in it.
        if (flash > 0.0) {
            float2 where = float2(0.15 + 0.7 * hash11(slot + 2.0), 0.1 + 0.25 * hash11(slot + 5.0));
            c += flash * exp(-distance(uv, where) * 2.0) * n * float3(0.62, 0.68, 0.85);
        }

        over(rgb, alpha, min(c, float3(1.0)), density * cloudOpacity * smoothstep(0.0, 0.34, elevation));
    }

    // MARK: Lightning bolt — a ragged line down from the cloud, there for a
    // tenth of a second, with the glow around it lasting a little longer.
    if (flash > 0.01) {
        float x0 = 0.15 + 0.7 * hash11(slot + 2.0);
        float reach = 0.34 + 0.28 * hash11(slot + 4.0);
        float wander = (fbm(float2(uv.y * 5.0 + slot * 3.1, slot), 3) - 0.5) * 0.42
                     + (valueNoise(float2(uv.y * 46.0, slot * 1.7)) - 0.5) * 0.035;
        float dpt = abs(uv.x - (x0 + wander * smoothstep(0.0, 0.25, uv.y + 0.05))) * size.x;
        float along = smoothstep(reach, reach - 0.06, uv.y);
        float bolt = saturate((smoothstep(1.5, 0.3, dpt) + exp(-dpt * 0.07) * 0.30) * along * flash);
        over(rgb, alpha, float3(0.86, 0.90, 1.0), bolt);
    }

    // MARK: Fog — a veil that thickens toward the ground and drifts.
    if (fog > 0.02) {
        float body = 0.75 + 0.5 * fbm(float2(uv.x * aspect * 1.6, uv.y * 1.6) + look.xy - drift * 0.5
                                      + float2(0.0, time * 0.004), 3);
        float veil = saturate(fog * (0.28 + 0.50 * smoothstep(0.15, 1.0, uv.y)) * body);
        over(rgb, alpha, mix(float3(shade.rgb), float3(lit.rgb), 0.62), veil);
    }

    return half4(half3(rgb), half(alpha));
}

/// The far sheets of rain or snow, in front of the cloud. Their own pass: the
/// fall moves every frame the display has, where the sky behind only drifts
/// and is redrawn far less often.
[[ stitchable ]] half4 skyFall(float2 position, half4 color,
                               float4 bounds, float scale, float time, half4 lit,
                               float rain, float snow,
                               float2 slant)        // rain's lean, and how far it has pushed the snow
{
    // Drawn smaller than the screen and scaled up (see SkyWeatherLayer):
    // work in the screen's points all the same.
    position *= scale;
    float2 size = bounds.zw * scale;
    float2 uv = position / size;
    float3 rgb = float3(0.0);
    float alpha = 0.0;

    if (rain > 0.001) {
        // Kept short of the float precision cliff on long sessions.
        float t = fmod(time, 900.0);
        float amount = mix(0.16, 0.85, rain);
        // Gusts: the lean of the whole fall breathes a little.
        float lean = slant.x + 0.035 * sin(t * 0.7) * rain;
        float fall = rainSheet(position, t, 0.00, min(1.0, amount * 1.5), lean, 1.0)
                   + rainSheet(position, t, 0.18, min(1.0, amount * 1.4), lean, 2.0)
                   + rainSheet(position, t, 0.36, min(1.0, amount * 1.2), lean, 3.0)
                   + rainSheet(position, t, 0.56, amount, lean, 4.0)
                   + rainSheet(position, t, 0.78, amount * 0.8, lean, 5.0);
        // Rain comes in curtains: denser here, thinner there, moving through.
        float curtain = 0.55 + 0.9 * valueNoise(float2(position.x * 0.005 - t * 0.25, position.y * 0.0015 + t * 0.6));
        fall = saturate(fall * curtain * mix(0.65, 1.0, rain));
        float3 fallColor = mix(float3(lit.rgb), float3(1.0), 0.5);
        // Heavy rain greys the air itself, most of all near the ground,
        // where it hangs as spray.
        float murk = rain * rain * 0.10 * smoothstep(0.0, 0.8, uv.y)
                   + rain * 0.16 * smoothstep(0.72, 1.0, uv.y)
                     * (0.5 + valueNoise(float2(position.x * 0.012 + t * 0.3, t * 0.2)));
        // It comes on and goes off through thin air, not at a threshold.
        float onset = smoothstep(0.0, 0.12, rain);
        over(rgb, alpha, fallColor * 0.8, saturate(murk));
        over(rgb, alpha, fallColor, fall * onset);
    } else if (snow > 0.001) {
        float amount = mix(0.25, 0.92, snow);
        float2 wander = float2(valueNoise(position * 0.0042 + float2(time * 0.11, 1.0)) - 0.5,
                               valueNoise(position * 0.0042 + float2(1.0, time * 0.09)) - 0.5);
        float fall = snowSheet(position, wander, time, 0.00, amount, slant.y, 1.0)
                   + snowSheet(position, wander, time, 0.22, amount, slant.y, 2.0)
                   + snowSheet(position, wander, time, 0.44, amount, slant.y, 3.0)
                   + snowSheet(position, wander, time, 0.66, amount * 0.9, slant.y, 4.0)
                   + snowSheet(position, wander, time, 0.84, amount * 0.6, slant.y, 5.0)
                   + snowSheet(position, wander, time, 1.00, amount * 0.35, slant.y, 6.0);
        // Falling snow whitens the distance.
        over(rgb, alpha, float3(1.0), snow * 0.10 * smoothstep(0.1, 1.0, uv.y));
        over(rgb, alpha, float3(1.0), saturate(fall) * smoothstep(0.0, 0.12, snow));
    }

    return half4(half3(rgb), half(alpha));
}

/// For the icons: bends a layer's level floor up into the rounded corners of
/// the square it sits in, so snow lying on that floor lies along the icon's
/// own foot, thinning to nothing as the edge turns upright.
[[ stitchable ]] float2 iconBowl(float2 position, float4 bounds, float radius, float floorY) {
    float inset = min(position.x, bounds.z - position.x);
    if (inset >= radius) { return position; }
    float dx = radius - inset;
    float lift = radius - sqrt(max(radius * radius - dx * dx, 0.0));
    // How much of its depth the snow keeps here: all of it on the flat,
    // none where the wall stands up.
    float hold = smoothstep(0.0, 0.55, inset / radius);
    float above = (floorY - lift) - position.y;          // height over the bent floor
    if (above < 0.0) { return float2(position.x, floorY + 2.0); }   // under the floor: more snow
    // Only the foot of the square bends; what is higher up is left alone.
    float low = smoothstep(floorY - radius * 1.7, floorY - radius * 1.05, position.y);
    return float2(position.x, mix(position.y, floorY - above / max(hold, 0.02), low));
}
