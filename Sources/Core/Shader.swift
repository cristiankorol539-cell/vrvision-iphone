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
        float3x3 sky;      // view now -> the world, y up
        float4 place;      // how much of the lake at night, how dark the room, seconds, what is nearer stays visible
        float4 dark;       // how much lighter, against the grain, shapes from the LiDAR, 0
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

    constant float3 lightOf = float3(0.299, 0.587, 0.114);

    // At night: the dark becomes clear, and a lamp stays a lamp. The same as LowLight.lift.
    static float3 lift(float3 c, constant Uniforms &u) {
        float gain = u.dark.x;
        if (gain < 1.01) return c;
        float some = min(1.0, gain - 1.0), light = dot(c, lightOf);
        float clean = max(0.0, light - 0.006 * some);
        float next = clean * gain / (1.0 + clean * (gain - 1.0));
        float keep = 1.0 - some * 0.45 * (1.0 - min(1.0, light * 12.0)); // colour in the dark is mostly grain
        return clamp(mix(float3(next), c * next / max(light, 0.002), keep), 0.0, 1.0);
    }

    // The picture of the camera: ready colours, or light and colour apart, as ARKit gives it.
    static float3 rawAt(texture2d<float> video, texture2d<float> tint, float2 p, constant Uniforms &u) {
        float4 c = video.sample(soft, p, level(0.0));
        if (u.apart.w < 0.5) return c.rgb;
        float2 t = tint.sample(soft, p, level(0.0)).rg - 0.5;
        return clamp(float3(c.r + 1.402 * t.y, c.r - 0.344 * t.x - 0.714 * t.y, c.r + 1.772 * t.x), 0.0, 1.0);
    }

    static float3 seenAt(texture2d<float> video, texture2d<float> tint, float2 p, constant Uniforms &u) {
        return lift(rawAt(video, tint, p, u), u);
    }

    // A dark picture is full of grain: every point asks its neighbours, but only those that look like it.
    static float3 calmAt(texture2d<float> video, texture2d<float> tint, float2 p, constant Uniforms &u) {
        float3 sum = rawAt(video, tint, p, u);
        float own = dot(sum, lightOf), strict = 30.0 * u.dark.x * u.dark.x, all = 1.0;
        float2 pixel = 1.0 / float2(video.get_width(), video.get_height());
        for (int i = 0; i < 12; i++) {
            float r = 3.2 * sqrt((float(i) + 0.5) / 12.0), a = float(i) * 2.39996;
            float3 c = rawAt(video, tint, p + r * pixel * float2(cos(a), sin(a)), u);
            float other = dot(c, lightOf) - own, weight = exp(-other * other * strict);
            sum += c * weight;
            all += weight;
        }
        return lift(sum / all, u);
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

    // 1 where something is nearer than place.w metres: your hands, and what you could bump into.
    static float nearAt(float3 ray, constant Uniforms &u, texture2d<float> depth) {
        float2 spot = placeIn(u.depth, u.toDepth * ray * 0.5 + u.apart.xyz);
        float sum = 0.0;
        for (int i = 0; i < 9; i++) {
            float2 beside = float2(float(i % 3 - 1), float(i / 3 - 1)) * float2(0.0045, 0.006);
            float metres = depth.sample(blocks, spot + beside, level(0.0)).r;
            sum += metres > 0.05 ? 1.0 - smoothstep(u.place.w - 0.15, u.place.w, metres) : 0.0;
        }
        return sum / 9.0 * inside(spot) * u.show.y;
    }

    // The depth between its points. By hand: not every phone smooths such numbers by itself.
    static float depthAt(texture2d<float> depth, float2 p) {
        float2 size = float2(depth.get_width(), depth.get_height()), q = p * size - 0.5, f = fract(q);
        float2 a = (floor(q) + 0.5) / size, one = 1.0 / size;
        float4 d = float4(depth.sample(blocks, a, level(0.0)).r, depth.sample(blocks, a + float2(one.x, 0.0), level(0.0)).r,
                          depth.sample(blocks, a + float2(0.0, one.y), level(0.0)).r, depth.sample(blocks, a + one, level(0.0)).r);
        float low = min(min(d.x, d.y), min(d.z, d.w)), high = max(max(d.x, d.y), max(d.z, d.w));
        if (low < 0.05 || high > low * 1.15) return f.y < 0.5 ? (f.x < 0.5 ? d.x : d.y) : (f.x < 0.5 ? d.z : d.w);
        return mix(mix(d.x, d.y, f.x), mix(d.z, d.w, f.x), f.y);
    }

    // The LiDAR brings its own light: in full darkness it still feels the shapes of things, up to about five metres.
    static float3 shapesAt(float3 ray, constant Uniforms &u, texture2d<float> depth) {
        float2 p = placeIn(u.depth, u.toDepth * ray * 2.0 + u.apart.xyz), one = 1.6 / float2(depth.get_width(), depth.get_height());
        if (inside(p) < 0.5 || u.show.y < 0.5) return float3(0.0);
        float4 d = float4(depthAt(depth, p - float2(one.x, 0.0)), depthAt(depth, p + float2(one.x, 0.0)),
                          depthAt(depth, p - float2(0.0, one.y)), depthAt(depth, p + float2(0.0, one.y)));
        float low = min(min(d.x, d.y), min(d.z, d.w)), middle = depthAt(depth, p);
        if (low < 0.05 || middle < 0.05) return float3(0.0);
        float2 k = 1.0 / u.depth.xy, at = (p - u.depth.zw) * float2(1.0, -1.0) * k;
        float3 left = float3(at - float2(one.x * k.x, 0.0), -1.0) * d.x, right = float3(at + float2(one.x * k.x, 0.0), -1.0) * d.y;
        float3 above = float3(at + float2(0.0, one.y * k.y), -1.0) * d.z, below = float3(at - float2(0.0, one.y * k.y), -1.0) * d.w;
        float3 n = normalize(cross(right - left, above - below) + float3(0.0, 0.0, 1e-6));
        float shade = 0.22 + 0.78 * max(0.0, dot(n, normalize(float3(-0.45, 0.6, 0.66))));
        float edge = smoothstep(0.08, 0.25, max(abs(d.x - d.y), abs(d.z - d.w)) / middle);
        float reach = exp(-middle * 0.22);
        return (float3(0.3, 0.95, 0.6) * shade * 0.75 + float3(0.6, 1.0, 0.8) * edge * 0.6) * reach;
    }

    static float luck(float3 p) {
        p = fract(p * 0.3183099 + 0.1) * 17.0;
        return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
    }

    static float hills(float a, float k) {
        return sin(a * 3.0 + k) * 0.5 + sin(a * 7.0 + k * 2.1) * 0.28 + sin(a * 17.0 + k * 3.7) * 0.12 + sin(a * 41.0 + k * 1.3) * 0.05;
    }

    // A lake at night between mountains, painted by the formula: d is a direction in the world.
    static float3 skyAt(float3 d, float seconds) {
        float yaw = atan2(d.x, -d.z), water = step(d.y, 0.0), up = abs(d.y);
        up += water * 0.012 * sin(seconds * 1.3 + 9.0 * yaw + 2.5 / max(0.05, up));
        up = clamp(up, 0.0, 1.0);
        float3 r = float3(d.x, up, d.z);
        float3 c = mix(float3(0.13, 0.11, 0.24), float3(0.012, 0.022, 0.07), smoothstep(0.0, 0.55, up));
        c += float3(0.32, 0.14, 0.10) * exp(-up * 9.0);
        float3 grid = r * 60.0;
        float chance = luck(floor(grid));
        float star = step(0.96, chance) * (1.0 - smoothstep(0.05, 0.3, length(fract(grid) - 0.5))) * (0.65 + 0.35 * sin(seconds * 2.0 + chance * 900.0));
        c += star * smoothstep(0.03, 0.2, up) * (1.0 - 0.7 * water);
        float moon = dot(normalize(r), normalize(float3(-0.35, 0.42, -0.84)));
        c += float3(1.0, 0.96, 0.86) * (smoothstep(0.9978, 0.9982, moon) + 0.22 * exp((moon - 1.0) * 60.0));
        float behind = 0.12 + 0.05 * hills(yaw, 1.0), front = 0.06 + 0.035 * hills(yaw, 4.0);
        c = mix(c, float3(0.075, 0.075, 0.15), 1.0 - smoothstep(behind - 0.002, behind + 0.002, up));
        c = mix(c, float3(0.02, 0.025, 0.05), 1.0 - smoothstep(front - 0.002, front + 0.002, up));
        return mix(c, c * 0.55 + float3(0.0, 0.008, 0.018), water);
    }

    // The live picture. Beyond the camera's edge its own light goes on, softer and darker the further
    // out: always from this very moment, and without a visible border.
    static float3 around(texture2d<float> video, texture2d<float> tint, float2 p, constant Uniforms &u) {
        float beyond = max(0.0, -edgeOf(p));
        if (beyond <= 0.0) return u.dark.y > 0.5 ? calmAt(video, tint, p, u) : seenAt(video, tint, p, u);
        float wide = min(0.16, beyond * 0.9), light = u.apart.w;
        float3 sum = float3(0.0);
        for (int i = 0; i < 28; i++) {
            float r = wide * sqrt((float(i) + 0.5) / 28.0), a = float(i) * 2.39996;
            float2 q = p + r * float2(cos(a) * 0.75, sin(a));
            float4 c = video.sample(mirror, q, level(0.0));
            float2 t = tint.sample(mirror, q, level(0.0)).rg - 0.5;
            sum += lift(light < 0.5 ? c.rgb : clamp(float3(c.r + 1.402 * t.y, c.r - 0.344 * t.x - 0.714 * t.y, c.r + 1.772 * t.x), 0.0, 1.0), u);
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
        if (u.dark.z > 0.001) {
            float unseen = 1.0 - smoothstep(0.1, 0.4, dot(colour, lightOf)); // only where the camera sees nothing
            colour = max(colour, shapesAt(ray, u, depth) * unseen * u.dark.z);
        }

        // Another place around you. Your hands stay in front of it, and everything you could bump into.
        if (u.place.x > 0.001 || u.place.y > 0.001) {
            float3 other = colour * (1.0 - u.place.y);
            if (u.place.x > 0.001) other = mix(other, skyAt(normalize(u.sky * ray), u.place.z), u.place.x);
            colour = mix(other, colour, nearAt(ray, u, depth));
        }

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
                    seen = mix(seen, lift(closer.sample(soft, clamp(spot, 0.0, 1.0), level(0.0)).rgb, u), inside(spot));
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
        room *= u.show.x / 20.0 * (1.0 - u.place.y);
        if (u.place.x > 0.001) room = mix(room, skyAt(normalize(u.sky * ray), u.place.z), u.place.x);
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
        float sight = u.optics.w;
        points = max(points, sight);
        // In the shooting gallery the ring becomes a sight.
        float ticks = (1.0 - smoothstep(0.003, 0.006, min(abs(delta.x), abs(delta.y)))) * smoothstep(0.03, 0.034, away) * (1.0 - smoothstep(0.066, 0.07, away));
        float line = max(max(spot * (0.4 + 0.6 * points), rim * points * (0.35 + 0.65 * max(filled, sight))), ticks * sight);
        float3 ink = mix(mix(float3(1.0), float3(1.0, 0.27, 0.18), sight), blue, rim * filled);
        float alpha = line + shade * (1.0 - line);
        return float4(ink * line, alpha) * u.cursor.w;
    }

    // The shooting gallery. marks[0]: the flash (x, y at z = -1, strength), how many follow.
    // Then two for each: middle and radius in view space; gold, how broken (0 = whole), hole, how clear.
    fragment float4 shots(Corner in [[stage_in]],
                          constant Uniforms &u [[buffer(0)]],
                          constant float4 *marks [[buffer(1)]],
                          texture2d<float> depth [[texture(1)]]) {
        float3 ray = rayAt(in.pos, u);
        float nose = toNose(in.pos, u), metres = metresAt(ray, u, depth);
        float4 sum = float4(0.0); // the nearest comes first
        int count = int(marks[0].w);
        for (int i = 0; i < count; i++) {
            float4 ball = marks[1 + 2 * i], how = marks[2 + 2 * i];
            float away = length(ball.xyz);
            float3 look = ray - float3(nose * u.optics.z / max(0.5, away), 0.0, 0.0), n = ball.xyz / away;
            float along = dot(look, n);
            if (along <= 0.0 || ball.w <= 0.001) continue;
            float3 off = look * (away / along) - ball.xyz;
            float3 right = normalize(cross(n, float3(0.0, 1.0, 0.0))), up = cross(right, n);
            float2 p = float2(dot(off, right), dot(off, up)) / ball.w;
            float d = length(p), fine = 0.0016 * away / ball.w;
            if (d > 2.6) continue;
            float4 c = float4(0.0);
            if (how.z > 0.5) { // a hole in the wall, with cracks
                float turn = atan2(p.y, p.x), crack = 0.55 + 0.35 * sin(turn * 5.0 + ball.x * 40.0) * sin(turn * 3.0 + ball.y * 30.0);
                float hole = 1.0 - smoothstep(0.26, 0.32, d), dust = (1.0 - smoothstep(crack - 0.15, crack + 0.1, d)) * 0.55;
                c = float4(mix(float3(0.62, 0.6, 0.57), float3(0.03), hole), max(hole, dust) * how.w);
            } else {
                float broken = how.y;
                if (broken > 0.0) { // eight pieces fly apart
                    float turn = (floor(atan2(p.y, p.x) / 0.7853982) + 0.5) * 0.7853982;
                    p -= float2(cos(turn), sin(turn)) * broken * 1.5;
                    p.y += broken * broken * 0.8;
                    float back = (floor(atan2(p.y, p.x) / 0.7853982) + 0.5) * 0.7853982;
                    d = length(p) + (abs(back - turn) < 0.01 ? 0.0 : 9.0);
                }
                float ring = fmod(floor(d * 5.0), 2.0);
                float3 tone = how.x > 0.5 ? float3(0.98, 0.72, 0.12) : float3(0.86, 0.13, 0.11);
                float3 paint = mix(tone, float3(0.97, 0.96, 0.93), ring);
                paint *= 1.0 - 0.18 * smoothstep(-0.6, 1.0, -p.y); // lit from above
                paint = mix(paint, float3(0.12), smoothstep(0.93 - fine, 0.93 + fine, d));
                float disc = 1.0 - smoothstep(1.0 - fine, 1.0 + fine, d);
                float shade = (1.0 - smoothstep(0.9, 1.3, length(p - float2(0.0, -0.08)))) * 0.45 * (1.0 - step(0.001, broken));
                c = float4(paint * disc / max(0.001, max(disc, shade)), max(disc, shade)) * float4(1.0, 1.0, 1.0, (1.0 - broken) * how.w);
            }
            if (metres > 0.1 && metres < away - 0.3) c.a *= 0.25; // your hand, or somebody in between
            sum += (1.0 - sum.a) * float4(c.rgb * c.a, c.a);
        }
        // The flash at the muzzle.
        if (marks[0].z > 0.0) {
            float2 delta = ray.xy - float2(nose * u.optics.y, 0.0) - marks[0].xy;
            float away = length(delta), turn = atan2(delta.y, delta.x);
            float star = exp(-away * away * 160.0) * (0.65 + 0.35 * sin(turn * 7.0)) + exp(-away * away * 1400.0);
            sum.rgb += float3(1.0, 0.78, 0.38) * star * marks[0].z;
            sum.a = min(1.0, sum.a + star * marks[0].z * 0.5);
        }
        return sum;
    }
    """
}
