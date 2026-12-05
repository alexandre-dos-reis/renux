// Cursor lantern: the cursor casts a warm light on the text around it, brightest beside it and
// fading with distance, and it flares up for a moment each time the cursor moves. With a pane
// shader on as well, the glyphs themselves are lit; on its own it is a pool of lamplight.

const float STRENGTH = 0.45;   // 0 to 1: how bright the light is
const float REACH = 3.0;       // 1 to 4: how far it falls, in cursor heights
const float WARMTH = 0.7;      // 0 to 1: from the cursor's own color to warm lamplight
const float FLARE = 0.3;       // 0 to 1: how much brighter it burns for a moment after a move

const vec3 LAMP = vec3(1.0, 0.72, 0.42);

vec4 addLight(vec4 base, vec3 color, float amount) {
    float alpha = base.a + amount * (1.0 - base.a);
    return vec4(min(base.rgb + color * amount, vec3(alpha)), alpha);
}

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
    vec4 c = texture(iChannel0, fragCoord / iResolution.xy);
    if (iCursorVisible == 0 || iCurrentCursor.w <= 0.0) {
        fragColor = c;
        return;
    }
    vec2 extent = iCurrentCursor.zw * 0.5;
    vec2 center = vec2(iCurrentCursor.x + extent.x, iCurrentCursor.y - extent.y);
    float dist = length(max(abs(fragCoord - center) - extent, 0.0));
    float x = dist / (iCurrentCursor.w * REACH);
    if (x >= 1.0) {
        fragColor = c;
        return;
    }
    // Falls off like a real lamp, then eases to nothing at the edge of its reach.
    float edge = 1.0 - x * x;
    float light = edge * edge / (1.0 + 6.0 * x * x);

    // Fresh after a move it burns brighter, and settles back within half a second.
    float since = clamp((iTime - iTimeCursorChange) / 0.5, 0.0, 1.0);
    light *= 1.0 + FLARE * (1.0 - since) * (1.0 - since);

    vec3 tint = mix(iCurrentCursorColor.rgb, LAMP, WARMTH);
    tint /= max(max(tint.r, tint.g), max(tint.b, 0.001));
    float amount = light * STRENGTH;

    // What is drawn here grows brighter and takes on the light's color, so pale glyphs warm up
    // and dark ones stay dark, as under a lamp. The colors stay within what the alpha allows.
    vec3 lit = min(c.rgb * (1.0 + amount), vec3(c.a));
    lit *= mix(vec3(1.0), tint, min(amount, 1.0) * 0.5);

    // And a little light falls on the background too: more where there's nothing to light, so
    // it still shows over a see-through window.
    float wash = amount * (0.12 + 0.35 * (1.0 - c.a));
    fragColor = addLight(vec4(lit, c.a), tint, min(wash, 1.0));
}
