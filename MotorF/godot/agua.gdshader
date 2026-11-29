// Ríos, lagos y mar como en los juegos AAA:
//  • la superficie es plana y se corta limpia contra la orilla (el terreno la tapa),
//  • se ve el fondo a través del agua, deformado por las olas (refracción),
//  • el color depende del espesor de agua que atraviesa la vista (absorción de Beer-Lambert:
//    lo poco profundo es transparente, lo hondo es verde-azul oscuro),
//  • el reflejo del cielo y del sol lo pone el motor (fresnel: más reflejo al mirar rasante),
//  • olas que se mueven con la corriente real que calcula Julia, espuma en rápidos y orillas.
shader_type spatial;
render_mode cull_disabled, depth_draw_always;

// Julia manda el agua 10 veces por segundo; aquí se mezcla el estado anterior (a) con el nuevo (b)
// para que se mueva suave a 60 fps (interpolación temporal en la GPU).
uniform sampler2D agua_a : filter_linear, repeat_disable;   // r: nivel sobre el suelo, g: profundidad, b: vx, a: vz
uniform sampler2D agua_b : filter_linear, repeat_disable;
uniform sampler2D alturas : filter_linear, repeat_disable;
uniform float mezcla = 1.0;
uniform sampler2D olas : hint_normal, filter_linear_mipmap, repeat_enable;
uniform sampler2D ruido_espuma : filter_linear_mipmap, repeat_enable;
uniform sampler2D pantalla : hint_screen_texture, filter_linear_mipmap;
uniform sampler2D profundidad : hint_depth_texture, filter_nearest;
uniform float tam = 510.0;
uniform float n = 256.0;
uniform vec3 absorcion = vec3(0.45, 0.11, 0.07);   // el rojo se pierde primero (por eso el agua es azul-verde)
uniform vec3 color_hondo = vec3(0.01, 0.06, 0.08);

varying float prof;
varying vec2 flujo;
varying vec3 pos_mundo;

void vertex() {
	vec2 uv = VERTEX.xz / tam + 0.5;
	vec2 uvt = (uv * (n - 1.0) + 0.5) / n;
	vec4 a = mix(texture(agua_a, uvt), texture(agua_b, uvt), mezcla);
	VERTEX.y = texture(alturas, uvt).r + a.r;
	prof = a.g;
	flujo = a.ba;
	pos_mundo = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	if (prof < 0.005) {
		discard;
	}
	// olas que siguen la corriente
	vec2 p = pos_mundo.xz * 0.12;
	vec2 f = clamp(flujo, vec2(-4.0), vec2(4.0));
	vec3 n1 = texture(olas, p - f * TIME * 0.12 + vec2(TIME * 0.015, 0.0)).rgb;
	vec3 n2 = texture(olas, p * 2.3 - f * TIME * 0.2 + vec2(0.0, TIME * 0.02)).rgb;
	vec3 nm = mix(n1, n2, 0.5);
	float v = length(f);
	NORMAL_MAP = nm;
	NORMAL_MAP_DEPTH = clamp(0.35 + v * 0.4, 0.35, 2.0);

	// espesor de agua que atraviesa la mirada (fondo - superficie)
	float d = texture(profundidad, SCREEN_UV).r;
	vec4 fondo_v = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, d, 1.0);
	fondo_v.xyz /= fondo_v.w;
	float espesor = max(-fondo_v.z + VERTEX.z, 0.0);

	// refracción: el fondo se ve desplazado por las olas (menos donde es muy poco profundo)
	vec2 desv = (nm.xy - 0.5) * 0.04 * clamp(espesor, 0.0, 1.0);
	float d2 = texture(profundidad, SCREEN_UV + desv).r;
	vec4 fondo2 = INV_PROJECTION_MATRIX * vec4((SCREEN_UV + desv) * 2.0 - 1.0, d2, 1.0);
	fondo2.xyz /= fondo2.w;
	if (-fondo2.z < -VERTEX.z) {
		desv = vec2(0.0);   // no refractar objetos que están delante del agua
	}
	vec3 fondo = textureLod(pantalla, SCREEN_UV + desv, 0.0).rgb;

	// absorción (Beer-Lambert)
	vec3 transm = exp(-absorcion * espesor);
	vec3 agua = fondo * transm + color_hondo * (1.0 - transm);

	// espuma como en la vida real: solo en rápidos fuertes y en una línea fina en la orilla,
	// en manchas sueltas que viajan con la corriente (no una capa blanca)
	float rn = texture(ruido_espuma, pos_mundo.xz * 0.35 - f * TIME * 0.3).r;
	float rapidos = smoothstep(3.0, 6.0, v) * smoothstep(0.08, 0.3, prof);
	float orilla = 1.0 - smoothstep(0.0, 0.05, espesor);
	float espuma = clamp((rapidos + orilla * 0.6) * smoothstep(0.5, 0.75, rn), 0.0, 1.0) * 0.7;

	ALBEDO = mix(vec3(0.0), vec3(0.85), espuma);
	EMISSION = agua * (1.0 - espuma);
	ROUGHNESS = mix(0.02, 0.5, espuma);
	METALLIC = 0.0;
	SPECULAR = 0.5;
}
