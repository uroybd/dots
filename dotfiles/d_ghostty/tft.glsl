// LCD pixel-grid under the text: thin dark lines on a fixed grid over the background only, so text stays crisp.
// Sizes are in device pixels (fragCoord), so on a Retina display 2 device pixels make one point.
const float CELL_SIZE = 10.0;      // Grid pitch in device pixels (6.0 to 14.0; 10.0 is a 5pt grid on Retina)
const float LINE_WIDTH = 1.0;      // Grid line thickness in device pixels
// How much a grid line darkens the background under it (0.0 to 1.0). Light backgrounds show the same darkening far
// more, so they get their own, weaker strength; backgrounds in between blend the two by luminance.
const float GRID_STRENGTH_DARK = 0.25;
const float GRID_STRENGTH_LIGHT = 0.07;
// A pixel this close to the terminal background (RGB distance) gets the grid; one past BG_TEXT_DISTANCE is text and is
// left alone. Panels a shade off the background (status line, cursor line) fall in between and still get it.
const float BG_DISTANCE = 0.10;
const float BG_TEXT_DISTANCE = 0.20;
const float BLOOM_STRENGTH = 0.0;  // Glow around bright text (0.08 or so for a phosphor look; 0.0 keeps text crisp)
const float VIGNETTE = 0.20;       // Corner darkening (0.0 to 1.0)

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
    vec2 res = iResolution.xy;
    vec2 uv = fragCoord / res;

    // 1. The terminal as rendered, at full resolution
    vec3 col = texture(iChannel0, uv).rgb;

    // 2. How much this pixel is background rather than text: 1.0 on the background, 0.0 on text
    float isBackground = 1.0 - smoothstep(BG_DISTANCE, BG_TEXT_DISTANCE, distance(col, iBackgroundColor));

    // 3. Optional glow from the neighbouring pixels
    if (BLOOM_STRENGTH > 0.0) {
        vec2 px = 1.0 / res;
        vec3 glow = (
            texture(iChannel0, uv + vec2(px.x, 0.0)).rgb +
            texture(iChannel0, uv - vec2(px.x, 0.0)).rgb +
            texture(iChannel0, uv + vec2(0.0, px.y)).rgb +
            texture(iChannel0, uv - vec2(0.0, px.y)).rgb
        ) * 0.25;
        col += glow * BLOOM_STRENGTH;
    }

    // 4. Grid lines: the first LINE_WIDTH device pixels of every CELL_SIZE row and column, on the background only.
    // floor() works on whole pixels; fragCoord is a pixel's centre (n + 0.5), so a fract()-based edge test can miss
    // every pixel on a small pitch.
    vec2 cellPos = mod(floor(fragCoord), CELL_SIZE);
    float onLine = max(step(cellPos.x, LINE_WIDTH - 1.0), step(cellPos.y, LINE_WIDTH - 1.0));
    // The lines cover this share of the background; lifting it by the darkening they cause on average keeps its
    // overall brightness where it was, so only the grid shows.
    float bgLuminance = dot(iBackgroundColor, vec3(0.2126, 0.7152, 0.0722));
    float strength = mix(GRID_STRENGTH_DARK, GRID_STRENGTH_LIGHT, smoothstep(0.3, 0.7, bgLuminance));
    float coverage = 1.0 - pow((CELL_SIZE - LINE_WIDTH) / CELL_SIZE, 2.0);
    float gridFactor = (1.0 - strength * onLine) / (1.0 - strength * coverage);
    col = min(col * mix(1.0, gridFactor, isBackground), vec3(1.0));

    // 5. Corner vignette
    vec2 centered = uv - 0.5;
    col *= 1.0 - VIGNETTE * dot(centered, centered) * 2.0;

    fragColor = vec4(col, 1.0);
}
