/// Compiled on the phone at start: this way the build needs no extra Metal tools.
enum Shader {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    // The same order as Uniforms in Renderer.swift.
    struct Uniforms {
        float3x3 warp;     // view now -> camera when the frame was taken
        float3x3 toDepth;  // view now -> depth camera when the depth was taken
        float3x3 toZoom;   // view now -> the closer camera when its frame was taken
        float4 layout;     // two eyes, aspect of one eye, scale, shift to the nose
        float4 optics;     // lens distortion, parallax of the finger, 0, 0
        float4 video;      // focal x, y, centre x, y
        float4 depth;      // the same for the depth map
        float4 zoom;       // the same for the closer camera
        float4 cursor;     // x, y at z = -1, ring 0...1, visible
        float4 show;       // has a picture, has depth, depth colours, pointing
        float4 binoculars; // how many times closer (0 = off), radius, has the closer camera, 0
        float4 apart;      // view -> depth camera: the shift in metres; w: the picture comes as light and colour
    };

    struct Pane {
        float3x3 place;    // view now -> place on the window
        float4 look;       // parallax, distance, how far it has appeared, 0
        float4 box;        // the button under the finger: x, y, width, height, in dots of the drawing
        float4 touch;      // how full it is, how lit, flash after a press, roundness of its corners
        float4 size;       // of the drawing, in dots
    };

    struct Corner {
        float4 position [[position]];
        float2 pos;
    };

    vertex Corner screenCorner(uint id [[vertex_id]]) {
        Corner out;
        out.pos = float2(id == 1 ? 3.0 : -1.0, id == 2 ? 3.0 : -1.0);
        out.position = float4(out.pos, 0.0, 1.0);
        return out;
    }

    constexpr sampler soft(filter::linear, mip_filter::linear, address::clamp_to_edge);
    constexpr sampler blocks(filter::nearest, address::clamp_to_edge);

    constexpr sampler mirror(filter::linear, address::mirrored_repeat);

    // The picture of the camera: ready colours, or light and colour apart, as ARKit gives it.
    static float3 seenAt(texture2d<float> video, texture2d<float> tint, float2 p, constant Uniforms &u) {
        float4 c = video.sample(soft, p, level(0.0));
        if (u.apart.w < 0.5) return c.rgb;
        float2 t = tint.sample(soft, p, level(0.0)).rg - 0.5;
        return clamp(float3(c.r + 1.402 * t.y, c.r - 0.344 * t.x - 0.714 * t.y, c.r + 1.772 * t.x), 0.0, 1.0);
    }

    // More than 0: that far inside the picture.
    static float edgeOf(float2 p) { return min(min(p.x, p.y), min(1.0 - p.x, 1.0 - p.y)); }

    static float2 placeIn(float4 lens, float3 ray) {
        float z = max(-ray.z, 0.001);
        return float2(lens.z + lens.x * ray.x / z, lens.w - lens.y * ray.y / z);
    }

    static float inside(float2 p) {
        float2 k = step(float2(0.0), p) * step(p, float2(1.0));
        return k.x * k.y;
    }

    static float toNose(float2 pos, constant Uniforms &u) {
        return u.layout.x > 0.5 ? (pos.x < 0.0 ? 1.0 : -1.0) : 0.0;
    }

    static float3 rayAt(float2 pos, constant Uniforms &u) {
        float nose = toNose(pos, u);
        float eyeX = u.layout.x > 0.5 ? pos.x * 2.0 + nose : pos.x;
        float2 p = float2((eyeX - nose * u.layout.w) * u.layout.y, pos.y);
        return float3(p * (1.0 + u.optics.x * dot(p, p)) * u.layout.z, -1.0);
    }

    static float metresAt(float3 ray, constant Uniforms &u, texture2d<float> depth) {
        // The two cameras see a close thing at different places: guess the distance of a hand, then correct it.
        float metres = 0.45;
        float seen = 0.0;
        for (int i = 0; i < 3; i++) {
            float2 spot = placeIn(u.depth, u.toDepth * ray * metres + u.apart.xyz);
            seen = depth.sample(blocks, spot, level(0.0)).r * inside(spot) * u.show.y;
            if (seen <= 0.0) break;
            metres = seen;
        }
        return seen;
    }

    // Close is warm, far is cold.
    static float3 colourOf(float metres) {
        float t = clamp((metres - 0.2) / 3.3, 0.0, 1.0);
        float3 warm = mix(float3(1.0, 0.25, 0.15), float3(1.0, 0.85, 0.2), smoothstep(0.0, 0.25, t));
        float3 cold = mix(float3(0.2, 0.85, 0.6), float3(0.15, 0.25, 0.8), smoothstep(0.4, 1.0, t));
        return mix(warm, cold, smoothstep(0.2, 0.45, t));
    }

    // The live picture. Beyond the camera's edge its own light goes on, softer and darker the further
    // out: always from this very moment, and without a visible border.
    static float3 around(texture2d<float> video, texture2d<float> tint, float2 p, constant Uniforms &u) {
        float beyond = max(0.0, -edgeOf(p));
        if (beyond <= 0.0) return seenAt(video, tint, p, u);
        float wide = min(0.16, beyond * 0.9), light = u.apart.w;
        float3 sum = float3(0.0);
        for (int i = 0; i < 28; i++) {
            float r = wide * sqrt((float(i) + 0.5) / 28.0), a = float(i) * 2.39996;
            float2 q = p + r * float2(cos(a) * 0.75, sin(a));
            float4 c = video.sample(mirror, q, level(0.0));
            float2 t = tint.sample(mirror, q, level(0.0)).rg - 0.5;
            sum += light < 0.5 ? c.rgb : clamp(float3(c.r + 1.402 * t.y, c.r - 0.344 * t.x - 0.714 * t.y, c.r + 1.772 * t.x), 0.0, 1.0);
        }
        return sum / 28.0 * exp(-3.2 * beyond);
    }
    // The room.
    fragment float4 picture(Corner in [[stage_in]],
                            constant Uniforms &u [[buffer(0)]],
                            texture2d<float> video [[texture(0)]],
                            texture2d<float> depth [[texture(1)]],
                            texture2d<float> closer [[texture(2)]],
                            texture2d<float> tint [[texture(3)]]) {
        float3 ray = rayAt(in.pos, u);

        // Turned to where the head is now.
        float2 at = placeIn(u.video, u.warp * ray);
        float3 colour = around(video, tint, at, u);
        colour *= u.show.x;

        if (u.show.z > 0.5) {
            float metres = metresAt(ray, u, depth);
            if (metres > 0.0) colour = mix(colour, colourOf(metres), 0.55);
        }

        // The binoculars: a round glass in the middle. The hand is still followed in the wide picture.
        if (u.binoculars.x > 0.5) {
            float away = length(ray.xy);
            float glass = 1.0 - smoothstep(u.binoculars.y - 0.005, u.binoculars.y, away);
            if (glass > 0.0) {
                float3 near = float3(ray.xy / u.binoculars.x, -1.0);
                float3 seen = seenAt(video, tint, clamp(placeIn(u.video, u.warp * near), 0.0, 1.0), u) * u.show.x;
                if (u.binoculars.z > 0.5) {
                    float2 spot = placeIn(u.zoom, u.toZoom * near);
                    seen = mix(seen, closer.sample(soft, clamp(spot, 0.0, 1.0), level(0.0)).rgb, inside(spot));
                }
                colour = mix(colour, seen, glass);
            }
            float rim = 1.0 - smoothstep(0.006, 0.012, abs(away - u.binoculars.y));
            colour = mix(colour, float3(0.95), rim * 0.8);
        }
        return float4(colour, 1.0);
    }

    // One window.
    fragment float4 pane(Corner in [[stage_in]],
                         constant Uniforms &u [[buffer(0)]],
                         constant Pane &w [[buffer(1)]],
                         texture2d<float> content [[texture(0)]],
                         texture2d<float> depth [[texture(1)]],
                         texture2d<float> video [[texture(2)]],
                         texture2d<float> tint [[texture(3)]]) {
        float3 ray = rayAt(in.pos, u);
        float3 q = w.place * (ray - float3(toNose(in.pos, u) * w.look.x, 0.0, 0.0));
        float2 at = q.xy / (abs(q.z) < 1e-4 ? 1e-4 : q.z);
        float4 colour = content.sample(soft, clamp(at, 0.0, 1.0));
        // The button under the finger lights up and fills with blue; its writing stays white.
        float2 spot = at * w.size.xy, halfBox = w.box.zw * 0.5;
        float2 corner = abs(spot - w.box.xy - halfBox) - halfBox + w.touch.w;
        float border = length(max(corner, 0.0)) + min(max(corner.x, corner.y), 0.0) - w.touch.w;
        float fine = clamp(fwidth(spot.x), 0.5, 6.0);
        if (w.touch.y > 0.001 || w.touch.z > 0.001) {
            float inner = 1.0 - smoothstep(-fine, fine, border);
            float ink = smoothstep(0.6, 0.95, min(colour.r, min(colour.g, colour.b)));
            float lit = inner * w.touch.y * (1.0 - ink);
            colour = mix(colour, float4(max(colour.rgb, float3(0.0)) + 0.16, min(1.0, colour.a + 0.16)), lit);
            float edge = w.box.x + w.box.z * w.touch.x;
            float full = inner * (1.0 - smoothstep(-fine, fine, spot.x - edge)) * step(0.002, w.touch.x) * (1.0 - ink);
            colour = mix(colour, float4(0.15, 0.57, 0.97, 0.97), full * 0.95);
            colour = mix(colour, float4(0.75, 0.9, 1.0, 1.0), inner * w.touch.z * 0.75);
            float line = 1.0 - smoothstep(3.0, 3.0 + 2.0 * fine, abs(border));
            colour = mix(colour, float4(1.0), line * max(w.touch.y * 0.9, w.touch.z));
        }
        float visible = inside(at) * (q.z > 0.0 ? 1.0 : 0.0) * w.look.z;
        if (visible <= 0.0 || colour.a <= 0.0) return float4(0.0);
        // Your real hand is in front of the window, but the button under it stays readable.
        float metres = metresAt(ray, u, depth);
        if (metres > 0.1 && metres < min(0.8, w.look.y - 0.1)) visible *= 0.5;
        // A window in the next room does not shine through the wall.
        if (metres > 0.8 && q.z > 0.0) visible *= 1.0 - smoothstep(0.4, 0.8, 1.0 / q.z - metres) * smoothstep(1.6, 2.2, 1.0 / q.z);
        // Frosted glass: the room behind the window, blurred.
        float2 middle = placeIn(u.video, u.warp * ray);
        float3 room = float3(0.0);
        for (int i = 0; i < 20; i++) {
            float r = 0.045 * sqrt((float(i) + 0.5) / 20.0), a = float(i) * 2.39996;
            room += seenAt(video, tint, clamp(middle + r * float2(cos(a) * 0.75, sin(a)), 0.0, 1.0), u);
        }
        room *= u.show.x / 20.0;
        float glass = smoothstep(0.0, 0.45, colour.a);
        float3 shown = colour.rgb + room * (glass - colour.a) * 1.15;
        return float4(max(shown, colour.rgb), max(glass, colour.a)) * visible;
    }

    // The finger: a dot with a ring that fills up. Grey: the hand is seen, but no finger points.
    fragment float4 cursor(Corner in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
        float3 ray = rayAt(in.pos, u);
        float2 delta = ray.xy - float2(toNose(in.pos, u) * u.optics.y, 0.0) - u.cursor.xy;
        float away = length(delta);
        float points = u.show.w;
        float spot = 1.0 - smoothstep(0.014, 0.018, away);
        float rim = 1.0 - smoothstep(0.005, 0.009, abs(away - 0.046));
        float turn = fract(atan2(delta.x, delta.y) / 6.2831853 + 1.0);
        float filled = step(turn, u.cursor.z) * step(0.001, u.cursor.z);
        float shade = (1.0 - smoothstep(0.05, 0.07, away)) * 0.4;
        float3 blue = float3(0.25, 0.7, 1.0);
        float line = max(spot * (0.4 + 0.6 * points), rim * points * (0.35 + 0.65 * filled));
        float3 ink = mix(float3(1.0), blue, rim * filled);
        float alpha = line + shade * (1.0 - line);
        return float4(ink * line, alpha) * u.cursor.w;
    }
    """
}
