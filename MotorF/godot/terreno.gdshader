// Terreno dibujado en la GPU a partir de las texturas que manda Julia (técnica AAA: heightmap
// en textura + desplazamiento en el vertex shader; actualizar el terreno = subir una textura).
shader_type spatial;
render_mode cull_back;

uniform sampler2D alturas : filter_linear, repeat_disable;
uniform sampler2D colores : source_color, filter_linear_mipmap, repeat_disable;
uniform sampler2D detalle : filter_linear_mipmap, repeat_enable;
uniform float tam = 510.0;
uniform float n = 256.0;

varying vec2 uv_t;
varying vec3 pos_mundo;
varying float pendiente;

vec2 a_tex(vec2 uv) { return (uv * (n - 1.0) + 0.5) / n; }

void vertex() {
	vec2 uv = VERTEX.xz / tam + 0.5;
	uv_t = a_tex(uv);
	VERTEX.y = texture(alturas, uv_t).r;
	float e = 1.0 / n;
	float hl = texture(alturas, uv_t - vec2(e, 0.0)).r;
	float hr = texture(alturas, uv_t + vec2(e, 0.0)).r;
	float hd = texture(alturas, uv_t - vec2(0.0, e)).r;
	float hu = texture(alturas, uv_t + vec2(0.0, e)).r;
	float d = tam / (n - 1.0);
	NORMAL = normalize(vec3((hl - hr) / (2.0 * d), 1.0, (hd - hu) / (2.0 * d)));
	pendiente = 1.0 - NORMAL.y;
	pos_mundo = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec4 c = texture(colores, uv_t);
	// detalle a varias escalas para que de cerca no se vea borroso
	float d1 = texture(detalle, pos_mundo.xz * 0.45).r;
	float d2 = texture(detalle, pos_mundo.xz * 0.07).r;
	float d3 = texture(detalle, pos_mundo.xz * 0.011).r;
	vec3 alb = c.rgb * (0.72 + 0.28 * d1 + 0.2 * d2 + 0.12 * d3);
	// roca en lo empinado
	alb = mix(alb, vec3(0.42, 0.40, 0.38) * (0.8 + 0.3 * d1), smoothstep(0.35, 0.6, pendiente) * 0.6);
	ALBEDO = alb;
	float mojado = c.a;
	ROUGHNESS = mix(0.95, 0.12, mojado);   // lo mojado brilla y refleja el cielo
	SPECULAR = mix(0.35, 0.7, mojado);
}
