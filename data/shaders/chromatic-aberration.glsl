// Chromatic aberration: red and blue slip a little apart from green, more toward the edges, as
// through a cheap lens or an old CRT whose colors don't quite line up. Nothing moves, so it
// costs nothing between frames.

const float STRENGTH = 2.0;    // 0 to 8: how far the colors part at the corners, in pixels
const float MIDDLE = 0.2;      // 0 to 1: how much they part in the middle too
const float FALLOFF = 2.0;     // 1 to 4: how quickly the split grows toward the edges

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
    vec2 uv = fragCoord / iResolution.xy;
    // From the middle (0) to the corners (1), and the way out from the middle.
    vec2 p = uv * 2.0 - 1.0;
    float edge = pow(clamp(length(p) * 0.70710678, 0.0, 1.0), FALLOFF);
    vec2 shift = p * 0.70710678 * STRENGTH * edge + vec2(STRENGTH * MIDDLE * 0.5, 0.0);
    shift /= iResolution.xy;
    // Each color is taken from its own spot, along with that spot's alpha, so the edges of
    // letters keep their color instead of turning dark or bright.
    vec4 r = texture(iChannel0, clamp(uv + shift, 0.0, 1.0));
    vec4 g = texture(iChannel0, uv);
    vec4 b = texture(iChannel0, clamp(uv - shift, 0.0, 1.0));
    float alpha = max(g.a, max(r.a, b.a));
    fragColor = vec4(r.r, g.g, b.b, alpha);
}
