// Graph paper locked to the terminal's cell grid (swap for tft.glsl in config): fine minor lines every few pixels, and
// stronger lines on the top edge of every 5th row and the left edge of every 10th column, on the background only so
// text stays crisp. Sizes are in device pixels (fragCoord), so on a Retina display 2 device pixels make one point.
//
// Shaders get no cell-size uniform, so the cell size and padding below must match the config. Ghostty sizes a cell as
// round(font px * advance) wide and round(round(font px * line height) * (1 + adjust-cell-height)) tall; for Maple Mono at
// 13pt on Retina (26px) that is 16 x 34, and adjust-cell-height = 24% makes it 16 x 42. The inspector (toggle_inspector)
// shows the real cell size if the lines drift. A cell height that is even keeps every 5th row on a minor line.
const float CELL_W = 16.0;         // Terminal cell width in device pixels
const float CELL_H = 42.0;         // Terminal cell height in device pixels
const float PADDING = 6.0;         // window-padding-x/y in device pixels (3pt x 2 on Retina)

const float MINOR_PITCH = 10.0;    // Minor grid pitch in device pixels (6.0 to 14.0; 10.0 is a 5pt grid on Retina)
const float MINOR_WIDTH = 1.0;     // Minor line thickness in device pixels
const float ROW_EVERY = 5.0;       // A row line every this many rows (0.0 turns them off)
const float COL_EVERY = 10.0;      // A column line every this many columns (0.0 turns them off)
const float MAJOR_WIDTH = 2.0;     // Row and column line thickness in device pixels
const float MAJOR_BOOST = 2.0;     // How much stronger a row or column line is than a minor one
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

// 1.0 where coordinate c (whole pixels) is within `width` pixels of the start of a period of `pitch` pixels, else 0.0.
float lineAt(float c, float pitch, float width) {
    return pitch > 0.0 ? step(mod(c, pitch), width - 1.0) : 0.0;
}

// Top-left corner of the cell grid in pixels from the window's top-left, as Ghostty places it with
// window-padding-balance = true: the leftover space is split evenly, but the top gets at most half of
// (both horizontal paddings + one cell width) and the rest goes to the bottom.
vec2 gridOrigin(vec2 res) {
    vec2 cell = vec2(CELL_W, CELL_H);
    vec2 cells = floor((res - 2.0 * PADDING) / cell);
    vec2 balanced = floor((res - cells * cell) / 2.0);
    float maxTop = floor((2.0 * PADDING + CELL_W) / 2.0);
    return vec2(balanced.x, min(balanced.y, maxTop));
}

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
    vec2 res = iResolution.xy;
    vec3 col = texture(iChannel0, fragCoord / res).rgb;

    // How much this pixel is background rather than text: 1.0 on the background, 0.0 on text
    float isBackground = 1.0 - smoothstep(BG_DISTANCE, BG_TEXT_DISTANCE, distance(col, iBackgroundColor));

    // Whole-pixel position relative to the grid's top-left corner, y growing downwards so rows count from the top.
    // fragCoord is a pixel's centre (n + 0.5) with y up, so floor() turns both axes into whole pixel indices.
    vec2 p = floor(vec2(fragCoord.x, res.y - fragCoord.y)) - gridOrigin(res);

    // 1. Minor lines, 2. a line on every ROW_EVERY-th row, 3. a line on every COL_EVERY-th column.
    // A stronger line takes the place of a weaker one under it.
    float bgLuminance = dot(iBackgroundColor, vec3(0.2126, 0.7152, 0.0722));
    float minorStrength = mix(GRID_STRENGTH_DARK, GRID_STRENGTH_LIGHT, smoothstep(0.3, 0.7, bgLuminance));
    float majorStrength = min(minorStrength * MAJOR_BOOST, 0.9);
    float minor = max(lineAt(p.x, MINOR_PITCH, MINOR_WIDTH), lineAt(p.y, MINOR_PITCH, MINOR_WIDTH));
    float major = max(lineAt(p.y, CELL_H * ROW_EVERY, MAJOR_WIDTH), lineAt(p.x, CELL_W * COL_EVERY, MAJOR_WIDTH));
    float strength = max(minor * minorStrength, major * majorStrength);

    // A line keeps LINE_COLOR's share of the light it darkens, so it reads as coloured ink rather than grey
    vec3 ink = mix(vec3(0.0), LINE_COLOR, TINT);
    vec3 lineFactor = 1.0 - strength * (1.0 - ink);

    // Lift the background by the darkening the lines cause on average, so its overall brightness stays where it was
    float minorCover = 1.0 - pow((MINOR_PITCH - MINOR_WIDTH) / MINOR_PITCH, 2.0);
    float rowCover = ROW_EVERY > 0.0 ? MAJOR_WIDTH / (CELL_H * ROW_EVERY) : 0.0;
    float colCover = COL_EVERY > 0.0 ? MAJOR_WIDTH / (CELL_W * COL_EVERY) : 0.0;
    float majorCover = 1.0 - (1.0 - rowCover) * (1.0 - colCover);
    float inkLuminance = dot(1.0 - ink, vec3(0.2126, 0.7152, 0.0722));
    float avgDarkening = (minorCover * minorStrength + majorCover * (majorStrength - minorStrength)) * inkLuminance;
    vec3 gridFactor = lineFactor / (1.0 - avgDarkening);

    col = min(col * mix(vec3(1.0), gridFactor, isBackground), vec3(1.0));

    fragColor = vec4(col, 1.0);
}
