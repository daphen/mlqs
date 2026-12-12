#version 440
// WaveWipe: three equal wide bands (translucent dark lead, mid, orange) sweep bottom-left -> top-right
// with ease-in-out over the source; behind the orange band the item is transparent. Compiled with qsb.
layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 itemSize;
    float progress;
    vec4 band0;
    vec4 band1;
    vec4 band2;
};
layout(binding = 1) uniform sampler2D source;

const float WIDTH = 0.2;
const float LEAD_ALPHA = 0.8;

vec4 over(vec4 under, vec4 col, float d, float px) {
    return mix(under, col, clamp(d * px + 0.5, 0.0, 1.0));
}

void main() {
    vec4 c = texture(source, qt_TexCoord0);
    if (progress <= 0.0) { fragColor = c * qt_Opacity; return; }
    if (progress >= 1.0) { fragColor = vec4(0.0); return; }
    vec2 p = qt_TexCoord0 * itemSize;
    float px = itemSize.x + itemSize.y;
    float q = (p.x + itemSize.y - p.y) / px;
    float t = progress * progress * (3.0 - 2.0 * progress);
    float s = t * (1.0 + 3.0 * WIDTH);
    vec4 acc = c;
    acc = over(acc, vec4(band0.rgb, 1.0) * LEAD_ALPHA + acc * (1.0 - LEAD_ALPHA), s - q, px);
    acc = over(acc, band1, s - WIDTH - q, px);
    acc = over(acc, band2, s - 2.0 * WIDTH - q, px);
    acc = over(acc, vec4(0.0), s - 3.0 * WIDTH - q, px);
    fragColor = acc * qt_Opacity;
}
