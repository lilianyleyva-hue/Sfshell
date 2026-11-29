// Copas de árbol: forma irregular, movimiento con el viento y luz que atraviesa las hojas.
shader_type spatial;
render_mode cull_back;

uniform sampler2D ruido : filter_linear_mipmap, repeat_enable;
uniform float viento = 1.0;

varying vec3 wpos;

void vertex() {
	vec3 w = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float n = texture(ruido, w.xz * 0.06 + vec2(w.y * 0.04)).r;
	VERTEX += NORMAL * (n - 0.5) * 0.35;
	float s = sin(TIME * 1.3 + w.x * 0.07 + w.z * 0.05) * 0.03 * viento * max(VERTEX.y + 1.0, 0.0);
	VERTEX.x += s;
	VERTEX.z += s * 0.6;
	wpos = w;
}

void fragment() {
	float n = texture(ruido, wpos.xz * 0.9 + vec2(wpos.y * 0.7)).r;
	ALBEDO = COLOR.rgb * (0.55 + 0.75 * n);
	ROUGHNESS = 0.8;
	SPECULAR = 0.25;
	BACKLIGHT = COLOR.rgb * 0.4;   // el sol atraviesa las hojas
}
