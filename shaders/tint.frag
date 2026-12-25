#version 440
layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec4 qt_Color;
    vec4 tintColor;
} u;

layout(binding = 1) uniform sampler2D source;

void main() {
    vec4 tex = texture(source, qt_TexCoord0);
    float lum = dot(tex.rgb, vec3(0.299, 0.587, 0.114));
    float a = lum * tex.a * u.qt_Opacity;
    fragColor = vec4(u.tintColor.rgb * a, a);
}
