// Cursor sparks: each time the cursor moves, as with every key typed, a few tiny sparks in its
// color fly up out of it, arc over and fade. Each move throws a different handful.

const float DURATION = 0.4;    // 0.1 to 1: seconds the sparks last
const float AMOUNT = 6.0;      // 1 to 16: how many sparks fly each time
const float SIZE = 1.5;        // 0.5 to 3: how far they fly, in cursor heights
const float BRIGHTNESS = 0.8;  // 0 to 1: how bright they are

vec4 addLight(vec4 base, vec3 color, float amount) {
    float alpha = base.a + amount * (1.0 - base.a);
    return vec4(min(base.rgb + color * amount, vec3(alpha)), alpha);
}

float segment(vec2 p, vec2 a, vec2 b) {
    vec2 pa = p - a;
    vec2 ba = b - a;
    float h = clamp(dot(pa, ba) / max(dot(ba, ba), 0.0001), 0.0, 1.0);
    return length(pa - ba * h);
}

// Four numbers from 0 to 1 that look random, the same each time for the same spark and move.
vec4 random4(float n, float seed) {
    vec4 p = fract(vec4(n * 0.1031, n * 0.1030, n * 0.0973, n * 0.1099) + seed * vec4(0.371, 0.613, 0.857, 0.239));
    p += dot(p, p.wzxy + 33.33);
    return fract((p.xxyz + p.yzzw) * p.zywx);
}

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
    vec4 c = texture(iChannel0, fragCoord / iResolution.xy);
    float t = (iTime - iTimeCursorChange) / DURATION;
    if (iCursorVisible == 0 || t >= 1.0 || iCurrentCursor.w <= 0.0) {
        fragColor = c;
        return;
    }
    float h = iCurrentCursor.w;
    vec2 extent = iCurrentCursor.zw * 0.5;
    vec2 center = vec2(iCurrentCursor.x + extent.x, iCurrentCursor.y - extent.y);
    // Far from the cursor no spark can reach, so there's nothing to work out.
    if (length(max(abs(fragCoord - center) - extent, 0.0)) > h * (SIZE + 0.5)) {
        fragColor = c;
        return;
    }
    float radius = max(0.8, h * 0.04);
    float seed = fract(iTimeCursorChange * 7.31) * 97.0;
    float light = 0.0;
    for (int i = 0; i < 16; i++) {
        if (float(i) >= AMOUNT) break;
        vec4 r = random4(float(i) + 1.0, seed);
        // Some burn out sooner than others.
        float life = t / mix(0.55, 1.0, r.w);
        if (life >= 1.0) continue;
        // Out of somewhere on the cursor, upwards and to either side.
        vec2 from = center + extent * (r.xy * 2.0 - 1.0);
        float angle = mix(0.35, 2.79, r.x);
        vec2 dir = vec2(cos(angle), sin(angle));
        float reach = h * SIZE * mix(0.5, 1.0, r.z);
        // Fast at first, slowing, while they fall a little.
        float go = 1.0 - (1.0 - life) * (1.0 - life);
        float lag = max(life - 0.12, 0.0);
        float goLag = 1.0 - (1.0 - lag) * (1.0 - lag);
        vec2 drop = vec2(0.0, h * 0.6);
        vec2 at = from + dir * reach * go - drop * life * life;
        vec2 was = from + dir * reach * goLag - drop * lag * lag;
        float d = segment(fragCoord, was, at);
        float core = 1.0 - smoothstep(radius - 0.75, radius + 0.75, d);
        float halo = exp(-(d * d) / (radius * radius * 9.0)) * 0.3;
        light += (core + halo) * (1.0 - life) * (1.0 - life) * mix(0.5, 1.0, r.y);
    }
    // The brightest bits burn whiter than the rest.
    float amount = min(light * BRIGHTNESS, 1.0);
    vec3 color = mix(iCurrentCursorColor.rgb, vec3(1.0), clamp(light - 0.5, 0.0, 0.5));
    fragColor = addLight(c, color, amount);
}
