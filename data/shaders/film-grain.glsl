// Film grain: a fine, faint noise over the pane, like a photograph on film. It changes a few
// times a second; set SPEED to 0 to hold it still (the pane is still drawn every frame).

const float AMOUNT = 0.05;     // 0 to 0.3: how strong the grain is
const float SIZE = 1.5;        // 1 to 4: how big each grain is, in pixels
const float SPEED = 12.0;      // 0 to 30: how many times a second the grain changes
const float COLOR = 0.0;       // 0 to 1: grey grain, or grain with a little color in it

// A number from 0 to 1 that looks random, for a spot and a moment.
float grain(vec2 spot, float moment, uint salt) {
    uint h = uint(spot.x) * 1973u + uint(spot.y) * 9277u + uint(moment) * 26699u + salt * 104729u;
    h = (h ^ (h >> 15u)) * 0x2c1b3c6du;
    h = (h ^ (h >> 12u)) * 0x297a2d39u;
    h = h ^ (h >> 15u);
    return float(h) / 4294967295.0;
}

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
    vec4 c = texture(iChannel0, fragCoord / iResolution.xy);
    vec2 spot = floor(fragCoord / SIZE);
    float moment = mod(floor(iTime * SPEED), 4096.0);
    // Two draws added make the grain cluster around the middle, softer than plain noise.
    float n = grain(spot, moment, 0u) + grain(spot, moment, 1u) - 1.0;
    vec3 tint = vec3(grain(spot, moment, 2u), grain(spot, moment, 3u), grain(spot, moment, 4u)) * 2.0 - 1.0;
    vec3 noise = mix(vec3(n), tint, COLOR);
    // Scaled by alpha, so see-through parts of the pane stay just as see-through.
    vec3 rgb = c.rgb + noise * AMOUNT * c.a;
    fragColor = vec4(clamp(rgb, vec3(0.0), vec3(c.a)), c.a);
}
