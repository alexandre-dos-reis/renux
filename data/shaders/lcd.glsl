// LCD: the pane looks like a close-up of a screen, each dot split into red, green and blue
// stripes with faint lines between the rows. Nothing moves, so it costs nothing between frames.

const float SIZE = 3.0;        // 2 to 9: how wide each dot is, in pixels
const float STRENGTH = 0.4;    // 0 to 1: how strongly each stripe keeps to its own color
const float GRID = 0.2;        // 0 to 0.6: how dark the lines between rows of dots get

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
    vec4 c = texture(iChannel0, fragCoord / iResolution.xy);
    // Three soft stripes across each dot, a third of a dot apart.
    float x = (fragCoord.x - 0.5) / SIZE * 6.28318531;
    vec3 stripe = 0.5 + 0.5 * cos(x - vec3(0.0, 2.09439510, 4.18879020));
    vec3 mask = 1.0 - STRENGTH * (1.0 - stripe);
    // Brighter overall, to make up for the light the stripes hold back.
    mask /= 1.0 - STRENGTH * 0.5;
    float row = pow(0.5 + 0.5 * cos((fragCoord.y - 0.5) / SIZE * 6.28318531), 6.0);
    vec3 rgb = c.rgb * mask * (1.0 - GRID * row);
    fragColor = vec4(min(rgb, vec3(c.a)), c.a);
}
