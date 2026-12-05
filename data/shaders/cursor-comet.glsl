// Cursor comet: when the cursor jumps, a glowing streak in its color races from where it was to
// where it is, white-hot at the head and thinning towards the tail, then burns out from the
// tail. Moves of a single character, as when typing, leave no streak.

const float DURATION = 0.4;    // 0.1 to 1.2: seconds from the jump until the streak is gone
const float BRIGHTNESS = 0.7;  // 0 to 1: how bright the streak burns
const float WIDTH = 0.35;      // 0.1 to 1: how thick the head is, in cursor heights
const float MIN_JUMP = 1.5;    // 0 to 5: in cursor heights; shorter moves leave no streak

vec4 addLight(vec4 base, vec3 color, float amount) {
    float alpha = base.a + amount * (1.0 - base.a);
    return vec4(min(base.rgb + color * amount, vec3(alpha)), alpha);
}

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
    vec4 c = texture(iChannel0, fragCoord / iResolution.xy);
    float t = (iTime - iTimeCursorChange) / DURATION;
    if (iCursorVisible == 0 || t >= 1.0 || iPreviousCursor.w <= 0.0 || iCurrentCursor.w <= 0.0) {
        fragColor = c;
        return;
    }
    vec2 now = vec2(iCurrentCursor.x + iCurrentCursor.z * 0.5, iCurrentCursor.y - iCurrentCursor.w * 0.5);
    vec2 before = vec2(iPreviousCursor.x + iPreviousCursor.z * 0.5, iPreviousCursor.y - iPreviousCursor.w * 0.5);
    vec2 path = now - before;
    if (length(path) < iCurrentCursor.w * MIN_JUMP) {
        fragColor = c;
        return;
    }
    // The head gets there in the first quarter of the time; the tail follows, slowly at first,
    // so the streak is longest just as the head arrives.
    float head = 1.0 - pow(1.0 - min(t * 4.0, 1.0), 3.0);
    float tail = t * t;

    // How far along the path this point lies, held to the part of the streak still burning.
    float along = clamp(dot(fragCoord - before, path) / dot(path, path), tail, head);
    float d = length(fragCoord - (before + path * along));
    // 0 at the tail, 1 at the head.
    float k = (along - tail) / max(head - tail, 0.0001);

    float w = iCurrentCursor.w * WIDTH * (0.15 + 0.85 * k) * 0.5;
    float core = exp(-(d * d) / (w * w));
    float halo = exp(-(d * d) / (w * w * 9.0));
    float fade = (1.0 - t) * (1.0 - t);
    float amount = (core * 0.85 + halo * 0.3) * k * sqrt(k) * fade * BRIGHTNESS;
    // The middle of it burns whiter than the edges.
    vec3 color = mix(iCurrentCursorColor.rgb, vec3(1.0), core * 0.6);
    fragColor = addLight(c, color, min(amount, 1.0));
}
