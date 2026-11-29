extends Node3D
## Dibuja el mundo que simula MotorF (Julia) con técnicas AAA y le manda comandos.
## Toda la física, química, líquidos, clima y el mundo infinito están en Julia: aquí no se
## simula nada, solo se dibuja (sombras por GPU con penumbra real, iluminación global SDFGI,
## reflejos, niebla volumétrica, miles de árboles con MultiMesh, partículas por GPU).
##
## PARA USTEDES (modelos propios, p. ej. sus chimpancés):
##   ESCENAS_CUERPO["chimpance"] = "res://modelos/chimpance.tscn"
## El modelo sigue la posición y rotación del cuerpo físico. Si su script tiene
## `func estado_fisico(datos: Dictionary)` se le llama cada cuadro con mojado, temperatura...

const HOST := "127.0.0.1"
const PUERTO := 9050

var ESCENAS_CUERPO := {
	# "chimpance": "res://modelos/chimpance.tscn",
}

var tcp := StreamPeerTCP.new()
var buf := PackedByteArray()
var origen := Vector2.ZERO
var conectado := false
var reconectar := 0.0

var sol: DirectionalLight3D
var env: Environment
var cielo: ProceduralSkyMaterial
var camara: Camera3D
var terreno: MeshInstance3D
var agua: MeshInstance3D
var mat_terreno: ShaderMaterial
var mat_agua: ShaderMaterial
var mat_copa: ShaderMaterial
var tex_alturas: ImageTexture
var tex_colores: ImageTexture
var tex_agua_a: ImageTexture
var tex_agua_b: ImageTexture
var img_agua: Image
var n_agua := 0
var pos_agua := Vector2(INF, INF)
var t_agua := 0.0
var intervalo_agua := 0.1
var n_actual := 0
var troncos: MultiMeshInstance3D
var copas: MultiMeshInstance3D
var lluvia: GPUParticles3D
var mat_lluvia: ParticleProcessMaterial
var gota_lluvia: QuadMesh
var choque_lluvia: GPUParticlesCollisionHeightField3D
var gotas_fluido: MultiMeshInstance3D
var fuegos: Array[GPUParticles3D] = []
var luces_fuego: Array[OmniLight3D] = []
var rayo_luz: OmniLight3D
var destello := 0.0
var cuerpos := {}
var hud: Label
var info := {}
var registro: Array[String] = []
var yaw := 0.0
var pitch := -0.35
var mirando := false
var reloj_foco := 0.0
var tormenta_on := false
var escala_rapida := false
var nevando := false


func _ready() -> void:
	crear_entorno()
	crear_terreno_y_agua()
	crear_bosque()
	crear_particulas()
	camara = Camera3D.new()
	camara.far = 4000.0
	camara.near = 0.05
	camara.position = Vector3(0, 80, 0)
	add_child(camara)
	camara.make_current()
	var capa := CanvasLayer.new()
	hud = Label.new()
	hud.position = Vector2(12, 8)
	hud.add_theme_font_size_override("font_size", 15)
	hud.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.8))
	capa.add_child(hud)
	add_child(capa)
	conectar()


func conectar() -> void:
	tcp = StreamPeerTCP.new()
	tcp.connect_to_host(HOST, PUERTO)


func enviar(s: String) -> void:
	if conectado:
		tcp.put_data((s + "\n").to_utf8_buffer())


# ─────────────────────────── Escena ───────────────────────────

func crear_entorno() -> void:
	var we := WorldEnvironment.new()
	env = Environment.new()
	env.background_mode = Environment.BG_SKY
	cielo = ProceduralSkyMaterial.new()
	var sky := Sky.new()
	sky.sky_material = cielo
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.ssao_enabled = true
	env.ssil_enabled = true
	env.ssr_enabled = true
	env.sdfgi_enabled = true
	env.glow_enabled = true
	env.volumetric_fog_enabled = true
	env.volumetric_fog_density = 0.004
	# tarjetas integradas (Intel): apagar lo más caro para que vaya fluido
	var vendedor := RenderingServer.get_video_adapter_vendor().to_lower()
	if vendedor.contains("intel"):
		env.sdfgi_enabled = false
		env.ssil_enabled = false
		env.ssr_enabled = true
		env.volumetric_fog_enabled = false
		get_viewport().msaa_3d = Viewport.MSAA_DISABLED
		get_viewport().screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA
		RenderingServer.directional_shadow_atlas_set_size(4096, true)
		print("Tarjeta integrada detectada: calidad ajustada para ir fluido.")
	we.environment = env
	add_child(we)
	sol = DirectionalLight3D.new()
	sol.shadow_enabled = true
	sol.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	sol.directional_shadow_max_distance = 450.0
	sol.light_angular_distance = 0.53   # tamaño real del disco solar: penumbra como en la vida real
	add_child(sol)
	rayo_luz = OmniLight3D.new()
	rayo_luz.omni_range = 800.0
	rayo_luz.light_energy = 0.0
	rayo_luz.light_color = Color(0.8, 0.85, 1.0)
	add_child(rayo_luz)


func textura_ruido(freq: float, normal: bool) -> NoiseTexture2D:
	var t := NoiseTexture2D.new()
	t.seamless = true
	t.width = 512
	t.height = 512
	t.generate_mipmaps = true
	if normal:
		t.as_normal_map = true
		t.bump_strength = 4.0
	var fn := FastNoiseLite.new()
	fn.frequency = freq
	fn.fractal_octaves = 5
	t.noise = fn
	return t


func crear_terreno_y_agua() -> void:
	terreno = MeshInstance3D.new()
	mat_terreno = ShaderMaterial.new()
	mat_terreno.shader = load("res://terreno.gdshader")
	mat_terreno.set_shader_parameter("detalle", textura_ruido(0.02, false))
	terreno.material_override = mat_terreno
	add_child(terreno)
	agua = MeshInstance3D.new()
	mat_agua = ShaderMaterial.new()
	mat_agua.shader = load("res://agua.gdshader")
	mat_agua.set_shader_parameter("olas", textura_ruido(0.04, true))
	mat_agua.set_shader_parameter("ruido_espuma", textura_ruido(0.06, false))
	agua.material_override = mat_agua
	agua.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(agua)


func crear_bosque() -> void:
	troncos = MultiMeshInstance3D.new()
	var mt := MultiMesh.new()
	mt.transform_format = MultiMesh.TRANSFORM_3D
	mt.use_colors = true
	var cil := CylinderMesh.new()
	cil.top_radius = 0.65
	cil.bottom_radius = 1.0
	cil.height = 1.0
	cil.radial_segments = 10
	var mat_tronco := StandardMaterial3D.new()
	mat_tronco.vertex_color_use_as_albedo = true
	mat_tronco.roughness = 0.95
	cil.material = mat_tronco
	mt.mesh = cil
	troncos.multimesh = mt
	add_child(troncos)
	copas = MultiMeshInstance3D.new()
	var mc := MultiMesh.new()
	mc.transform_format = MultiMesh.TRANSFORM_3D
	mc.use_colors = true
	var esf := SphereMesh.new()
	esf.radius = 1.0
	esf.height = 2.0
	esf.radial_segments = 16
	esf.rings = 10
	mat_copa = ShaderMaterial.new()
	mat_copa.shader = load("res://copa.gdshader")
	mat_copa.set_shader_parameter("ruido", textura_ruido(0.05, false))
	esf.material = mat_copa
	mc.mesh = esf
	copas.multimesh = mc
	add_child(copas)


func textura_suave() -> GradientTexture2D:
	var g := Gradient.new()
	g.set_color(0, Color(1, 1, 1, 1))
	g.set_color(1, Color(1, 1, 1, 0))
	var t := GradientTexture2D.new()
	t.gradient = g
	t.fill = GradientTexture2D.FILL_RADIAL
	t.fill_from = Vector2(0.5, 0.5)
	t.fill_to = Vector2(1.0, 0.5)
	t.width = 64
	t.height = 64
	return t


func crear_particulas() -> void:
	# lluvia / nieve: sigue a la cámara y choca con el terreno y las copas (no llueve bajo los árboles)
	lluvia = GPUParticles3D.new()
	lluvia.amount = 8000
	lluvia.lifetime = 1.6
	lluvia.visibility_aabb = AABB(Vector3(-60, -60, -60), Vector3(120, 120, 120))
	mat_lluvia = ParticleProcessMaterial.new()
	mat_lluvia.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	mat_lluvia.emission_box_extents = Vector3(45, 1, 45)
	mat_lluvia.direction = Vector3(0, -1, 0)
	mat_lluvia.spread = 3.0
	mat_lluvia.initial_velocity_min = 8.0
	mat_lluvia.initial_velocity_max = 10.0
	mat_lluvia.gravity = Vector3(0, -9.8, 0)
	mat_lluvia.collision_mode = ParticleProcessMaterial.COLLISION_HIDE_ON_CONTACT
	lluvia.process_material = mat_lluvia
	gota_lluvia = QuadMesh.new()
	gota_lluvia.size = Vector2(0.012, 0.45)
	var mg := StandardMaterial3D.new()
	mg.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mg.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mg.albedo_color = Color(0.8, 0.85, 0.95, 0.35)
	mg.billboard_mode = BaseMaterial3D.BILLBOARD_FIXED_Y
	gota_lluvia.material = mg
	lluvia.draw_pass_1 = gota_lluvia
	lluvia.emitting = false
	add_child(lluvia)
	choque_lluvia = GPUParticlesCollisionHeightField3D.new()
	choque_lluvia.size = Vector3(120, 200, 120)
	choque_lluvia.follow_camera_enabled = true
	add_child(choque_lluvia)
	# fuego y humo
	var suave := textura_suave()
	for i in 48:
		var p := GPUParticles3D.new()
		p.amount = 140
		p.lifetime = 2.2
		var pm := ParticleProcessMaterial.new()
		pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
		pm.emission_sphere_radius = 0.8
		pm.direction = Vector3(0, 1, 0)
		pm.spread = 15.0
		pm.initial_velocity_min = 1.0
		pm.initial_velocity_max = 3.0
		pm.gravity = Vector3(0, 2.5, 0)   # el aire caliente sube
		pm.scale_min = 0.8
		pm.scale_max = 2.2
		var grad := Gradient.new()
		grad.set_color(0, Color(3.0, 2.0, 0.6, 1.0))
		grad.set_color(1, Color(0.15, 0.14, 0.13, 0.0))
		grad.add_point(0.25, Color(2.5, 0.7, 0.1, 0.9))
		grad.add_point(0.5, Color(0.35, 0.33, 0.31, 0.55))
		var gt := GradientTexture1D.new()
		gt.gradient = grad
		pm.color_ramp = gt
		p.process_material = pm
		var q := QuadMesh.new()
		q.size = Vector2(1, 1)
		var mq := StandardMaterial3D.new()
		mq.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mq.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mq.vertex_color_use_as_albedo = true
		mq.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
		mq.albedo_texture = suave
		q.material = mq
		p.draw_pass_1 = q
		p.emitting = false
		add_child(p)
		fuegos.append(p)
	for i in 8:
		var l := OmniLight3D.new()
		l.light_color = Color(1.0, 0.55, 0.2)
		l.omni_range = 25.0
		l.light_energy = 0.0
		l.shadow_enabled = i < 2
		add_child(l)
		luces_fuego.append(l)
	# agua como partículas (salpicaduras, chorros)
	gotas_fluido = MultiMeshInstance3D.new()
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	var s := SphereMesh.new()
	s.radius = 0.07
	s.height = 0.14
	s.radial_segments = 8
	s.rings = 4
	var ma := StandardMaterial3D.new()
	ma.albedo_color = Color(0.55, 0.7, 0.8, 0.55)
	ma.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	ma.roughness = 0.03
	ma.metallic_specular = 0.8
	s.material = ma
	mm.mesh = s
	gotas_fluido.multimesh = mm
	gotas_fluido.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(gotas_fluido)


# ─────────────────────────── Red ───────────────────────────

func _process(delta: float) -> void:
	tcp.poll()
	var st := tcp.get_status()
	if st == StreamPeerTCP.STATUS_CONNECTED:
		conectado = true
		var disp := tcp.get_available_bytes()
		if disp > 0:
			var r := tcp.get_data(disp)
			if r[0] == OK:
				buf.append_array(r[1])
		procesar_buffer()
	elif st == StreamPeerTCP.STATUS_ERROR or st == StreamPeerTCP.STATUS_NONE:
		conectado = false
		reconectar += delta
		if reconectar > 1.0:
			reconectar = 0.0
			conectar()
	if not camara.position.is_finite():
		camara.position = Vector3(0, 80, 0)   # por si algo llegó mal, volver a un sitio válido
	mover_camara(delta)
	reloj_foco += delta
	if reloj_foco > 0.25:
		reloj_foco = 0.0
		var p := camara.global_position
		enviar("foco %f %f %f" % [p.x, p.y, p.z])
	efectos(delta)
	t_agua += delta
	mat_agua.set_shader_parameter("mezcla", clamp(t_agua / max(intervalo_agua, 0.02), 0.0, 1.0))
	actualizar_hud()


func procesar_buffer() -> void:
	while buf.size() >= 4:
		var l := buf.decode_u32(0)
		if buf.size() < 4 + l:
			break
		var m := buf.slice(4, 4 + l)
		buf = buf.slice(4 + l)
		procesar(m)


func procesar(m: PackedByteArray) -> void:
	match m.decode_u8(0):
		1: msg_terreno(m)
		2: msg_origen(m)
		3: msg_cuerpo_nuevo(m)
		4: msg_cuerpo_borrado(m)
		5: msg_cuerpos(m)
		6: msg_arboles(m)
		7: msg_ambiente(m)
		8: msg_fuegos(m)
		9: msg_fluido(m)
		10: msg_eventos(m)
		11: msg_agua(m)


func f32(m: PackedByteArray, o: int) -> float:
	return m.decode_float(o)


func leer_str(m: PackedByteArray, o: int) -> Array:
	var l := m.decode_u16(o)
	return [m.slice(o + 2, o + 2 + l).get_string_from_utf8(), o + 2 + l]


func msg_origen(m: PackedByteArray) -> void:
	var nuevo := Vector2(m.decode_double(1), m.decode_double(9))
	if not nuevo.is_finite():
		return
	# la cámara se queda en el mismo sitio del mundo
	camara.position -= Vector3(nuevo.x - origen.x, 0, nuevo.y - origen.y)
	origen = nuevo
	for id in cuerpos.keys():
		cuerpos[id]["nodo"].queue_free()
	cuerpos.clear()


func msg_terreno(m: PackedByteArray) -> void:
	var o := 1
	var n := m.decode_s32(o)
	var dx := f32(m, o + 4)
	var x0 := f32(m, o + 8)
	var z0 := f32(m, o + 12)
	o += 16
	var nb := n * n
	var tam := dx * (n - 1)
	var img_h := Image.create_from_data(n, n, false, Image.FORMAT_RF, m.slice(o, o + nb * 4))
	o += nb * 4
	var img_c := Image.create_from_data(n, n, false, Image.FORMAT_RGBA8, m.slice(o, o + nb * 4))
	img_c.generate_mipmaps()
	if n != n_actual:
		n_actual = n
		var pm := PlaneMesh.new()
		pm.size = Vector2(tam, tam)
		pm.subdivide_width = n - 2
		pm.subdivide_depth = n - 2
		terreno.mesh = pm
		agua.mesh = pm
		tex_alturas = ImageTexture.create_from_image(img_h)
		tex_colores = ImageTexture.create_from_image(img_c)
		mat_terreno.set_shader_parameter("alturas", tex_alturas)
		mat_terreno.set_shader_parameter("colores", tex_colores)
		mat_agua.set_shader_parameter("alturas", tex_alturas)
		for mat in [mat_terreno, mat_agua]:
			mat.set_shader_parameter("tam", tam)
			mat.set_shader_parameter("n", float(n))
	else:
		tex_alturas.update(img_h)
		tex_colores.update(img_c)
	terreno.position = Vector3(x0 + tam / 2.0, 0, z0 + tam / 2.0)
	agua.position = terreno.position
	var caja := AABB(Vector3(-tam / 2.0, -1000, -tam / 2.0), Vector3(tam, 3000, tam))
	terreno.custom_aabb = caja
	agua.custom_aabb = caja


func msg_agua(m: PackedByteArray) -> void:
	var n := m.decode_s32(1)
	var pos := Vector2(f32(m, 5), f32(m, 9))
	var img := Image.create_from_data(n, n, false, Image.FORMAT_RGBAH, m.slice(13, 13 + n * n * 8))
	if n != n_agua:
		n_agua = n
		tex_agua_a = ImageTexture.create_from_image(img)
		tex_agua_b = ImageTexture.create_from_image(img)
		mat_agua.set_shader_parameter("agua_a", tex_agua_a)
		mat_agua.set_shader_parameter("agua_b", tex_agua_b)
	elif pos != pos_agua:
		# la ventana del mundo se movió: no mezclar estados de sitios distintos
		tex_agua_a.update(img)
		tex_agua_b.update(img)
	else:
		tex_agua_a.update(img_agua)   # lo que había pasa a ser "antes"
		tex_agua_b.update(img)
	# cuánto tarda en llegar el siguiente (para repartir la transición en ese tiempo)
	if t_agua > 0.0 and t_agua < 1.0:
		intervalo_agua = lerp(intervalo_agua, t_agua, 0.3)
	t_agua = 0.0
	img_agua = img
	pos_agua = pos


func msg_cuerpo_nuevo(m: PackedByteArray) -> void:
	var o := 1
	var id := m.decode_s32(o)
	o += 4
	var r := leer_str(m, o)
	var tipo: String = r[0]
	o = r[1]
	r = leer_str(m, o)
	o = r[1]
	var alb := Color(f32(m, o), f32(m, o + 4), f32(m, o + 8))
	var rug := f32(m, o + 12)
	var met := f32(m, o + 16)
	o += 20
	var nc := m.decode_u8(o)
	o += 1
	if cuerpos.has(id):
		cuerpos[id]["nodo"].queue_free()
	var nodo := Node3D.new()
	var mat := StandardMaterial3D.new()
	mat.albedo_color = alb
	mat.roughness = rug
	mat.metallic = met
	var propio = null
	if ESCENAS_CUERPO.has(tipo) and ResourceLoader.exists(ESCENAS_CUERPO[tipo]):
		propio = load(ESCENAS_CUERPO[tipo]).instantiate()
		nodo.add_child(propio)
	for i in nc:
		var kind := m.decode_u8(o)
		var radio := f32(m, o + 1)
		var hh := f32(m, o + 5)
		var half := Vector3(f32(m, o + 9), f32(m, o + 13), f32(m, o + 17))
		var lp := Vector3(f32(m, o + 21), f32(m, o + 25), f32(m, o + 29))
		var lq := Quaternion(f32(m, o + 33), f32(m, o + 37), f32(m, o + 41), f32(m, o + 45))
		o += 49
		if propio != null:
			continue
		var mi := MeshInstance3D.new()
		if kind == 0:
			var s := SphereMesh.new()
			s.radius = radio
			s.height = 2.0 * radio
			mi.mesh = s
		elif kind == 1:
			var c := CapsuleMesh.new()
			c.radius = radio
			c.height = 2.0 * (hh + radio)
			mi.mesh = c
		else:
			var b := BoxMesh.new()
			b.size = half * 2.0
			mi.mesh = b
		mi.material_override = mat
		mi.position = lp
		mi.quaternion = lq
		nodo.add_child(mi)
	add_child(nodo)
	cuerpos[id] = {"nodo": nodo, "mat": mat, "alb": alb, "rug": rug, "propio": propio}


func msg_cuerpo_borrado(m: PackedByteArray) -> void:
	var id := m.decode_s32(1)
	if cuerpos.has(id):
		cuerpos[id]["nodo"].queue_free()
		cuerpos.erase(id)


func msg_cuerpos(m: PackedByteArray) -> void:
	var cnt := m.decode_u32(1)
	var o := 5
	for i in cnt:
		var id := m.decode_s32(o)
		var p := Vector3(f32(m, o + 4), f32(m, o + 8), f32(m, o + 12))
		var q := Quaternion(f32(m, o + 16), f32(m, o + 20), f32(m, o + 24), f32(m, o + 28))
		var moj := f32(m, o + 32)
		var temp := f32(m, o + 36)
		var arde := m.decode_u8(o + 40)
		var carb := f32(m, o + 41)
		var est := f32(m, o + 45)
		o += 49
		if not cuerpos.has(id):
			continue
		var c: Dictionary = cuerpos[id]
		var nodo: Node3D = c["nodo"]
		nodo.position = p
		nodo.quaternion = q
		var mat: StandardMaterial3D = c["mat"]
		var base: Color = c["alb"]
		var col := base.lerp(Color(0.05, 0.04, 0.04), carb)   # carbonizado
		col = col.lerp(Color(0.22, 0.17, 0.08), est * 0.8)    # podrido
		col = col.darkened(0.3 * moj)                          # mojado: más oscuro
		mat.albedo_color = col
		mat.roughness = lerp(float(c["rug"]), 0.15, moj)       # mojado: brilla
		if temp > 450.0 or arde == 1:
			mat.emission_enabled = true
			mat.emission = Color(1.0, 0.35, 0.05)
			mat.emission_energy_multiplier = 0.5 + 3.0 * clamp((temp - 400.0) / 600.0, 0.0, 1.0)
		else:
			mat.emission_enabled = false
		var propio = c["propio"]
		if propio != null and propio.has_method("estado_fisico"):
			propio.estado_fisico({"mojado": moj, "temperatura": temp, "ardiendo": arde == 1,
				"carbonizado": carb, "estado": est})


func msg_arboles(m: PackedByteArray) -> void:
	var cnt := m.decode_u32(1)
	var o := 5
	var mt := troncos.multimesh
	var mc := copas.multimesh
	mt.instance_count = cnt
	mc.instance_count = cnt
	for i in cnt:
		var esp := m.decode_u8(o + 4)
		var p := Vector3(f32(m, o + 5), f32(m, o + 9), f32(m, o + 13))
		var alt := f32(m, o + 17)
		var rad := f32(m, o + 21)
		var copa := f32(m, o + 25)
		var giro := f32(m, o + 29)
		var cc := Color(f32(m, o + 33), f32(m, o + 37), f32(m, o + 41))
		var ct := Color(f32(m, o + 45), f32(m, o + 49), f32(m, o + 53))
		o += 64
		var palma := esp == 3
		var acacia := esp == 5
		var ht := alt * (0.95 if palma else 0.7)
		var bt := Basis(Vector3.UP, giro).scaled(Vector3(rad, ht, rad))
		mt.set_instance_transform(i, Transform3D(bt, p + Vector3(0, ht / 2.0, 0)))
		mt.set_instance_color(i, ct)
		var aplast := 0.35 if palma else (0.3 if acacia else 0.7)
		var bc := Basis(Vector3.UP, giro).scaled(Vector3(copa, copa * aplast, copa))
		var hc := alt * (0.95 if palma else 0.72) + copa * aplast * 0.4
		mc.set_instance_transform(i, Transform3D(bc, p + Vector3(0, hc, 0)))
		mc.set_instance_color(i, cc)


func msg_ambiente(m: PackedByteArray) -> void:
	var hora := f32(m, 1)
	var dia := m.decode_u32(5)
	var d := Vector3(f32(m, 9), f32(m, 13), f32(m, 17))
	var sol_i := f32(m, 21)
	var cc := Color(f32(m, 25), f32(m, 29), f32(m, 33))
	var cs := Vector3(f32(m, 37), f32(m, 41), f32(m, 45))
	var nubes := f32(m, 49)
	var mmh := f32(m, 53)
	nevando = m.decode_u8(57) == 1
	var temp := f32(m, 58)
	var viento := Vector3(f32(m, 62), f32(m, 66), f32(m, 70))
	var niebla := f32(m, 74)
	info = {"hora": hora, "dia": dia, "nubes": nubes, "lluvia": mmh, "temp": temp, "viento": viento.length()}
	# sol (luz cálida al amanecer y al atardecer, la calcula Julia)
	var up := Vector3.UP if absf(d.y) < 0.99 else Vector3.FORWARD
	if d.y > -0.05:
		sol.basis = Basis.looking_at(-d, up)
	var fuerza: float = max(cs.x, max(cs.y, cs.z))
	if fuerza > 0.001:
		sol.light_color = Color(cs.x / fuerza, cs.y / fuerza, cs.z / fuerza)
	sol.light_energy = clamp(fuerza, 0.0, 1.2) * 1.4 * (1.0 - 0.7 * nubes)
	sol.shadow_enabled = sol.light_energy > 0.02
	# cielo
	var dia_f: float = clamp(sol_i * 4.0, 0.0, 1.0)
	var gris := Color(0.55, 0.57, 0.6)
	var arriba := Color(0.18, 0.38, 0.78).lerp(gris, nubes * 0.85)
	var horizonte := Color(0.65, 0.75, 0.88).lerp(gris, nubes * 0.7)
	var ocaso: float = clamp(1.0 - sol_i / 0.25, 0.0, 1.0) * dia_f
	horizonte = horizonte.lerp(Color(1.0, 0.55, 0.3), ocaso * 0.6 * (1.0 - nubes))
	cielo.sky_top_color = arriba
	cielo.sky_horizon_color = horizonte
	cielo.ground_horizon_color = horizonte.darkened(0.2)
	cielo.ground_bottom_color = Color(0.12, 0.11, 0.1)
	cielo.sky_energy_multiplier = 0.03 + 0.97 * dia_f
	cielo.ground_energy_multiplier = 0.03 + 0.97 * dia_f
	env.volumetric_fog_density = niebla
	env.volumetric_fog_albedo = cc.lightened(0.3)
	# lluvia o nieve
	lluvia.emitting = mmh > 0.05
	lluvia.amount_ratio = clamp(mmh / 15.0, 0.05, 1.0)
	if nevando:
		gota_lluvia.size = Vector2(0.05, 0.05)
		mat_lluvia.initial_velocity_min = 0.8
		mat_lluvia.initial_velocity_max = 1.5
		mat_lluvia.gravity = Vector3(viento.x * 0.3, -1.0, viento.z * 0.3)
		lluvia.lifetime = 12.0
	else:
		gota_lluvia.size = Vector2(0.012, 0.45)
		mat_lluvia.initial_velocity_min = 8.0
		mat_lluvia.initial_velocity_max = 10.0
		mat_lluvia.gravity = Vector3(viento.x * 0.6, -9.8, viento.z * 0.6)
		lluvia.lifetime = 1.6
	mat_copa.set_shader_parameter("viento", clamp(viento.length() / 6.0, 0.2, 5.0))


func msg_fuegos(m: PackedByteArray) -> void:
	var cnt := m.decode_u32(1)
	var o := 5
	for i in fuegos.size():
		var p: GPUParticles3D = fuegos[i]
		if i < cnt:
			var pos := Vector3(f32(m, o), f32(m, o + 4), f32(m, o + 8))
			var f := f32(m, o + 12)
			o += 16
			p.position = pos
			p.scale = Vector3.ONE * clamp(f, 0.3, 4.0)
			p.amount_ratio = clamp(f, 0.2, 1.0)
			p.emitting = true
			if i < luces_fuego.size():
				luces_fuego[i].position = pos + Vector3(0, 1.5, 0)
				luces_fuego[i].set_meta("base", 2.0 + 4.0 * f)
		else:
			p.emitting = false
			if i < luces_fuego.size():
				luces_fuego[i].set_meta("base", 0.0)


func msg_fluido(m: PackedByteArray) -> void:
	var cnt := m.decode_u32(1)
	var mm := gotas_fluido.multimesh
	mm.instance_count = cnt
	var o := 5
	for i in cnt:
		mm.set_instance_transform(i, Transform3D(Basis(), Vector3(f32(m, o), f32(m, o + 4), f32(m, o + 8))))
		o += 12


func msg_eventos(m: PackedByteArray) -> void:
	var cnt := m.decode_u32(1)
	var o := 5
	for i in cnt:
		var r := leer_str(m, o)
		var tipo: String = r[0]
		o = r[1]
		var p := Vector3(f32(m, o), f32(m, o + 4), f32(m, o + 8))
		o += 12
		if tipo == "rayo":
			rayo_luz.position = p + Vector3(0, 60, 0)
			destello = 1.0
		registro.push_front("%s en (%d, %d)" % [tipo, int(p.x + origen.x), int(p.z + origen.y)])
		if registro.size() > 5:
			registro.pop_back()


# ─────────────────────────── Cámara, controles y efectos ───────────────────────────

func _unhandled_input(event: InputEvent) -> void:
	# clic (izquierdo o derecho) en la ventana: el ratón mueve la cámara · Esc: soltar el ratón
	if event is InputEventMouseButton and event.pressed and \
			(event.button_index == MOUSE_BUTTON_LEFT or event.button_index == MOUSE_BUTTON_RIGHT):
		mirando = true
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	elif event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		mirando = false
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	elif event is InputEventMouseMotion and mirando:
		yaw -= event.relative.x * 0.003
		pitch = clamp(pitch - event.relative.y * 0.003, -1.5, 1.5)
	elif event is InputEventKey and event.pressed and not event.echo:
		var o := camara.global_position
		var d := -camara.global_transform.basis.z
		var rayo := "rayo %f %f %f %f %f %f " % [o.x, o.y, o.z, d.x, d.y, d.z]
		match event.keycode:
			KEY_R:
				tormenta_on = not tormenta_on
				enviar("tormenta %f" % (1.0 if tormenta_on else 0.0))
			KEY_T:
				escala_rapida = not escala_rapida
				enviar("escala %f" % (600.0 if escala_rapida else 30.0))
			KEY_H:
				enviar("hora %f" % (float(info.get("hora", 12.0)) + 1.0))
			KEY_F:
				enviar(rayo + "encender")
			KEY_G:
				enviar(rayo + "verter")
			KEY_B:
				enviar(rayo + "caja")
			KEY_P:
				enviar(rayo + "piedra")
			KEY_X:
				enviar(rayo + "talar")
			KEY_Y:
				enviar(rayo + "sacudir")


func mover_camara(delta: float) -> void:
	# flechas: girar la cámara (por si no usas ratón)
	if Input.is_key_pressed(KEY_LEFT): yaw += 1.5 * delta
	if Input.is_key_pressed(KEY_RIGHT): yaw -= 1.5 * delta
	if Input.is_key_pressed(KEY_UP): pitch = clamp(pitch + 1.0 * delta, -1.5, 1.5)
	if Input.is_key_pressed(KEY_DOWN): pitch = clamp(pitch - 1.0 * delta, -1.5, 1.5)
	camara.basis = Basis.from_euler(Vector3(pitch, yaw, 0))
	var v := Vector3.ZERO
	if Input.is_key_pressed(KEY_W): v -= camara.basis.z
	if Input.is_key_pressed(KEY_S): v += camara.basis.z
	if Input.is_key_pressed(KEY_A): v -= camara.basis.x
	if Input.is_key_pressed(KEY_D): v += camara.basis.x
	if Input.is_key_pressed(KEY_E): v += Vector3.UP
	if Input.is_key_pressed(KEY_Q): v -= Vector3.UP
	var rapidez := 80.0 if Input.is_key_pressed(KEY_SHIFT) else 15.0
	camara.position += v.normalized() * rapidez * delta if v.length() > 0.0 else Vector3.ZERO
	lluvia.global_position = camara.global_position + Vector3(0, 20, 0)


func efectos(delta: float) -> void:
	# relámpago
	if destello > 0.0:
		destello = max(destello - delta * 4.0, 0.0)
		rayo_luz.light_energy = 40.0 * destello * (0.6 + 0.4 * randf())
	else:
		rayo_luz.light_energy = 0.0
	# las llamas parpadean
	for l in luces_fuego:
		var base: float = l.get_meta("base", 0.0)
		l.light_energy = base * (0.75 + 0.5 * randf()) if base > 0.0 else 0.0


func actualizar_hud() -> void:
	var t := "Desconectado: arranca  julia -t auto --project=. ejemplos/servidor.jl" if not conectado else ""
	if conectado and n_actual == 0:
		t = "Conectado, esperando el terreno de Julia..."
	if conectado and info.size() > 0:
		var h: float = info["hora"]
		t = "Día %d  %02d:%02d   %.1f °C   viento %.1f m/s   nubes %d %%   lluvia %.1f mm/h%s\n" % [
			info["dia"], int(h), int(fmod(h, 1.0) * 60.0), info["temp"], info["viento"],
			int(info["nubes"] * 100.0), info["lluvia"], ("  (nieve)" if nevando else "")]
		t += "Clic en la ventana + ratón (o flechas): mirar · Esc: soltar ratón · WASD: moverse · Q/E: bajar/subir (Shift rápido)\n"
		t += "R tormenta · T tiempo x20 · H +1 hora\n"
		t += "F prender fuego · G echar agua · B caja · P piedra · X talar árbol · Y sacudir árbol (caen frutas)\n"
		for r in registro:
			t += r + "\n"
	hud.text = t
