// Graph-paper grid under the text (swap for tft.glsl in config): fine minor lines on every cell, stronger major lines every few cells, tinted
// like a printed grid, on the background only so text stays crisp.
// Sizes are in device pixels (fragCoord), so on a Retina display 2 device pixels make one point.
const float CELL_SIZE = 10.0;      // Minor grid pitch in device pixels (6.0 to 14.0; 10.0 is a 5pt grid on Retina)
const float LINE_WIDTH = 1.0;      // Minor line thickness in device pixels
const float MAJOR_EVERY = 5.0;     // A major line every this many cells (5 or 10 on engineering paper; 1 turns them off)
const float MAJOR_WIDTH = 2.0;     // Major line thickness in device pixels
const float MAJOR_BOOST = 2.0;     // How much stronger a major line is than a minor one
// How much a minor line darkens the background under it (0.0 to 1.0). Light backgrounds show the same darkening far
// more, so they get their own, weaker strength; backgrounds in between blend the two by luminance.
const float GRID_STRENGTH_DARK = 0.25;
const float GRID_STRENGTH_LIGHT = 0.07;
// The ink colour of the lines and how much of it they take (0.0 = plain grey lines, 1.0 = fully tinted).
// Engineering paper is green (0.45, 0.75, 0.55); graph paper blue (0.35, 0.6, 1.0).
const vec3 LINE_COLOR = vec3(0.35, 0.6, 1.0);
const float TINT = 0.6;
// A pixel this close to the terminal background (RGB distance) gets the grid; one past BG_TEXT_DISTANCE is text and is
// left alone. Panels a shade off the background (status line, cursor line) fall in between and still get it.
const float BG_DISTANCE = 0.10;
const float BG_TEXT_DISTANCE = 0.20;
const float BLOOM_STRENGTH = 0.0;  // Glow around bright text (0.08 or so for a phosphor look; 0.0 keeps text crisp)

// 1.0 where pixel coordinate p is within `width` pixels of the start of a period of `pitch` pixels, else 0.0.
// floor() works on whole pixels; fragCoord is a pixel's centre (n + 0.5), so a fract()-based edge test can miss every
// pixel on a small pitch.
float lineAt(vec2 p, float pitch, float width) {
    vec2 pos = mod(floor(p), pitch);
    return max(step(pos.x, width - 1.0), step(pos.y, width - 1.0));
}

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

    // 4. Minor and major lines; a major line takes the place of the minor one under it
    float bgLuminance = dot(iBackgroundColor, vec3(0.2126, 0.7152, 0.0722));
    float minorStrength = mix(GRID_STRENGTH_DARK, GRID_STRENGTH_LIGHT, smoothstep(0.3, 0.7, bgLuminance));
    float majorStrength = min(minorStrength * MAJOR_BOOST, 0.9);
    float minor = lineAt(fragCoord, CELL_SIZE, LINE_WIDTH);
    float major = MAJOR_EVERY > 1.0 ? lineAt(fragCoord, CELL_SIZE * MAJOR_EVERY, MAJOR_WIDTH) : 0.0;
    float strength = max(minor * minorStrength, major * majorStrength);

    // A line keeps LINE_COLOR's share of the light it darkens, so it reads as coloured ink rather than grey
    vec3 ink = mix(vec3(0.0), LINE_COLOR, TINT);
    vec3 lineFactor = 1.0 - strength * (1.0 - ink);

    // Lift the background by the darkening the lines cause on average, so its overall brightness stays where it was
    float minorCover = 1.0 - pow((CELL_SIZE - LINE_WIDTH) / CELL_SIZE, 2.0);
    float majorPitch = CELL_SIZE * MAJOR_EVERY;
    float majorCover = MAJOR_EVERY > 1.0 ? 1.0 - pow((majorPitch - MAJOR_WIDTH) / majorPitch, 2.0) : 0.0;
    float inkLuminance = dot(1.0 - ink, vec3(0.2126, 0.7152, 0.0722));
    float avgDarkening = (minorCover * minorStrength + majorCover * (majorStrength - minorStrength)) * inkLuminance;
    vec3 gridFactor = lineFactor / (1.0 - avgDarkening);

    col = min(col * mix(vec3(1.0), gridFactor, isBackground), vec3(1.0));

    fragColor = vec4(col, 1.0);
}
