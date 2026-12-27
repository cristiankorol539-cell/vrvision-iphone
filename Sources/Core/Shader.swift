/// Compiled on the phone at start: this way the build needs no extra Metal tools.
enum Shader {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    // The same order as Uniforms in Renderer.swift.
    struct Uniforms {
        float3x3 warp;    // view now -> camera when the frame was taken
        float3x3 toDepth; // view now -> depth camera when the depth was taken
        float3x3 panel;   // view now -> place on the window
        float4 layout;    // two eyes, aspect of one eye, scale, shift to the nose
        float4 optics;    // lens distortion, parallax of the window, its distance, visible
        float4 video;     // focal x, y, centre x, y
        float4 depth;     // the same for the depth map
        float4 cursor;    // x, y at z = -1, ring 0...1, visible
        float4 show;      // has a picture, has depth, depth colours, 0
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

    static float2 placeIn(float4 lens, float3 ray) {
        float z = max(-ray.z, 0.05);
        return float2(lens.z + lens.x * ray.x / z, lens.w - lens.y * ray.y / z);
    }

    static float inside(float2 p) {
        float2 k = step(float2(0.0), p) * step(p, float2(1.0));
        return k.x * k.y;
    }

    // Close is warm, far is cold.
    static float3 colourOf(float metres) {
        float t = clamp((metres - 0.2) / 3.3, 0.0, 1.0);
        float3 warm = mix(float3(1.0, 0.25, 0.15), float3(1.0, 0.85, 0.2), smoothstep(0.0, 0.25, t));
        float3 cold = mix(float3(0.2, 0.85, 0.6), float3(0.15, 0.25, 0.8), smoothstep(0.4, 1.0, t));
        return mix(warm, cold, smoothstep(0.2, 0.45, t));
    }

    fragment float4 picture(Corner in [[stage_in]],
                            constant Uniforms &u [[buffer(0)]],
                            texture2d<float> video [[texture(0)]],
                            texture2d<float> depth [[texture(1)]],
                            texture2d<float> panel [[texture(2)]]) {
        constexpr sampler soft(filter::linear, mip_filter::linear, address::clamp_to_edge);
        constexpr sampler blocks(filter::nearest, address::clamp_to_edge);

        float toNose = u.layout.x > 0.5 ? (in.pos.x < 0.0 ? 1.0 : -1.0) : 0.0;
        float eyeX = u.layout.x > 0.5 ? in.pos.x * 2.0 + toNose : in.pos.x;
        float2 p = float2((eyeX - toNose * u.layout.w) * u.layout.y, in.pos.y);
        float3 ray = float3(p * (1.0 + u.optics.x * dot(p, p)) * u.layout.z, -1.0);

        // The room, turned to where the head is now.
        float2 at = placeIn(u.video, u.warp * ray);
        float2 kept = clamp(at, 0.0, 1.0);
        float3 colour = video.sample(soft, kept, level(0.0)).rgb * u.show.x;
        colour *= exp(-7.0 * length(at - kept)); // beyond the camera's edge: fades out

        // How far things are in this direction.
        float2 spot = placeIn(u.depth, u.toDepth * ray);
        float metres = depth.sample(blocks, spot, level(0.0)).r * inside(spot) * u.show.y;
        if (u.show.z > 0.5 && metres > 0.0) colour = mix(colour, colourOf(metres), 0.55);

        // The window.
        float3 q = u.panel * (ray - float3(toNose * u.optics.y, 0.0, 0.0));
        float2 onPanel = q.xy / (abs(q.z) < 1e-4 ? 1e-4 : q.z);
        float4 content = panel.sample(soft, clamp(onPanel, 0.0, 1.0));
        float visible = u.optics.w * inside(onPanel) * (q.z > 0.0 ? 1.0 : 0.0);
        // Your real hand is in front of the window, not behind it.
        float handEnd = min(0.8, u.optics.z - 0.1);
        if (metres > 0.1 && metres < handEnd) visible *= 0.12;
        colour = colour * (1.0 - content.a * visible) + content.rgb * visible;

        // The finger: a dot with a ring that fills up.
        float2 delta = ray.xy - float2(toNose * u.optics.y, 0.0) - u.cursor.xy;
        float away = length(delta);
        float dotShape = 1.0 - smoothstep(0.012, 0.015, away);
        float rim = 1.0 - smoothstep(0.003, 0.006, abs(away - 0.036));
        float turn = fract(atan2(delta.x, delta.y) / 6.2831853 + 1.0);
        float filled = step(turn, u.cursor.z) * step(0.001, u.cursor.z);
        float shade = (1.0 - smoothstep(0.036, 0.052, away)) * 0.3;
        colour *= 1.0 - shade * u.cursor.w;
        colour = mix(colour, float3(1.0), max(dotShape * 0.9, rim * (0.25 + 0.75 * filled)) * u.cursor.w);

        return float4(colour, 1.0);
    }
    """
}
