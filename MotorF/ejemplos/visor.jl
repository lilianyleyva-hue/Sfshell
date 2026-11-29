# visor.jl — Mundo en 3D con GLMakie (OpenGL). Conduces un coche por el terreno mientras
# llueve, nieva, se forman ríos, el barro se hunde y todo cambia.
#
#   cd MotorF
#   julia --project=. -e 'using Pkg; Pkg.add("GLMakie")'     # solo la primera vez
#   julia -t auto --project=. ejemplos/visor.jl
#
# Teclas:  W/S acelerar/frenar · A/D girar · ESPACIO freno de mano
#          R tormenta on/off · F frío/calor · E explosión delante · B soltar pelota
#          C cámara libre/seguir · T clima más rápido/normal · H adelantar una hora

using GLMakie
using MotorF
# GLMakie también exporta `update!`: usamos explícitamente los de MotorF
using MotorF: update!, add!, remove!, step!
const MK = GLMakie.Makie

# ───────────── Mundo ─────────────
println("Generando terreno (tarda unos segundos)...")
const T = generar_terreno(n = 192, dx = 2.5, semilla = 3, pasosErosion = 220, numCuevas = 18)
const W = World()
const AMB = Ambiente(W, T; escalaTiempo = 60.0, hora = 9.0)

function buscar_llano(t)
    n = t.n; c = n ÷ 2
    mejor = (Inf, c, c)
    for k in (c - n ÷ 4):(c + n ÷ 4), i in (c - n ÷ 4):(c + n ÷ 4)
        alt = t.base[i, k] - t.nivelMar
        (alt < 3 || t.agua[i, k] > 0.01 || t.oceano[i, k]) && continue
        pend = abs(t.base[i + 1, k] - t.base[i - 1, k]) + abs(t.base[i, k + 1] - t.base[i, k - 1])
        pend < mejor[1] && (mejor = (pend, i, k))
    end
    return coord_x(t, mejor[2]), coord_z(t, mejor[3])
end
const XZ = buscar_llano(T)
const X0 = XZ[1]
const Z0 = XZ[2]
const COCHE = make_car(W, V3(X0, altura_en(T, X0, Z0) + 0.6, Z0))
const PERSONA = Character(W, V3(X0 + 5, altura_en(T, X0 + 5, Z0) + 0.05, Z0))
for j in 1:5
    add!(W, Body(BoxShape(V3(0.4, 0.4, 0.4)); position = V3(X0 - 5, altura_en(T, X0 - 5, Z0 + j) + 0.6, Z0 + j * 1.1),
                 material = MAT.wood))
end

# ───────────── Utilidades de dibujo (física Y-arriba → Makie Z-arriba) ─────────────
disp(v::V3) = Point3f(v.x, v.z, v.y)
dquat(q::Q) = MK.Quaternionf(-q.x, -q.z, -q.y, q.w)

function malla_collider(c::Collider)
    s = c.shape; o = c.localPos
    if s.kind == BOX
        h = s.half
        return Rect3f(Vec3f(o.x - h.x, o.z - h.z, o.y - h.y), Vec3f(2 * h.x, 2 * h.z, 2 * h.y))
    elseif s.kind == SPHERE
        return Sphere(Point3f(o.x, o.z, o.y), Float32(s.radius))
    elseif s.kind == CAPSULE
        hh = s.halfHeight + s.radius
        return MK.GeometryBasics.Cylinder(Point3f(o.x, o.z, o.y - hh), Point3f(o.x, o.z, o.y + hh), Float32(s.radius))
    end
    return nothing
end

fig = Figure(size = (1400, 860), backgroundcolor = RGBf(0.55, 0.7, 0.9))
ax = LScene(fig[1, 1], show_axis = false)
hud = Observable("")
Label(fig[2, 1], hud, tellwidth = false, fontsize = 15, halign = :left)

const N = T.n
xs = Float32[coord_x(T, i) for i in 1:N]
zs = Float32[coord_z(T, k) for k in 1:N]

# Iluminación hecha por el motor (sombras.jl): luz del cielo × oclusión ambiental + luz del sol
# × (pendiente, sombra de montañas con penumbra, sombra de nubes). Lo que ves es la misma luz
# que usa el clima para calentar, evaporar y derretir.
println("Calculando oclusión ambiental (valles y grietas más oscuros)...")
const AO = Ref(oclusion_ambiental(T))
const AO_VERSION = Ref(T.version)
function colores()
    if T.version - AO_VERSION[] > 200       # el terreno cambió mucho (erosión, deslaves, cráteres)
        AO[] = oclusion_ambiental(T); AO_VERSION[] = T.version
    end
    cc, cs = iluminacion(AMB); ao = AO[]
    return [RGBf(color_iluminado(color_celda(T, i, k), AMB.luz[i, k], ao[i, k], cc, cs)...) for i in 1:N, k in 1:N]
end
superficie_agua() = Float32[T.agua[i, k] > 0.02 ? T.base[i, k] + T.agua[i, k] : NaN32 for i in 1:N, k in 1:N]

Hobs = Observable(Float32.(T.altura))
Cobs = Observable(colores())
Wobs = Observable(superficie_agua())
surface!(ax, xs, zs, Hobs; color = Cobs, shading = NoShading)
surface!(ax, xs, zs, Wobs; color = fill(RGBAf(0.12, 0.32, 0.55, 0.65), N, N), transparency = true)

# cuevas (túneles dibujados como líneas)
cuevas = Point3f[]
for j in eachindex(T.cuevas.a)
    push!(cuevas, disp(T.cuevas.a[j])); push!(cuevas, disp(T.cuevas.b[j]))
end
isempty(cuevas) || linesegments!(ax, cuevas; color = RGBAf(0.1, 0.05, 0.0, 0.6), linewidth = 3)

# nubes
const MG = AMB.m
xg = Float32[MotorF.gruesa_x(AMB, I) for I in 1:MG]
alturaNubes = maximum(T.altura) + 60
Nz = Observable(fill(Float32(alturaNubes), MG, MG))
Ncol = Observable(fill(RGBAf(1, 1, 1, 0), MG, MG))
surface!(ax, xg, xg, Nz; color = Ncol, transparency = true)

# lluvia
gotas = Observable(Point3f[])
linesegments!(ax, gotas; color = RGBAf(0.75, 0.8, 0.95, 0.55), linewidth = 1)

# cuerpos: mallas propias iluminadas vértice a vértice por el motor (sol con sombras de
# montañas, nubes, otros objetos y de sus propias partes + luz del cielo + rebote del suelo)
function albedo_de(b)
    b === COCHE.chassis && return (0.55, 0.05, 0.04)
    b === PERSONA.body && return (0.12, 0.22, 0.55)
    return b.colliders[1].shape.kind == SPHERE ? (0.6, 0.12, 0.08) : (0.45, 0.30, 0.15)
end
dibujos = Dict{Int,Any}()
function dibujo(m::Malla, albedo)
    vo = Observable(fill(Point3f(0, 0, -5000), length(m.v)))
    co = Observable(fill(RGBf(0.5, 0.5, 0.5), length(m.v)))
    mesh!(ax, vo, m.caras; color = co, shading = NoShading)
    return (m, vo, co, albedo, Vector{NTuple{3,Float64}}(undef, length(m.v)))
end
function actualizar_dibujo!(d, o::V3, R, b, iluminar::Bool, cc, cs, hN)
    m, vo, co, alb, buf = d
    wv = [o + R * v for v in m.v]
    vo[] = [disp(p) for p in wv]
    if iluminar
        wn = [R * n for n in m.n]
        iluminar_vertices!(buf, AMB, wv, wn, m.parte, b, alb, cc, cs, hN)
        co[] = [RGBf(c...) for c in buf]
    end
end
function sincronizar_cuerpos!(iluminar::Bool)
    cc, cs = iluminacion(AMB)
    hN = MotorF.altura_nubes(AMB)
    for b in W.bodies
        b.kind == DYNAMIC || continue
        d = get!(() -> dibujo(malla_cuerpo(b), albedo_de(b)), dibujos, b.id)
        actualizar_dibujo!(d, render_origin(b), rotmat(b.renderOrientation), b, iluminar, cc, cs, hN)
    end
    for (i, d) in enumerate(ruedas)
        pos, q = wheel_transform(COCHE, i)
        # la carrocería da sombra a las ruedas (por eso b = nothing: el chasis cuenta como obstáculo)
        actualizar_dibujo!(d, pos, rotmat(q), nothing, iluminar, cc, cs, hN)
    end
end
const ruedas = [dibujo(malla_rueda(w), (0.06, 0.06, 0.06)) for w in COCHE.wheels]

# huellas/roderas (baldosas finas de 25 cm)
plots_huellas = Dict{Tuple{Int,Int},Any}()
function sincronizar_huellas!()
    hu = T.huellas
    for (key, plt) in collect(plots_huellas)
        if !haskey(hu.tiles, key)
            delete!(ax.scene, plt); delete!(plots_huellas, key)
        end
    end
    for key in keys(hu.tiles)
        gx = Float32[(key[1] * HT + a) * HDX for a in 0:(HT - 1)]
        gz = Float32[(key[2] * HT + b) * HDX for b in 0:(HT - 1)]
        Hh = Float32[altura_en(T, gx[a], gz[b]) + 0.01f0 for a in 1:HT, b in 1:HT]
        cc, cs = iluminacion(AMB)
        col = [begin
                   ci = MotorF.indice(T, Float64(gx[a])); ck = MotorF.indice_z(T, Float64(gz[b]))
                   RGBf(color_iluminado(color_celda(T, ci, ck), AMB.luz[ci, ck], 0.9 * AO[][ci, ck], cc, cs)...)
               end for a in 1:HT, b in 1:HT]
        haskey(plots_huellas, key) && delete!(ax.scene, plots_huellas[key])   # rehacer con la luz de ahora
        plots_huellas[key] = surface!(ax, gx, gz, Hh; color = col, shading = NoShading)
    end
end

# Sombras de los objetos con su FORMA REAL: la silueta (caja, esfera, cápsula, ruedas) se proyecta
# por el rayo de sol sobre el terreno (se adapta a cuestas y bultos). Centro y umbra oscuros,
# penumbra que se difumina hasta desaparecer; más ancha cuanto más alto está el objeto.
const KS = 48
const CARAS_SOMBRA = let F = zeros(Int, 3 * KS, 3)
    for j in 1:KS
        j2 = j % KS + 1
        F[j, :] = [1, 1 + j, 1 + j2]                              # umbra (abanico)
        F[KS + 2 * j - 1, :] = [1 + j, 1 + KS + j, 1 + KS + j2]   # penumbra (anillo)
        F[KS + 2 * j, :] = [1 + j, 1 + KS + j2, 1 + j2]
    end
    F
end
const TINTE = (0.02f0, 0.035f0, 0.09f0)       # la sombra recibe luz azul del cielo: nunca es negra
const SIN_SOMBRA = fill(RGBAf(0, 0, 0, 0), 2 * KS + 1)
plots_sombras = Dict{Int,Any}()
function sincronizar_sombras!()
    for b in W.bodies
        b.kind == DYNAMIC || continue
        vo, co = get!(plots_sombras, b.id) do
            v = Observable(fill(Point3f(0, 0, -5000), 2 * KS + 1))
            c = Observable(copy(SIN_SOMBRA))
            mesh!(ax, v, CARAS_SOMBRA; color = c, transparency = true, shading = NoShading)
            (v, c)
        end
        pts = puntos_silueta(AMB, b)
        b === COCHE.chassis && append!(pts, puntos_ruedas(COCHE))
        poner_poligono!(vo, co, sombra_poligono(AMB, pts; K = KS))
        # sombra de contacto (debajo de lo apoyado no llega el cielo)
        vc, cc2 = get!(plots_contacto, b.id) do
            v = Observable(fill(Point3f(0, 0, -5000), 2 * KS + 1))
            c = Observable(copy(SIN_SOMBRA))
            mesh!(ax, v, CARAS_SOMBRA; color = c, transparency = true, shading = NoShading)
            (v, c)
        end
        poner_poligono!(vc, cc2, sombra_contacto(AMB, pts; K = KS))
    end
end
plots_contacto = Dict{Int,Any}()
function poner_poligono!(vo, co, sm)
    if sm === nothing
        co[] = SIN_SOMBRA
        return
    end
    centro, umbra, pen, a = sm
    verts = Vector{Point3f}(undef, 2 * KS + 1)
    verts[1] = disp(centro)
    for j in 1:KS
        verts[1 + j] = disp(umbra[j]); verts[1 + KS + j] = disp(pen[j])
    end
    af = Float32(a)
    vo[] = verts
    co[] = [i <= KS + 1 ? RGBAf(TINTE..., af) : RGBAf(TINTE..., 0f0) for i in 1:(2 * KS + 1)]
end

# el sol en el cielo y el color del cielo según la hora
sol_plot = mesh!(ax, Sphere(Point3f(0, 0, 0), 6f0); color = RGBf(1.0, 0.93, 0.6), shading = NoShading)
fondo_ok = Ref(true)
luces_ok = Ref(true)
function sincronizar_sol!(pc)
    s = AMB.solDir
    p = pc + s * 300
    translate!(sol_plot, s.y > -0.03 ? Vec3f(p.x, p.z, p.y) : Vec3f(0, 0, -5000))
    if fondo_ok[]
        try
            d = Float32(clamp(AMB.sol * 3, 0.0, 1.0))
            nb = Float32(sum(nubes_cobertura(AMB)) / AMB.m^2)
            gris = 0.45f0 * nb
            ax.scene.backgroundcolor[] = RGBAf(0.04f0 + (0.5f0 + gris) * d, 0.06f0 + (0.64f0 - gris * 0.2f0) * d,
                                               0.14f0 + (0.76f0 - gris * 0.3f0) * d, 1f0)
        catch
            fondo_ok[] = false
        end
    end
end

# ───────────── Controles ─────────────
teclas = Set{Keyboard.Button}()
seguir = Ref(true)
on(events(fig).keyboardbutton) do ev
    if ev.action == Keyboard.press
        push!(teclas, ev.key)
        k = ev.key
        if k == Keyboard.r
            tormenta!(AMB, AMB.lluviaForzada > 0 ? 0.0 : 1.0)
        elseif k == Keyboard.f
            AMB.tempMedia = AMB.tempMedia > 0 ? -10.0 : 15.0
        elseif k == Keyboard.e
            R = COCHE.chassis.rotMatrix
            p = COCHE.chassis.position - R.c3 * 12
            explosion_con_crater!(AMB, V3(p.x, altura_en(T, p.x, p.z), p.z), 6.0, 5000.0)
        elseif k == Keyboard.b
            p = COCHE.chassis.position
            add!(W, Body(SphereShape(0.35); position = p + V3(0.0, 6.0, 0.0), material = MAT.rubber))
        elseif k == Keyboard.c
            seguir[] = !seguir[]
        elseif k == Keyboard.t
            AMB.escalaTiempo = AMB.escalaTiempo < 200 ? 600.0 : 60.0
        elseif k == Keyboard.h
            AMB.hora = (AMB.hora + 1) % 24        # adelantar una hora: mira cómo se mueven las sombras
        end
    elseif ev.action == Keyboard.release
        delete!(teclas, ev.key)
    end
end

# ───────────── Bucle ─────────────
screen = display(fig)
ultimo = time()
reloj = 0.0
versionVista = -1
versionHuellas = -1
cuadro = 0
while isopen(screen)
    global ultimo, reloj, versionVista, versionHuellas, cuadro
    ahora = time()
    dt = min(ahora - ultimo, 0.1)
    ultimo = ahora
    COCHE.throttle = (Keyboard.w in teclas ? 1.0 : 0.0) - (Keyboard.s in teclas ? 1.0 : 0.0)
    COCHE.steer = (Keyboard.d in teclas ? 1.0 : 0.0) - (Keyboard.a in teclas ? 1.0 : 0.0)
    COCHE.handbrakeOn = Keyboard.space in teclas
    update!(W, dt)
    cuadro += 1
    sincronizar_cuerpos!(cuadro % 3 == 0)     # la luz de los objetos cada 3 cuadros (rayos al sol)

    reloj += dt
    if reloj > 0.4
        reloj = 0.0
        if T.version != versionVista
            Hobs[] = Float32.(T.altura)
            versionVista = T.version
        end
        Cobs[] = colores()
        Wobs[] = superficie_agua()
        cob = nubes_cobertura(AMB)
        Ncol[] = [RGBAf(0.92 - 0.4 * c, 0.92 - 0.4 * c, 0.95 - 0.35 * c, 0.85 * c) for c in cob]
        if T.huellas.version != versionHuellas
            sincronizar_huellas!()
            versionHuellas = T.huellas.version
        end
        r = resumen(AMB)
        mat = terrain_material_at(W, COCHE.chassis.position - V3(0.0, 0.5, 0.0))
        hud[] = "Día $(r.dia)  $(lpad(floor(Int, r.hora), 2, '0')):$(lpad(floor(Int, (r.hora % 1) * 60), 2, '0'))   " *
                "T $(r.temperatura) °C   viento $(r.viento) m/s   nubes $(round(Int, r.nubes * 100)) %   " *
                "lluvia máx $(r.lluvia_max_mm_h) mm/h   humedad suelo $(r.humedad_media)   nieve $(r.nieve_media_cm) cm\n" *
                "Sol $(r.sol_grados)°  tierra en sombra $(round(Int, r.tierra_en_sombra * 100)) %\n" *
                "Coche $(round(Int, speed_kmh(COCHE))) km/h  marcha $(COCHE.gear)  agarre suelo $(round(mat.friction, digits = 2))  " *
                "mojado $(round(COCHE.chassis.wetness, digits = 2))   huellas $(r.pisadas)   " *
                "[W/S/A/D, ESPACIO, R tormenta, F frío, E explosión, B pelota, C cámara, T tiempo, H +1 hora]"
    end

    # lluvia alrededor del coche
    pc = COCHE.chassis.position
    mmh = lluvia_en(AMB, pc.x, pc.z)
    nieva = T.temperatura[MotorF.indice(T, pc.x), MotorF.indice_z(T, pc.z)] < 0.5
    pts = Point3f[]
    if mmh > 0.05
        cnt = min(round(Int, mmh * 60), 1500)
        largo = nieva ? 0.08f0 : 0.9f0
        for _ in 1:cnt
            x = pc.x + (rand() - 0.5) * 60; z = pc.z + (rand() - 0.5) * 60
            y = altura_en(T, x, z) + rand() * 25
            vx = AMB.viento.x * 0.05; vz = AMB.viento.z * 0.05
            push!(pts, Point3f(x, z, y)); push!(pts, Point3f(x + vx, z + vz, y - largo))
        end
    end
    gotas[] = pts

    sincronizar_sombras!()
    sincronizar_sol!(pc)

    if seguir[]
        R = COCHE.chassis.rotMatrix
        eye = pc + R.c3 * 12 + V3(0.0, 5.0, 0.0)
        update_cam!(ax.scene, Vec3f(eye.x, eye.z, eye.y), Vec3f(pc.x, pc.z, pc.y + 1), Vec3f(0, 0, 1))
    end
    sleep(0.001)
end
