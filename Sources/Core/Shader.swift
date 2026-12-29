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
        float4 show;       // has a picture, has depth, depth colours (1 = over the picture, 2 = the LiDAR's shapes at night), pointing
        float4 binoculars; // how many times closer (0 = off), radius, has the closer camera, how plain (1 = hot or sparing, 2 = very hot)
        float4 apart;      // view -> depth camera: the shift in metres; w: the picture comes as light and colour
        float3x3 sky;      // view now -> the world, y up
        float4 place;      // how much of the lake at night, how dark the room, seconds, what is nearer stays visible
        float4 dark;       // how much lighter, against the grain, shapes from the LiDAR, 0
        float3x3 lean;     // warp for the last row of the picture minus warp for its first row: they are not taken at the same moment
        float4 step;       // how far you have gone since the picture was taken, in the view now; w: at all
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

    static float lightAt(texture2d<float> video, float2 p, constant Uniforms &u) {
        float4 c = video.sample(soft, p, level(0.0));
        return u.apart.w < 0.5 ? dot(c.rgb, lightOf) : c.r;
    }

    // A smooth curve through the dots of the camera instead of straight lines between them (Catmull-Rom, five looks).
    static float curveAt(texture2d<float> video, float2 p, constant Uniforms &u) {
        float2 size = float2(video.get_width(), video.get_height());
        float2 mid = floor(p * size - 0.5) + 0.5, f = p * size - mid;
        float2 w0 = f * (f * (1.0 - 0.5 * f) - 0.5);
        float2 w1 = f * f * (1.5 * f - 2.5) + 1.0;
        float2 w2 = f * (f * (2.0 - 1.5 * f) + 0.5);
        float2 w3 = f * f * (0.5 * f - 0.5);
        float2 both = w1 + w2, before = (mid - 1.0) / size, after = (mid + 2.0) / size, between = (mid + w2 / both) / size;
        float sum = lightAt(video, between, u) * both.x * both.y;
        sum += lightAt(video, float2(between.x, before.y), u) * both.x * w0.y;
        sum += lightAt(video, float2(before.x, between.y), u) * w0.x * both.y;
        sum += lightAt(video, float2(after.x, between.y), u) * w3.x * both.y;
        sum += lightAt(video, float2(between.x, after.y), u) * both.x * w3.y;
        float total = both.x * both.y + both.x * w0.y + w0.x * both.y + w3.x * both.y + both.x * w3.y;
        return sum / total;
    }

    // In the room one dot of the screen covers about two by two of the camera: four looks inside it instead of one, or fine edges
    // and thin lines flicker as soon as the head turns. The wide camera has hardly more dots than the screen: there the curve
    // keeps what straight lines would blur.
    // Clearer edges: every point goes a little away from its four neighbours. Where they already differ strongly
    // it does less, so nothing gets a white border, and in the dark nothing at all: there it would be grain.
    // fine: how far the next point of the screen is in the picture.
    static float3 crispAt(texture2d<float> video, texture2d<float> tint, float2 p, float2 fine, constant Uniforms &u) {
        float3 c = rawAt(video, tint, p, u);
        float day = 1.0 - clamp((u.dark.x - 1.0) * 2.0, 0.0, 1.0);
        if (day <= 0.0 || u.binoculars.w > 1.5) return c;
        float2 pixel = 1.0 / float2(video.get_width(), video.get_height());
        float2 one = clamp(fine, pixel, pixel * 2.5);
        float plain = dot(c, lightOf), own = plain;
        if (u.binoculars.w < 0.5 && max(fine.x / pixel.x, fine.y / pixel.y) < 1.5) {
            own = mix(plain, clamp(curveAt(video, p, u), 0.0, 1.0), day);
        } else if (u.binoculars.w < 0.5) {
            float2 q = one * 0.375, r = one * 0.125;
            float four = lightAt(video, p + float2(q.x, r.y), u) + lightAt(video, p - float2(q.x, r.y), u);
            four += lightAt(video, p + float2(-r.x, q.y), u) + lightAt(video, p + float2(r.x, -q.y), u);
            own = mix(plain, four * 0.25, day);
        }
        float a = lightAt(video, p + float2(one.x, 0.0), u), b = lightAt(video, p - float2(one.x, 0.0), u);
        float d = lightAt(video, p + float2(0.0, one.y), u), e = lightAt(video, p - float2(0.0, one.y), u);
        float low = min(own, min(min(a, b), min(d, e))), high = max(own, max(max(a, b), max(d, e)));
        float room = sqrt(clamp(min(low, 1.0 - high) / max(high, 0.02), 0.0, 1.0));
        float w = -0.16 * day * room * smoothstep(0.012, 0.05, high - low); // an even wall has only grain
        float next = clamp((own + (a + b + d + e) * w) / (1.0 + 4.0 * w), 0.0, 1.0);
        return clamp(c + (next - plain), 0.0, 1.0);
    }

    static float3 seenAt(texture2d<float> video, texture2d<float> tint, float2 p, constant Uniforms &u) {
        return lift(rawAt(video, tint, p, u), u);
    }

    // A dark picture is full of grain: every point asks its neighbours, but only those that look like it.
    static float3 calmAt(texture2d<float> video, texture2d<float> tint, float2 p, constant Uniforms &u) {
        float3 sum = rawAt(video, tint, p, u);
        float own = dot(sum, lightOf), strict = 1000.0, total = 1.0;
        float2 pixel = 1.0 / float2(video.get_width(), video.get_height());
        for (int i = 0; i < 12; i++) {
            float r = 4.5 * sqrt((float(i) + 0.5) / 12.0), a = float(i) * 2.39996;
            float3 c = rawAt(video, tint, p + r * pixel * float2(cos(a), sin(a)), u);
            float other = dot(c, lightOf) - own, weight = exp(-other * other * strict);
            sum += c * weight;
            total += weight;
        }
        return lift(sum / total, u);
    }

    // Enlarged, in the binoculars.
    static float3 largeAt(texture2d<float> video, texture2d<float> tint, float2 p, constant Uniforms &u) {
        float3 c = rawAt(video, tint, p, u);
        if (u.binoculars.w > 0.5 || u.dark.x > 1.5) return c;
        return clamp(c + (curveAt(video, p, u) - dot(c, lightOf)), 0.0, 1.0);
    }

    // The room a little livelier, as the eye sees it: dark corners show more, bright places keep their drawing, and things stand out
    // from what is around them. That comes from the tiny picture, smoothed so far that nothing of its squares is left. Not at night.
    static float3 livelyAt(float3 c, texture2d<float> light, float2 p, constant Uniforms &u) {
        float day = (1.0 - clamp((u.dark.x - 1.0) * 2.0, 0.0, 1.0)) * (1.0 - clamp(u.dark.z, 0.0, 1.0));
        if (day <= 0.0) return c;
        float2 aside = float2(0.5 / 16.0, 0.5 / 12.0); // half a square of level 2, which has 16 x 12 of them
        float3 sum = light.sample(soft, p + aside, level(2.0)).rgb + light.sample(soft, p - aside, level(2.0)).rgb;
        sum += light.sample(soft, p + float2(aside.x, -aside.y), level(2.0)).rgb + light.sample(soft, p + float2(-aside.x, aside.y), level(2.0)).rgb;
        float base = dot(sum, lightOf) * 0.25, y = dot(c, lightOf), off = y - base;
        float push = 0.35 * (1.0 - smoothstep(0.0, 0.4, base)) * (1.0 - smoothstep(0.15, 0.7, y)); // only what is dark itself
        push -= 0.22 * smoothstep(0.5, 1.0, base) * smoothstep(0.4, 0.8, y); // only what is bright itself
        push += 0.4 * off / (1.0 + 2.0 * abs(off)); // more than that, and dark things get a glow around them
        float next = y + day * y * (1.0 - y) * push; // black stays black and white stays white
        // More colour where there is little of it, and hardly any for skin.
        float most = max(c.r, max(c.g, c.b)), least = min(c.r, min(c.g, c.b));
        float rich = (most - least) / max(most, 0.004);
        float skin = smoothstep(0.0, 0.08, c.r - c.g) * smoothstep(0.0, 0.04, c.g - c.b);
        float more = 1.0 + day * 0.10 * (1.0 - 0.5 * rich) * (1.0 - 0.6 * skin);
        float grows = mix(1.0, next / max(y, 0.004), 0.6);
        return clamp(float3(next) + (c - float3(y)) * (grows * more), 0.0, 1.0);
    }

    // More than 0: that far inside the picture.
    static float edgeOf(float2 p) { return min(min(p.x, p.y), min(1.0 - p.x, 1.0 - p.y)); }

    static float2 placeIn(float4 lens, float3 ray) {
        float z = max(-ray.z, 0.001);
        return float2(lens.z + lens.x * ray.x / z, lens.w - lens.y * ray.y / z);
    }

    // Where this direction lies in the camera's picture. Every row has its own moment.
    static float2 cameraAt(float3 ray, constant Uniforms &u) {
        float3 way = u.warp * ray;
        float row = clamp(placeIn(u.video, way).y, 0.0, 1.0) - 0.5;
        return placeIn(u.video, way + u.lean * ray * row);
    }

    // The same thing seen from where you were when the picture was taken. In the tiny picture lies how near everything is, smoothed:
    // so a hand before a wall bends its surroundings a little instead of tearing them.
    static float3 steppedAt(float3 ray, constant Uniforms &u, texture2d<float> light) {
        if (u.step.w < 0.5) return ray;
        float2 p = clamp(placeIn(u.video, u.warp * ray), 0.0, 1.0);
        return ray + u.step.xyz * light.sample(soft, p, level(0.0)).a;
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
            if (dot(u.apart.xyz, u.apart.xyz) < 1e-8) break; // the same eye: the first look was right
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
        float within = smoothstep(0.0, 0.04, edgeOf(spot)) * u.show.y;
        if (within <= 0.0) return 0.0;
        float sum = 0.0;
        for (int i = 0; i < 9; i++) {
            float2 beside = float2(float(i % 3 - 1), float(i / 3 - 1)) * float2(0.0045, 0.006);
            float metres = depth.sample(blocks, spot + beside, level(0.0)).r;
            sum += metres > 0.05 ? 1.0 - smoothstep(u.place.w - 0.15, u.place.w, metres) : 0.0;
        }
        return sum / 9.0 * within;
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

    // Looks like a thermal camera, but it is the distance: red is close, then orange, yellow, green, light blue, blue, violet.
    static float3 heatOf(float metres) {
        float3 c = mix(float3(1.0, 0.05, 0.08), float3(1.0, 0.3, 0.02), clamp((metres - 0.35) / 0.45, 0.0, 1.0));
        c = mix(c, float3(1.0, 0.8, 0.05), clamp((metres - 0.8) / 0.6, 0.0, 1.0));
        c = mix(c, float3(0.25, 0.95, 0.2), clamp((metres - 1.4) / 0.7, 0.0, 1.0));
        c = mix(c, float3(0.05, 0.85, 0.95), clamp((metres - 2.1) / 0.9, 0.0, 1.0));
        c = mix(c, float3(0.12, 0.35, 1.0), clamp(metres - 3.0, 0.0, 1.0));
        return mix(c, float3(0.5, 0.15, 0.95), clamp((metres - 4.0) / 1.5, 0.0, 1.0));
    }

    // How this place looked in the light, from the pictures that show it best. a: how much of it they know; the colour is times a.
    // Whatever stands there now and was not there then is not in them: people, your hands, a chair that was moved.
    // memory[0]: how many pictures, its own colours or only the pattern, show what is missing, has the wide map.
    // [1...4]: the depth camera -> the room. [5...7]: view now -> the wide map, [8]: its lens, [9...12]: the wide map -> the room.
    // From [13] six for each picture: the room -> the picture (4), its lens, its layer.
    static float3 moved(constant float4 *m, float3 p) { return m[0].xyz * p.x + m[1].xyz * p.y + m[2].xyz * p.z + m[3].xyz; }

    // p: a place in the room. slant: how squarely you look at it. A cup that was not on the table must not vanish in the old picture,
    // so it is strict: what differs by some centimetres is not the same thing.
    static float4 rememberedAt(float3 p, float slant, constant float4 *memory, texture2d_array<float> album) {
        float4 sum = float4(0.0);
        int count = int(memory[0].x);
        for (int i = 0; i < count && sum.a < 0.98; i++) {
            constant float4 *m = memory + 13 + i * 6;
            float3 q = moved(m, p);
            if (q.z > -0.2) continue;
            float2 at = placeIn(m[4], q);
            float within = smoothstep(0.0, 0.05, edgeOf(at));
            if (within <= 0.0) continue;
            uint layer = uint(m[5].x);
            float there = album.sample(blocks, at, layer, level(0.0)).a * 5.0;
            float fits = there > 0.05 ? 1.0 - smoothstep(0.03 - 0.01 * q.z, 0.055 - 0.02 * q.z, abs(there + q.z) * slant) : 0.0;
            float part = within * fits * (1.0 - sum.a);
            if (part > 0.0) sum += float4(album.sample(soft, at, layer, level(0.0)).rgb, 1.0) * part;
        }
        return sum;
    }

    // Where the LiDAR sees nothing now, beside its picture or too far away, the remembered room goes on. Darker: it may have changed since.
    static float3 beyondAt(float3 ray, constant float4 *memory, texture2d<float> wide, texture2d_array<float> album) {
        float3 way = memory[5].xyz * ray.x + memory[6].xyz * ray.y + memory[7].xyz * ray.z;
        float2 p = placeIn(memory[8], way);
        if (way.z > -0.05 || inside(p) < 0.5) return float3(0.0);
        float metres = depthAt(wide, p);
        if (metres < 0.05) return float3(0.0);
        float4 then = rememberedAt(moved(memory + 9, way * (metres / -way.z)), 0.35, memory, album);
        float3 was = then.rgb / max(then.a, 0.01);
        if (memory[0].y < 0.5) was = heatOf(metres) * (0.25 + 1.5 * sqrt(dot(was, lightOf)));
        return was * then.a * 0.5 * smoothstep(0.0, 0.08, edgeOf(p));
    }

    // The LiDAR brings its own light: in full darkness it still feels the shapes of things, up to about five metres.
    // What it feels now always comes first; the memory only gives it colours. a: how much of this place it sees.
    static float4 shapesAt(float3 ray, constant Uniforms &u, texture2d<float> depth, constant float4 *memory, texture2d_array<float> album) {
        // Where the LiDAR sits beside the camera a close hand must be looked up at its own distance.
        float far = dot(u.apart.xyz, u.apart.xyz) > 1e-8 ? metresAt(ray, u, depth) : 0.0;
        float2 p = placeIn(u.depth, u.toDepth * ray * (far > 0.05 ? far : 2.0) + u.apart.xyz);
        if (inside(p) < 0.5 || u.show.y < 0.5) return float4(0.0);
        float middle = depthAt(depth, p);
        float2 one = (1.0 + 0.6 * min(middle, 4.0)) / float2(depth.get_width(), depth.get_height());
        float4 d = float4(depthAt(depth, p - float2(one.x, 0.0)), depthAt(depth, p + float2(one.x, 0.0)),
                          depthAt(depth, p - float2(0.0, one.y)), depthAt(depth, p + float2(0.0, one.y)));
        if (middle < 0.05) return float4(0.0);
        d = select(d, float4(middle), d < float4(0.05));
        float edge = smoothstep(0.08, 0.25, max(max(d.x, d.y), max(d.z, d.w)) / middle - 1.0);
        d = mix(d, 2.0 * middle - d.yxwz, smoothstep(float4(0.05 * middle), float4(0.11 * middle), abs(d - middle))); // across an edge the other side tells the slope
        d = min(max(d, float4(0.9 * middle)), float4(1.1 * middle));
        float2 k = 1.0 / u.depth.xy, at = (p - u.depth.zw) * float2(1.0, -1.0) * k;
        float3 left = float3(at - float2(one.x * k.x, 0.0), -1.0) * d.x, right = float3(at + float2(one.x * k.x, 0.0), -1.0) * d.y;
        float3 above = float3(at + float2(0.0, one.y * k.y), -1.0) * d.z, below = float3(at - float2(0.0, one.y * k.y), -1.0) * d.w;
        float3 n = normalize(cross(right - left, above - below) + float3(0.0, 0.0, 1e-6));
        bool heat = u.show.z > 1.5;
        float slope = max(0.0, dot(n, normalize(float3(-0.45, 0.6, 0.66))));
        float shade = heat ? 0.24 + 0.76 * pow(slope, 1.3) : (0.38 + 0.62 * slope) * 0.85;
        // The end of what the LiDAR sees fades instead of being torn.
        // Small things get light and shadow of their own: is this place nearer than what is right around it?
        float2 far5 = 5.0 / float2(depth.get_width(), depth.get_height());
        float known = 0.0, around8 = 0.0, same = 0.0, calm = (2.0 * middle + d.x + d.y + d.z + d.w) / 6.0;
        for (int i = 0; i < 8; i++) {
            float a = float(i) * 0.785398;
            float there = depth.sample(blocks, p + far5 * float2(cos(a), sin(a)), level(0.0)).r;
            known += there > 0.05 ? 0.125 : 0.0;
            float part = calm / max(there, 0.05), like = there > 0.05 && abs(part - 1.0) < 0.12 ? 1.0 : 0.0;
            around8 += part * like;
            same += like;
        }
        float bump = heat && same > 7.5 ? 1.0 + clamp((1.0 - around8 / same) * 45.0, -0.55, 0.55) : 1.0;
        shade *= bump;
        // Where two walls meet: 1 / distance is straight along every plane, so only a corner bends it.
        float4 e = float4(depth.sample(blocks, p - float2(far5.x, 0.0), level(0.0)).r, depth.sample(blocks, p + float2(far5.x, 0.0), level(0.0)).r,
                          depth.sample(blocks, p - float2(0.0, far5.y), level(0.0)).r, depth.sample(blocks, p + float2(0.0, far5.y), level(0.0)).r);
        float4 inv = middle / max(e, float4(0.05)), off = abs(inv - 1.0);
        float bend = max(abs(inv.x + inv.y - 2.0), abs(inv.z + inv.w - 2.0));
        float corner = smoothstep(0.022, 0.06, bend) * (1.0 - smoothstep(0.12, 0.2, max(max(off.x, off.y), max(off.z, off.w))));
        float3 green = mix(float3(0.7, 1.0, 0.45), float3(0.25, 0.95, 0.6), smoothstep(0.4, 2.0, middle));
        float3 own = heat ? heatOf(middle) : mix(green, float3(0.2, 0.6, 0.75), smoothstep(2.0, 5.0, middle));
        float reach = exp(-middle * (heat ? 0.07 : 0.13)) * smoothstep(0.0, 0.1, edgeOf(p)) * smoothstep(0.35, 1.0, known);
        float line = min(1.0, edge * (heat ? 0.9 : 0.75) + corner * 0.3), within = smoothstep(0.0, 0.1, edgeOf(p)) * smoothstep(0.35, 1.0, known);
        float3 ink = heat ? float3(1.0) : float3(0.85, 1.0, 0.92);
        if (heat && memory[0].x > 0.5) {
            float3 way = u.toDepth * ray, look = way * (middle / max(0.001, -way.z));
            float4 then = rememberedAt(moved(memory + 1, look), max(0.3, abs(dot(n, normalize(look)))), memory, album);
            float3 was = then.rgb / max(then.a, 0.01);
            if (memory[0].y > 0.5) { // the room as it was in the light, with every bump that is there now; what is new glows
                float3 now = mix(own * shade, ink, line) * reach;
                return float4(mix(now, mix(was * bump, ink, line * 0.4) * within, then.a), within);
            }
            shade *= mix(1.0, 0.25 + 1.5 * sqrt(dot(was, lightOf)), then.a); // the pattern of things under the colour of their distance
        }
        return float4(mix(own * shade, ink, line) * reach, within);
    }

    static float luck(float3 p) {
        p = fract(p * 0.3183099 + 0.1) * 17.0;
        return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
    }

    static float hills(float a, float k) { // sharp tops, round valleys; every number ends in .5 and closes behind you
        return 1.0 - abs(sin(a * 2.5 + k)) * 0.75 - abs(sin(a * 5.5 + k * 2.1)) * 0.45 - abs(sin(a * 12.5 + k * 3.7)) * 0.22 - abs(sin(a * 29.5 + k * 1.3)) * 0.1;
    }

    // A lake at night between mountains, painted by the formula: d is a direction in the world.
    static float3 skyAt(float3 d, float seconds) {
        float yaw = atan2(d.x, -d.z), water = step(d.y, 0.0), rise = abs(d.y);
        float wave = 0.5 * sin(seconds * 1.3 + 9.0 * yaw + 1.2 / max(0.08, rise)) + 0.3 * sin(95.0 * rise + 13.0 * yaw - seconds * 1.7) + 0.2 * sin(170.0 * rise - 22.0 * yaw + seconds * 2.3);
        float up = clamp(rise + water * 0.022 * smoothstep(0.0, 0.25, rise) * wave, 0.0, 1.0), blur = 0.0015 + water * 0.007;
        float3 r = normalize(float3(d.x, up, d.z));
        float3 c = mix(float3(0.13, 0.11, 0.24), float3(0.012, 0.022, 0.07), smoothstep(0.0, 0.55, up)) + float3(0.32, 0.14, 0.10) * exp(-up * 9.0);
        float band = dot(r, float3(0.62, 0.35, 0.70)); // the Milky Way
        band = exp(-band * band * 14.0);
        c += float3(0.03, 0.03, 0.05) * band * smoothstep(0.1, 0.5, up);
        float moon = dot(normalize(float3(d.x, mix(up, 0.42, 0.6 * water), d.z)), float3(-0.3492, 0.4191, -0.8381));
        float disc = smoothstep(0.9986, 0.9989, moon) * (1.0 - water);
        float3 grid = r * 60.0;
        float chance = luck(floor(grid) + 7.0);
        float3 more = fract(chance * float3(913.0, 1723.0, 3301.0));
        float star = step(0.95 - 0.04 * band, chance) * (1.0 - smoothstep(0.05, 0.3, length(fract(grid) - 0.32 - 0.36 * more)));
        star *= (0.35 + more.x * more.x * more.x) * (0.8 + 0.2 * sin(seconds * 2.0 + more.y * 40.0)) * smoothstep(0.03, 0.2, up) * (1.0 - 0.85 * water) * (1.0 - smoothstep(0.9975, 0.9985, moon));
        c += star * mix(float3(1.0, 0.86, 0.72), float3(0.78, 0.88, 1.0), more.z);
        c += float3(0.80, 0.82, 0.92) * (0.20 * exp((moon - 1.0) * 60.0) + 0.16 * exp((moon - 1.0) * 700.0));
        c = mix(c, float3(0.97, 0.95, 0.88) * (0.90 + 0.07 * sin(r.x * 60.0 + r.y * 38.0) + 0.04 * sin(r.y * 97.0 - r.x * 41.0 + 2.0)), disc);
        float glint = exp((moon - 1.0) * 420.0) - 0.72 + 0.36 * sin(210.0 * rise + 26.0 * yaw - seconds * 2.0) + 0.36 * sin(157.0 * rise - 43.0 * yaw + sin(19.0 * yaw + seconds) + seconds * 1.5);
        c += float3(0.62, 0.61, 0.60) * water * smoothstep(0.0, 0.5, glint);
        float behind = 0.13 + 0.085 * hills(yaw, 1.0), front = 0.05 + 0.04 * hills(yaw * 2.0, 4.0);
        c = mix(c, float3(0.065, 0.068, 0.14) + float3(0.075, 0.055, 0.085) * (1.0 - min(1.0, up / behind)), 1.0 - smoothstep(behind - blur, behind + blur, up));
        c = mix(c, float3(0.018, 0.024, 0.05) + float3(0.03, 0.03, 0.05) * exp(-rise * 45.0), 1.0 - smoothstep(front - blur, front + blur, up));
        return mix(c, c * 0.6 + float3(0.0, 0.008, 0.018), water) + (luck(d * 911.0) - 0.5) / 255.0; // the noise hides the steps of 8 bits
    }

    // The camera's picture in 64 x 48 points: the light that goes on beyond its edge is taken from here.
    // a: 1 / distance, smoothed. Right only where the LiDAR's map lies exactly over the picture, as ARKit gives it.
    fragment float4 haze(Corner in [[stage_in]],
                         constant Uniforms &u [[buffer(0)]],
                         texture2d<float> video [[texture(0)]],
                         texture2d<float> depth [[texture(1)]],
                         texture2d<float> tint [[texture(3)]]) {
        float2 p = float2(in.pos.x + 1.0, 1.0 - in.pos.y) * 0.5;
        float nearness = 0.0, known = 0.0;
        for (int i = 0; i < 25; i++) {
            float2 beside = (float2(float(i % 5), float(i / 5)) - 2.0) * float2(0.014, 0.018);
            float metres = depth.sample(blocks, clamp(p + beside, 0.0, 1.0), level(0.0)).r * u.show.y;
            if (metres > 0.05) { nearness += 1.0 / max(0.55, metres); known += 1.0; }
        }
        float3 sum = float3(0.0);
        for (int i = 0; i < 64; i++) {
            float2 aside = (float2(float(i % 8), float(i / 8)) - 3.5) / 8.0;
            sum += rawAt(video, tint, p + aside / float2(64.0, 48.0), u);
        }
        return float4(sum / 64.0, known > 0.5 ? nearness / known : 0.35);
    }

    // The live picture. Beyond the camera's edge its own light goes on, softer and darker the further
    // out: always from this very moment, without stripes and without a visible border.
    static float3 around(texture2d<float> video, texture2d<float> tint, texture2d<float> light, float2 p, float2 fine, constant Uniforms &u) {
        float sharp = smoothstep(0.0, 0.04, edgeOf(p));
        float3 seen = float3(0.0);
        if (sharp > 0.0) seen = u.dark.y > 0.5 ? calmAt(video, tint, p, u) : lift(crispAt(video, tint, p, fine, u), u);
        if (sharp >= 1.0) return livelyAt(seen, light, p, u);
        float2 rim = clamp(p, 0.0, 1.0);
        float beyond = length((p - rim) * float2(1.0, 0.75)); // round corners
        float wide = 0.02 + min(0.12, beyond * 0.6), coarse = min(2.5, beyond * 14.0);
        float2 middle = rim + (0.5 - rim) * min(0.3, beyond);
        float3 sum = float3(0.0);
        for (int i = 0; i < 12; i++) {
            float r = wide * sqrt((float(i) + 0.5) / 12.0), a = float(i) * 2.39996;
            sum += light.sample(soft, middle + r * float2(cos(a) * 0.75, sin(a)), level(coarse)).rgb;
        }
        float3 glow = lift(sum / 12.0, u) * exp(-7.0 * beyond * beyond);
        glow = max(glow + (luck(float3(p * 911.0, 1.0)) - 0.5) / 255.0, 0.0); // hides the steps of 8 bits
        return livelyAt(mix(glow, seen, sharp), light, rim, u);
    }
    // The room.
    fragment float4 picture(Corner in [[stage_in]],
                            constant Uniforms &u [[buffer(0)]],
                            constant float4 *memory [[buffer(1)]],
                            texture2d_array<float> album [[texture(5)]],
                            texture2d<float> wide [[texture(6)]],
                            texture2d<float> video [[texture(0)]],
                            texture2d<float> depth [[texture(1)]],
                            texture2d<float> closer [[texture(2)]],
                            texture2d<float> tint [[texture(3)]],
                            texture2d<float> light [[texture(4)]]) {
        float3 ray = rayAt(in.pos, u), eye = steppedAt(ray, u, light);
        float2 at = cameraAt(eye, u), fine = fwidth(at); // asked for before anything branches

        // Turned to where the head is now.
        // Another place around you: your hands stay in front of it, and everything you could bump into.
        // Where it hides the room completely, the room is not worked out at all: that keeps the phone cooler.
        bool elsewhere = u.place.x > 0.001 || u.place.y > 0.001;
        float close = elsewhere ? nearAt(eye, u, depth) : 1.0;
        float3 colour = float3(0.0);
        if (close > 0.0 || u.place.x < 0.999) {
            colour = around(video, tint, light, at, fine, u) * u.show.x;
            if (u.dark.z > 0.001) {
                float unseen = 1.0 - smoothstep(0.1, 0.4, dot(colour, lightOf)); // only where the camera sees nothing
                if (unseen > 0.0) {
                    float4 felt = shapesAt(eye, u, depth, memory, album);
                    if (memory[0].w > 0.5 && felt.a < 0.99) felt.rgb += beyondAt(ray, memory, wide, album) * (1.0 - felt.a);
                    colour = max(colour, felt.rgb * unseen * u.dark.z);
                }
            }
        }
        // While you scan: blue is what is not remembered yet. Closer than an arm's length there are only your hands.
        if (memory[0].z > 0.001) {
            float2 spot = placeIn(u.depth, u.toDepth * eye);
            float metres = inside(spot) > 0.5 && u.show.y > 0.5 ? depthAt(depth, spot) : 0.0;
            float open = smoothstep(0.6, 0.8, metres) * (1.0 - smoothstep(4.3, 4.6, metres));
            if (open > 0.0) {
                float3 way = u.toDepth * eye;
                open *= 1.0 - rememberedAt(moved(memory + 1, way * (metres / max(0.001, -way.z))), 0.35, memory, album).a;
            }
            float lines = smoothstep(0.35, 0.5, abs(fract((ray.x + ray.y) * 14.0 - u.place.z * 0.6) - 0.5));
            float3 blue = colour * float3(0.35, 0.55, 0.9) + float3(0.03, 0.2, 0.55) * (0.55 + 0.45 * lines);
            colour = mix(colour, blue, open * memory[0].z);
        }
        if (elsewhere) {
            float3 other = colour * (1.0 - u.place.y);
            if (u.place.x > 0.001) other = mix(other, skyAt(normalize(u.sky * ray), u.place.z), u.place.x);
            colour = mix(other, colour, close);
        }

        if (u.show.z > 0.5 && u.show.z < 1.5) {
            float metres = metresAt(eye, u, depth);
            if (metres > 0.0) colour = mix(colour, colourOf(metres), 0.55);
        }

        // The binoculars: a round glass in the middle. The hand is still followed in the wide picture.
        if (u.binoculars.x > 0.5) {
            float away = length(ray.xy);
            float glass = 1.0 - smoothstep(u.binoculars.y - 0.005, u.binoculars.y, away);
            if (glass > 0.0) {
                float3 near = float3(ray.xy / u.binoculars.x, -1.0);
                float2 there = clamp(cameraAt(near, u), 0.0, 1.0);
                float3 seen = livelyAt(lift(largeAt(video, tint, there, u), u), light, there, u) * u.show.x;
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
                         texture2d<float> light [[texture(4)]]) {
        float3 ray = rayAt(in.pos, u);
        float3 q = w.place * (ray - float3(toNose(in.pos, u) * w.look.x, 0.0, 0.0));
        float2 at = q.xy / (abs(q.z) < 1e-4 ? 1e-4 : q.z);
        // Letters are drawn two or three times larger than they are seen. Four sharp looks inside every dot of the screen
        // keep them clear; one look into a smaller copy would blur them, and one sharp look would flicker.
        float4 colour = float4(0.0);
        float2 across = dfdx(at), along = dfdy(at);
        if (u.binoculars.w > 0.5) colour = content.sample(soft, clamp(at, 0.0, 1.0), bias(-0.4));
        else {
            const float2 looks[4] = { float2(0.125, -0.375), float2(0.375, 0.125), float2(-0.125, 0.375), float2(-0.375, -0.125) };
            for (int i = 0; i < 4; i++) colour += 0.25 * content.sample(soft, clamp(at + looks[i].x * across + looks[i].y * along, 0.0, 1.0), bias(-1.0));
        }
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
        float3 eye = steppedAt(ray, u, light);
        float metres = metresAt(eye, u, depth);
        if (metres > 0.1 && metres < min(0.8, w.look.y - 0.1)) visible *= 0.5;
        // A window in the next room does not shine through the wall.
        if (metres > 0.8 && q.z > 0.0) visible *= 1.0 - smoothstep(0.4, 0.8, 1.0 / q.z - metres) * smoothstep(1.6, 2.2, 1.0 / q.z) * (1.0 - u.place.x); // over the lake there are no walls
        if (visible <= 0.0) return float4(0.0);
        // Frosted glass: the room behind the window, blurred. Nothing of it is seen through a full colour.
        float glass = smoothstep(0.0, 0.45, colour.a);
        float3 room = float3(0.0);
        if (glass > colour.a) {
            float2 middle = cameraAt(eye, u);
            // From the tiny picture: it is blurred already, so fewer looks give the same glass, and each of them costs next to nothing.
            for (int i = 0; i < 12; i++) {
                float r = 0.04 * sqrt((float(i) + 0.5) / 12.0), a = float(i) * 2.39996;
                room += lift(light.sample(soft, clamp(middle + r * float2(cos(a) * 0.75, sin(a)), 0.0, 1.0), level(0.0)).rgb, u);
            }
            room *= u.show.x / 12.0 * (1.0 - u.place.y);
            if (u.place.x > 0.001) room = mix(room, skyAt(normalize(u.sky * ray), u.place.z), u.place.x);
        }
        float3 shown = colour.rgb + room * (glass - colour.a) * 1.15;
        return float4(max(shown, colour.rgb), max(glass, colour.a)) * visible;
    }

    // The finger: a dot with a ring that fills up. Grey: the hand is seen, but no finger points.
    // On a button (dark.w) only a small dot is left: the button fills by itself, and its name must stay readable.
    fragment float4 cursor(Corner in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
        float3 ray = rayAt(in.pos, u);
        float2 delta = ray.xy - float2(toNose(in.pos, u) * u.optics.y, 0.0) - u.cursor.xy;
        float away = length(delta);
        if (away > 0.08) return float4(0.0);
        float points = u.show.w, free = 1.0 - u.dark.w, small = 0.6 + 0.4 * free;
        float spot = 1.0 - smoothstep(0.014 * small, 0.018 * small, away);
        float rim = 1.0 - smoothstep(0.005, 0.009, abs(away - 0.046));
        float turn = fract(atan2(delta.x, delta.y) / 6.2831853 + 1.0);
        float filled = step(turn, u.cursor.z) * step(0.001, u.cursor.z);
        float shade = (1.0 - smoothstep(0.05, 0.07, away)) * 0.4 * free;
        float3 blue = float3(0.25, 0.7, 1.0);
        float line = max(spot * (0.4 + 0.6 * points), rim * points * free * (0.35 + 0.65 * filled));
        float3 ink = mix(float3(1.0), blue, rim * filled);
        if (u.optics.w > 0.5) { // in the shooting gallery: a thin sight with a dark edge, green, because the targets are red and gold
            float bars = max(min(abs(delta.x), abs(delta.y)), max(0.034 - away, away - 0.07));
            float gap = min(max(0.0, min(away - 0.004, bars)), abs(away - 0.046));
            line = 1.0 - smoothstep(0.0022, 0.0042, gap);
            shade = (1.0 - smoothstep(0.004, 0.009, gap)) * 0.55;
            ink = float3(0.35, 1.0, 0.5);
        }
        float alpha = line + shade * (1.0 - line);
        return float4(ink * line, alpha) * u.cursor.w;
    }

    // The dots beside the windows and on your fingers. list[0].x: how many.
    // Then two for each: x, y at z = -1, radius, parallax; colour, how clear.
    fragment float4 dots(Corner in [[stage_in]], constant Uniforms &u [[buffer(0)]], constant float4 *list [[buffer(1)]]) {
        float2 ray = rayAt(in.pos, u).xy;
        float nose = toNose(in.pos, u);
        float4 sum = float4(0.0);
        int count = int(list[0].x);
        for (int i = 0; i < count; i++) {
            float4 at = list[1 + i * 2], look = list[2 + i * 2];
            float away = length(ray - float2(nose * at.w, 0.0) - at.xy) / at.z;
            if (away > 2.0) continue;
            float spot = 1.0 - smoothstep(0.85, 1.05, away), shade = (1.0 - smoothstep(0.9, 2.0, away)) * 0.4;
            sum += float4(look.rgb * spot, spot + shade * (1.0 - spot)) * look.a * (1.0 - sum.a);
        }
        return sum;
    }

    // A line in the air: a ribbon that always turns its flat side to you and is lit like a tube.
    struct Stroke {
        float4x4 place;  // line -> view
        float4 paint;    // its colour
        float4 how;      // half its width, how many points, which eye (1 left, -1 right, 0 the only one), 0
    };

    struct Thread {
        float4 position [[position]];
        float3 at;       // in view space
        float2 across;   // -1...1 across the line, and beyond its ends
    };

    vertex Thread threadCorner(uint id [[vertex_id]],
                               constant Uniforms &u [[buffer(0)]],
                               constant Stroke &s [[buffer(1)]],
                               device const float3 *points [[buffer(2)]]) {
        int count = int(s.how.y), spot = int(id / 2) - 1, i = clamp(spot, 0, count - 1); // one more at each end, for the round ends
        float3 p = (s.place * float4(points[i], 1.0)).xyz;
        float3 way = (s.place * float4(points[min(i + 1, count - 1)] - points[max(i - 1, 0)], 0.0)).xyz;
        float3 toEye = -p / max(0.001, length(p));
        float3 side = cross(way, toEye);
        float wide = length(side);
        side = wide > 1e-6 ? side / wide : normalize(cross(float3(1.0, 0.0, 0.0), toEye));
        float3 along = cross(toEye, side);
        Thread out;
        out.across = float2((id & 1) == 0 ? -1.0 : 1.0, spot < 0 ? -1.0 : spot >= count ? 1.0 : 0.0);
        p += (side * out.across.x + along * out.across.y) * s.how.x;
        out.at = p;
        // The way of the lens, the other way round: see EyeMap.
        float w = -p.z, safe = max(w, 0.03);
        float2 flat = float2(p.x + s.how.z * u.optics.z * safe / max(0.25, safe), p.y) / u.layout.z;
        float away = min(30.0, length(flat) / safe), q = away;
        for (int n = 0; n < 10; n++) q -= (q * (1.0 + u.optics.x * q * q) - away) / (1.0 + 3.0 * u.optics.x * q * q);
        flat *= away > 1e-5 ? q / away : 1.0;
        out.position = float4(flat.x / u.layout.y + s.how.z * u.layout.w * w, flat.y, w * 0.5, w);
        return out;
    }

    fragment float4 threadLight(Thread in [[stage_in]],
                                constant Uniforms &u [[buffer(0)]],
                                constant Stroke &s [[buffer(1)]],
                                texture2d<float> depth [[texture(1)]]) {
        float d = length(in.across), fine = max(0.02, fwidth(d));
        float a = 1.0 - smoothstep(1.0 - fine, 1.0 + 0.2 * fine, d);
        if (a <= 0.0) discard_fragment();
        float up = sqrt(max(0.0, 1.0 - d * d));
        float3 paint = s.paint.rgb * (0.62 + 0.42 * up) + 0.35 * pow(up, 14.0);
        float away = -in.at.z, metres = metresAt(float3(in.at.xy / max(0.05, away), -1.0), u, depth);
        if (metres > 0.1 && (u.place.x < 0.5 || metres < u.place.w)) a *= 1.0 - 0.9 * smoothstep(0.05, 0.16, away - metres); // your hand or the sofa is in front
        return float4(saturate(paint) * a, a);
    }

    // The little model of the flat: every piece of the scan is a dot. The same as Speck in Plan.swift.
    struct Speck {
        float4 place; // w: the colour, four bytes
        float4 side;  // where it faces; 0: to all sides
    };

    struct Small {
        float4x4 place; // the room -> the view, much smaller
        float4 how;     // how big a piece is, in metres; which eye; dots of the screen for one metre, a metre away; how far it has appeared
    };

    struct SpeckDot {
        float4 position [[position]];
        float size [[point_size]];
        float3 colour;
        float3 at;
    };

    vertex SpeckDot speckCorner(uint id [[vertex_id]],
                                constant Uniforms &u [[buffer(0)]],
                                constant Small &s [[buffer(1)]],
                                device const Speck *all [[buffer(2)]]) {
        Speck one = all[id];
        float3 p = (s.place * float4(one.place.xyz, 1.0)).xyz, n = (s.place * float4(one.side.xyz, 0.0)).xyz;
        float long_ = length(n), w = -p.z;
        SpeckDot out;
        out.at = p;
        out.size = 1.0;
        out.colour = float3(0.0);
        out.position = float4(0.0, 0.0, -1.0, 1.0); // nowhere
        // Walls that turn their back to you are left out: so you look into the rooms.
        if (w < 0.08 || (long_ > 1e-6 && dot(p, n) > 0.0)) return out;
        uint bits = as_type<uint>(one.place.w);
        float3 paint = float3(float(bits & 255u), float((bits >> 8) & 255u), float((bits >> 16) & 255u)) / 255.0;
        float lit = long_ > 1e-6 ? 0.8 + 0.3 * dot(n / long_, normalize(float3(0.35, 0.8, 0.5))) : 1.0;
        out.colour = saturate(pow(paint, float3(0.85)) * lit + 0.02);
        // The same way through the lens as in threadCorner.
        float2 flat = float2(p.x + s.how.y * u.optics.z * w / max(0.25, w), p.y) / u.layout.z;
        float away = min(30.0, length(flat) / w), q = away;
        for (int i = 0; i < 6; i++) q -= (q * (1.0 + u.optics.x * q * q) - away) / (1.0 + 3.0 * u.optics.x * q * q);
        flat *= away > 1e-5 ? q / away : 1.0;
        out.position = float4(flat.x / u.layout.y + s.how.y * u.layout.w * w, flat.y, w - 0.05, w);
        out.size = clamp(s.how.x / w * s.how.z, 1.0, 40.0) * s.how.w;
        return out;
    }

    fragment float4 speckLight(SpeckDot in [[stage_in]],
                               constant Uniforms &u [[buffer(0)]],
                               texture2d<float> depth [[texture(1)]]) {
        float away = -in.at.z, metres = metresAt(float3(in.at.xy / max(0.05, away), -1.0), u, depth);
        if (metres > 0.1 && metres < away - 0.06) discard_fragment(); // your hand is in front
        return float4(in.colour, 1.0);
    }

    fragment float4 laid(Corner in [[stage_in]], texture2d<float> sheet [[texture(0)]]) {
        return sheet.read(uint2(in.position.xy));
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
            if (d > (how.y > 0.0 ? 2.6 : 1.5)) continue;
            float4 c = float4(0.0);
            if (how.z > 0.5) { // a hole in the wall, with cracks
                float turn = atan2(p.y, p.x) + how.x * 6.2831853, rough = 0.05 * sin(turn * 3.0 + 1.0) + 0.04 * sin(turn * 7.0);
                float hole = 1.0 - smoothstep(0.34 - fine, 0.34 + fine, d + rough), chip = 1.0 - smoothstep(0.54 - fine, 0.54 + fine, d + rough * 2.5);
                float thin = abs(fract(turn * 0.7957747 + 0.12 * sin(d * 9.0)) - 0.5) * d * 1.2566;
                float crack = (1.0 - smoothstep(0.02, 0.02 + fine, thin)) * (1.0 - smoothstep(0.6, 1.2, d + 0.25 * sin(turn * 2.0)));
                float3 plaster = mix(float3(0.12), float3(0.72, 0.70, 0.66) - 0.45 * p.y, chip); // the lower edge catches the light
                c = float4(mix(plaster, float3(0.02), hole), max(max(hole, chip), crack * 0.6) * how.w);
            } else {
                float broken = how.y, cut = 1.0;
                if (broken > 0.0) { // eight pieces fly apart, tumble and fall
                    p.y += broken * broken * 0.8;
                    float part = floor(atan2(p.y, p.x) / 0.7853982), turn = (part + 0.5) * 0.7853982, chance = luck(float3(part, 3.0, 5.0));
                    float2 way = float2(cos(turn), sin(turn));
                    float spin = (chance - 0.5) * 9.0 * broken * broken, s = sin(spin), k = cos(spin);
                    p -= way * (0.65 + broken * (0.8 + 0.7 * chance));
                    p = float2(p.x * k - p.y * s, p.x * s + p.y * k) / (1.0 - 0.3 * broken) + way * 0.65;
                    d = length(p);
                    cut = smoothstep(-fine, fine, (0.3927 - abs(atan2(p.y, p.x) - turn - 0.13 * sin(d * 8.0))) * d);
                }
                float ring = smoothstep(-2.5 * fine, 2.5 * fine, abs(fract(max(d, fine) * 2.5 + 0.25) - 0.5) - 0.25);
                float3 tone = how.x > 0.5 ? float3(0.98, 0.72, 0.12) : float3(0.86, 0.13, 0.11);
                float3 paint = mix(tone, float3(0.97, 0.96, 0.93), ring);
                paint *= 1.0 - 0.18 * smoothstep(-0.6, 1.0, -p.y); // lit from above
                paint = mix(paint, float3(0.12), smoothstep(0.93 - fine, 0.93 + fine, d));
                if (broken > 0.0) paint = mix(paint, float3(1.0), max(0.0, 0.6 - broken * 5.0)); // a white blink at the hit
                float disc = (1.0 - smoothstep(1.0 - fine, 1.0 + fine, d)) * cut;
                float shade = (1.0 - smoothstep(0.9, 1.3, length(p - float2(0.0, -0.08)))) * 0.45 * (1.0 - step(0.001, broken));
                c = float4(paint * disc / max(0.001, max(disc, shade)), max(disc, shade)) * float4(1.0, 1.0, 1.0, (1.0 - smoothstep(0.5, 1.0, broken)) * how.w);
            }
            if (metres > 0.1 && metres < away - 0.3) c.a *= 0.25; // your hand, or somebody in between
            sum += (1.0 - sum.a) * float4(c.rgb * c.a, c.a);
        }
        // The flash at the muzzle.
        if (marks[0].z > 0.0) {
            float2 delta = ray.xy - float2(nose * u.optics.y, 0.0) - marks[0].xy;
            float away = dot(delta, delta), turn = atan2(delta.y, delta.x) + marks[0].z * 2.0;
            float spikes = 0.5 + 0.5 * sin(turn * 7.0), wild = 0.6 + 0.4 * sin(turn * 3.0 + 1.0);
            float star = exp(-away * 90.0 / (0.08 + spikes * spikes * wild)) * 0.75 + exp(-away * 900.0) + 0.1 * exp(-away * 12.0);
            float lit = min(1.0, star * marks[0].z);
            sum.rgb = mix(sum.rgb, float3(1.0, 0.55, 0.16), lit) + float3(0.0, 0.4, 0.7) * lit * lit * lit; // white inside, orange outside
            sum.a = min(1.0, sum.a + lit * 0.7);
        }
        return sum;
    }
    """
}
