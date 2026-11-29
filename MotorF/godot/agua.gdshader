// Superficie de ríos, lagos y mar. Las olas se mueven siguiendo la corriente real (vx, vz) que
// calcula Julia; espuma donde el agua corre rápido; transparencia según la profundidad.
shader_type spatial;
render_mode blend_mix, cull_disabled, depth_draw_always;

uniform sampler2D agua_tex : filter_linear, repeat_disable;   // r: nivel, g: profundidad, b: vx, a: vz
uniform sampler2D olas : hint_normal, filter_linear_mipmap, repeat_enable;
uniform float tam = 510.0;
uniform float n = 256.0;

varying float prof;
varying vec2 flujo;
varying vec3 pos_mundo;

void vertex() {
	vec2 uv = VERTEX.xz / tam + 0.5;
	vec2 uvt = (uv * (n - 1.0) + 0.5) / n;
	vec4 a = texture(agua_tex, uvt);
	VERTEX.y = a.r;
	prof = a.g;
	flujo = a.ba;
	pos_mundo = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	if (prof < 0.015) {
		discard;
	}
	vec2 p = pos_mundo.xz * 0.12;
	vec2 f = clamp(flujo, vec2(-4.0), vec2(4.0));
	vec3 n1 = texture(olas, p - f * TIME * 0.12 + vec2(TIME * 0.015, 0.0)).rgb;
	vec3 n2 = texture(olas, p * 2.3 - f * TIME * 0.2 + vec2(0.0, TIME * 0.02)).rgb;
	NORMAL_MAP = mix(n1, n2, 0.5);
	float v = length(f);
	NORMAL_MAP_DEPTH = clamp(0.4 + v * 0.4, 0.4, 2.0);
	float t = clamp(prof / 3.0, 0.0, 1.0);
	vec3 color = mix(vec3(0.18, 0.30, 0.28), vec3(0.02, 0.07, 0.11), t);
	float espuma = smoothstep(1.5, 4.0, v) * (0.5 + 0.5 * n1.r);
	ALBEDO = mix(color, vec3(0.9), espuma);
	ALPHA = min(mix(0.30, 0.93, t) + espuma * 0.4, 1.0);
	ROUGHNESS = mix(0.03, 0.4, espuma);
	SPECULAR = 0.6;
}
