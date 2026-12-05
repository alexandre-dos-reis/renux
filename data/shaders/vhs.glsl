// VHS: color smears a little to the right as on a worn tape, a faint band of static rolls slowly
// up the pane, and now and then a thin strip of lines slips sideways for a moment. Gentle on
// purpose, so text stays easy to read; it moves, so the pane is drawn every frame.

const float BLEED = 2.0;       // 0 to 6: how far color smears to the right, in pixels
const float NOISE = 0.06;      // 0 to 0.4: how bright the rolling band of static is
const float TEARING = 0.3;     // 0 to 1: how often and how far lines slip; 0 for never

// A number from 0 to 1 that looks random, for a few whole numbers.
float chance(float a, float b, float c) {
    uint h = uint(a) * 1973u + uint(b) * 9277u + uint(c) * 26699u;
    h = (h ^ (h >> 15u)) * 0x2c1b3c6du;
    h = (h ^ (h >> 12u)) * 0x297a2d39u;
    h = h ^ (h >> 15u);
    return float(h) / 4294967295.0;
}

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
    vec2 px = 1.0 / iResolution.xy;
    vec2 uv = fragCoord * px;

    // Every few seconds a roll of the dice: on a hit, a thin strip slips for a quarter second.
    float slot = mod(floor(iTime / 4.0), 4096.0);
    float into = mod(iTime, 4.0);
    if (chance(slot, 1.0, 0.0) < TEARING && into < 0.25) {
        float top = chance(slot, 2.0, 0.0) * iResolution.y;
        float tall = 6.0 + 30.0 * chance(slot, 3.0, 0.0);
        float inside = step(top, fragCoord.y) * step(fragCoord.y, top + tall);
        float jag = chance(slot, floor(fragCoord.y / 2.0), 4.0);
        float fade = sin(into / 0.25 * 3.14159265);
        uv.x -= inside * fade * TEARING * (4.0 + 10.0 * jag) * px.x;
    }

    // The sharp picture, and a smear of the pixels to its left for the color to trail from.
    vec4 c = texture(iChannel0, clamp(uv, 0.0, 1.0));
    vec4 smear = c * 0.4;
    float total = 0.4;
    for (int i = 1; i <= 4; i++) {
        float w = 0.4 - 0.08 * float(i);
        smear += texture(iChannel0, clamp(uv - vec2(float(i) * BLEED * 0.5 * px.x, 0.0), 0.0, 1.0)) * w;
        total += w;
    }
    smear /= total;
    // Green carries most of the brightness, so it stays sharp; red and blue take the smear.
    float alpha = max(c.a, smear.a);
    vec3 rgb = vec3(smear.r, c.g, smear.b);

    // The band of static, rolling slowly from the bottom to the top.
    float roll = fract(iTime * 0.04) * (iResolution.y + 160.0) - 80.0;
    float band = exp(-pow((fragCoord.y - roll) / 40.0, 2.0));
    float hiss = chance(floor(fragCoord.x / 2.0), floor(fragCoord.y), mod(floor(iTime * 24.0), 4096.0));
    rgb += vec3(hiss * band * NOISE * alpha);

    fragColor = vec4(min(rgb, vec3(alpha)), alpha);
}
