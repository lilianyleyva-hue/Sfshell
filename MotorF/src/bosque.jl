# bosque.jl — Bosque infinito: árboles con física, frutas, fuego y efecto sobre el clima
#
# Los árboles salen de una semilla (siempre los mismos en el mismo sitio) por regiones de 24 m,
# solo donde está la ventana del mundo. Técnicas AAA:
#   • instancing: el dibujo recibe una lista compacta (Godot usa MultiMesh: miles de árboles en
#     una sola llamada de dibujo),
#   • proxies de física solo cerca del foco: tronco y ramas principales como cápsulas estáticas
#     (se puede trepar y colgarse), y nada de física para los lejanos,
#   • deltas: un árbol quemado, caído o sin frutas se recuerda aunque la ventana se aleje.
#
# Efecto sobre el mundo: las copas dan sombra (suelo más fresco, nieve que dura), frenan la lluvia
# y el viento, sus raíces sujetan las laderas, y arden (incendios de copa).

struct Especie
    nombre::String
    alturaMin::Float64
    alturaMax::Float64
    radioPorAltura::Float64    # radio del tronco / altura
    copaPorAltura::Float64     # radio de la copa / altura
    fruta::Bool
    maxFrutas::Int
    radioFruta::Float64
    colorCopa::NTuple{3,Float64}
    colorTronco::NTuple{3,Float64}
    altMax::Float64            # metros sobre el mar
    humedadMin::Float64
end

const ESPECIES = [
    Especie("ceiba", 30, 50, 0.022, 0.30, false, 0, 0.0, (0.16, 0.36, 0.11), (0.55, 0.50, 0.45), 300, 0.30),
    Especie("higuera", 15, 28, 0.030, 0.40, true, 60, 0.022, (0.15, 0.38, 0.13), (0.50, 0.45, 0.38), 450, 0.25),
    Especie("palma", 10, 20, 0.016, 0.25, true, 30, 0.03, (0.22, 0.44, 0.15), (0.48, 0.40, 0.30), 250, 0.35),
    Especie("arbusto", 2, 4, 0.040, 0.60, true, 15, 0.012, (0.20, 0.40, 0.14), (0.40, 0.33, 0.25), 900, 0.15),
    Especie("acacia", 6, 12, 0.030, 0.55, false, 0, 0.0, (0.33, 0.40, 0.17), (0.40, 0.35, 0.30), 700, 0.05),
]

mutable struct Arbol
    id::UInt64
    especie::Int
    pos::V3                     # base del tronco
    altura::Float64
    radio::Float64
    copa::Float64
    yaw::Float64
    humedad::Float64
    ardiendo::Bool
    quemado::Float64            # 0..1
    frutas::Int
    caido::Bool
    cuerpo::Union{Nothing,Body} # tronco y ramas (estático) cuando está cerca
    tronco::Union{Nothing,Body} # tronco caído (dinámico)
    modificado::Bool
end

mutable struct Bosque
    amb::Any
    semilla::Int
    tamRegion::Float64
    arboles::Dict{UInt64,Arbol}
    regiones::Dict{Tuple{Int,Int},Vector{UInt64}}
    memoria::Dict{UInt64,Arbol}
    radioFisica::Float64
    foco::V3
    version::Int
    contador::Int
    maxFrutasSueltas::Int
end

"""
    Bosque(amb; semilla=1, radioFisica=60.0)

Crea el bosque sobre el terreno del ambiente y lo conecta (fuego, sombra, lluvia, viento).
"""
function Bosque(amb::Ambiente; semilla::Integer = 1, radioFisica::Real = 60.0)
    t = amb.terreno
    L = (t.n - 1) * t.dx
    bo = Bosque(amb, Int(semilla), 24.0, Dict{UInt64,Arbol}(), Dict{Tuple{Int,Int},Vector{UInt64}}(),
                Dict{UInt64,Arbol}(), Float64(radioFisica), V3(t.x0 + L / 2, 0.0, t.z0 + L / 2), 0, 0, 300)
    amb.bosque = bo
    actualizar_regiones!(bo)
    estampar_dosel!(bo)
    return bo
end

function generar_region!(bo::Bosque, rx::Int, rz::Int)
    t = bo.amb.terreno
    R = bo.tamRegion
    rng = MersenneTwister(hash((bo.semilla, rx, rz, 0xB05C)))
    ids = UInt64[]
    for j in 1:14
        x = (rx + rand(rng)) * R; z = (rz + rand(rng)) * R
        u1 = rand(rng); u2 = rand(rng); u3 = rand(rng); u4 = rand(rng)
        id = hash((bo.semilla, rx, rz, j))
        if haskey(bo.memoria, id)
            a = pop!(bo.memoria, id)
            a.cuerpo = nothing; a.tronco = nothing
            bo.arboles[id] = a; push!(ids, id)
            continue
        end
        dentro_ventana(t, x, z; margen = 2.0) || continue
        i = indice(t, x); k = indice_z(t, z)
        (t.oceano[i, k] || t.agua[i, k] > 0.05 || t.suelo[i, k] < 0.2) && continue
        ia = max(i - 1, 1); ib = min(i + 1, t.n); ka = max(k - 1, 1); kb = min(k + 1, t.n)
        pend = abs(t.base[ib, k] - t.base[ia, k]) / ((ib - ia) * t.dx) + abs(t.base[i, kb] - t.base[i, ka]) / ((kb - ka) * t.dx)
        pend > 0.9 && continue
        alt = t.base[i, k] - t.nivelMar
        hum = t.humedad[i, k]
        densidad = t.vegetacion[i, k] * (1 - pend) * clamp(1.2 - alt / 400, 0.0, 1.0)
        u1 > densidad * 0.85 && continue
        # especie según altura y humedad (pesos)
        pesos = [(alt <= e.altMax && hum >= e.humedadMin) ? 1.0 : 0.0 for e in ESPECIES]
        pesos[1] *= hum > 0.45 ? 1.0 : 0.2      # ceibas en lo húmedo
        pesos[2] *= 1.5                         # higueras: comunes (fruta de los chimpancés)
        pesos[3] *= hum > 0.4 ? 1.0 : 0.3
        pesos[4] *= 1.2
        pesos[5] *= hum < 0.35 ? 2.0 : 0.2      # acacias en lo seco
        tot = sum(pesos)
        tot <= 0 && continue
        acc = 0.0; e = 1
        for (q, pw) in enumerate(pesos)
            acc += pw / tot
            if u3 <= acc
                e = q
                break
            end
        end
        es = ESPECIES[e]
        h = es.alturaMin + (es.alturaMax - es.alturaMin) * u2
        a = Arbol(id, e, V3(x, altura_en(t, x, z), z), h, es.radioPorAltura * h, es.copaPorAltura * h, u4 * 2π,
                  hum, false, 0.0, es.fruta ? round(Int, es.maxFrutas * 0.5 * u4) : 0, false, nothing, nothing, false)
        bo.arboles[id] = a
        push!(ids, id)
    end
    bo.regiones[(rx, rz)] = ids
end

function descargar_region!(bo::Bosque, key)
    w = bo.amb.mundo
    for id in bo.regiones[key]
        a = get(bo.arboles, id, nothing)
        a === nothing && continue
        a.cuerpo === nothing || remove!(w, a.cuerpo)
        a.cuerpo = nothing
        a.tronco = nothing         # el tronco caído sigue su vida como cuerpo normal (se congela con los demás)
        a.modificado && (bo.memoria[id] = a)
        delete!(bo.arboles, id)
    end
    delete!(bo.regiones, key)
end

"Carga las regiones que toca la ventana y descarga las que salieron."
function actualizar_regiones!(bo::Bosque)
    t = bo.amb.terreno
    R = bo.tamRegion
    L = (t.n - 1) * t.dx
    quiero = Set{Tuple{Int,Int}}()
    for rx in floor(Int, t.x0 / R):floor(Int, (t.x0 + L) / R), rz in floor(Int, t.z0 / R):floor(Int, (t.z0 + L) / R)
        push!(quiero, (rx, rz))
    end
    for key in collect(keys(bo.regiones))
        key in quiero || descargar_region!(bo, key)
    end
    for key in quiero
        haskey(bo.regiones, key) || generar_region!(bo, key[1], key[2])
    end
    bo.version += 1
end

# ───────────────────────── Física de los árboles ─────────────────────────

"Rotación que lleva el eje Y a la dirección d."
function rot_y_a(d::V3)
    d = normalize3(d)
    eje = cross3(ARRIBA, d)
    s = len(eje)
    s < 1e-6 && return d.y > 0 ? Q_ID : qaxis(π, V3(1.0, 0.0, 0.0))
    return qaxis(atan(s, d.y), eje / s)
end

"Tronco y 3 ramas principales como cápsulas estáticas (se puede trepar, colgarse, chocar)."
function cuerpo_arbol(a::Arbol)
    b = Body(name = "arbol", kind = STATIC, position = a.pos)
    hT = ESPECIES[a.especie].nombre == "palma" ? a.altura * 0.95 : a.altura * 0.7
    add_collider!(b, Collider(CapsuleShape(a.radio, max(hT / 2 - a.radio, 0.05)); position = V3(0.0, hT / 2, 0.0),
                              material = MAT.wood))
    if a.altura > 5 && ESPECIES[a.especie].nombre != "palma"
        for j in 1:3
            ang = a.yaw + j * 2π / 3
            d = V3(cos(ang) * cos(0.7), sin(0.7), sin(ang) * cos(0.7))
            largo = a.copa * 0.8
            centro = V3(0.0, hT * (0.72 + 0.08 * j), 0.0) + d * (largo / 2)
            add_collider!(b, Collider(CapsuleShape(a.radio * 0.3, largo / 2); position = centro,
                                      rotation = rot_y_a(d), material = MAT.wood))
        end
    end
    b.tipo = "arbol"
    b.sustancia = :madera_verde
    b.userData = a.id
    return b
end

"El árbol cae: se vuelve un tronco dinámico que se desploma y rueda ladera abajo."
function derribar!(bo::Bosque, a::Arbol; hacia::V3 = V3(1.0, 0.0, 0.0))
    a.caido && return
    w = bo.amb.mundo
    a.cuerpo === nothing || remove!(w, a.cuerpo)
    a.cuerpo = nothing
    a.caido = true; a.modificado = true; a.ardiendo = false
    hh = max(a.altura * 0.45 - a.radio, 0.2)
    log = Body(CapsuleShape(a.radio, hh); position = a.pos + V3(0.0, a.altura * 0.45 + 0.05, 0.0), name = "tronco")
    asignar_sustancia!(log, a.quemado > 0.5 ? :carbon : :madera_verde)
    set_mass!(log, π * a.radio^2 * a.altura * 0.9 * (a.quemado > 0.5 ? 350 : 800))
    log.tipo = "tronco"
    log.carbonizado = a.quemado
    d = normalize3(V3(hacia.x, 0.0, hacia.z))
    log.angularVelocity = cross3(ARRIBA, d) * 0.4         # empieza a volcar
    add!(w, log)
    a.tronco = log
    push!(bo.amb.eventos, (:cae_arbol, a.pos))
    bo.version += 1
end

# ───────────────────────── Paso del bosque ─────────────────────────

function paso_bosque!(bo::Bosque, amb::Ambiente, real::Float64, dtc::Float64)
    t = amb.terreno; w = amb.mundo
    bo.contador += 1
    viento = amb.viento
    vv = len(viento)
    sueltas = count(b -> b.tipo == "fruta", w.bodies)
    cambio = false
    staticCambio = false
    for a in values(bo.arboles)
        a.caido && continue
        es = ESPECIES[a.especie]
        dentro_ventana(t, a.pos.x, a.pos.z) || continue
        i = indice(t, a.pos.x); k = indice_z(t, a.pos.z)
        lluvia = amb.precip[gruesa(amb, i), gruesa(amb, k)]
        # humedad del árbol: sigue al suelo; la lluvia moja la copa
        objetivo = max(t.humedad[i, k], lluvia > 1e-7 ? 0.9 : 0.0)
        a.humedad += (objetivo - a.humedad) * min(1.0, dtc / 3600)
        # proxy de física: solo cerca del foco
        d2 = (a.pos.x - bo.foco.x)^2 + (a.pos.z - bo.foco.z)^2
        if a.cuerpo === nothing && d2 < bo.radioFisica^2
            a.cuerpo = cuerpo_arbol(a); add!(w, a.cuerpo); staticCambio = true
        elseif a.cuerpo !== nothing && d2 > (bo.radioFisica * 1.2)^2
            remove!(w, a.cuerpo); a.cuerpo = nothing; staticCambio = true
        end
        # fuego
        if !a.ardiendo && a.quemado < 1
            f = t.fuego[i, k]
            if f > 0.3 && a.humedad < 0.6 && rand() < real * 0.3 * f * (1 - a.humedad)
                a.ardiendo = true; a.modificado = true; cambio = true
                push!(amb.eventos, (:prende, a.pos + V3(0.0, a.altura * 0.6, 0.0)))
            end
        end
        if a.ardiendo
            a.quemado = min(1.0, a.quemado + real / (120 + a.altura * 6) * (1 - 0.7 * a.humedad))
            a.frutas = 0
            # el fuego de la copa cae al suelo de alrededor
            rr = ceil(Int, a.copa / t.dx)
            for da in -rr:rr, db in -rr:rr
                ii = clamp(i + da, 1, t.n); kk = clamp(k + db, 1, t.n)
                (da * da + db * db) * t.dx^2 <= a.copa^2 && (t.fuego[ii, kk] = max(t.fuego[ii, kk], 0.5))
            end
            if lluvia > 2e-6 || a.quemado >= 1
                a.ardiendo = false; cambio = true
            end
            if a.quemado > 0.75 && rand() < real * 0.02
                derribar!(bo, a; hacia = vv > 0.5 ? viento : V3(cos(a.yaw), 0.0, sin(a.yaw)))
                staticCambio = true
                continue
            end
        end
        # vendavales tumban árboles altos
        if vv > 28 && a.altura > 15 && rand() < real * 1e-4 * (vv - 28)
            derribar!(bo, a; hacia = viento); staticCambio = true
            continue
        end
        # frutas: crecen, maduran y caen (más con viento)
        if es.fruta && a.quemado < 0.3
            T = t.temperatura[i, k]
            if T > 10 && a.frutas < es.maxFrutas && rand() < dtc / (86400 * 2) * es.maxFrutas * 0.5
                a.frutas += 1
            end
            if a.frutas > 0 && rand() < dtc / (86400 * 4) * a.frutas * (1 + vv / 5)
                soltar_fruta!(bo, a) && (sueltas += 1)
            end
        end
    end
    staticCambio && (cambio = true)
    (cambio || bo.contador % 20 == 0) && estampar_dosel!(bo)
    cambio && (bo.version += 1)
end

"Suelta una fruta del árbol (cae con física). Devuelve false si no se pudo."
function soltar_fruta!(bo::Bosque, a::Arbol)
    a.frutas <= 0 && return false
    es = ESPECIES[a.especie]
    a.frutas -= 1
    a.modificado = true
    d2 = (a.pos.x - bo.foco.x)^2 + (a.pos.z - bo.foco.z)^2
    w = bo.amb.mundo
    # lejos del foco la fruta simplemente cae al suelo sin simularla (LOD)
    (d2 > bo.radioFisica^2 || count(b -> b.tipo == "fruta", w.bodies) >= bo.maxFrutasSueltas) && return false
    ang = rand() * 2π; r = sqrt(rand()) * a.copa * 0.7
    p = a.pos + V3(cos(ang) * r, a.altura * (0.75 + 0.15 * rand()), sin(ang) * r)
    f = Body(SphereShape(es.radioFruta); position = p, name = "fruta")
    asignar_sustancia!(f, :fruta)
    f.tipo = "fruta"
    f.userData = a.id
    add!(w, f)
    return true
end

"Sacude un árbol (un chimpancé, un golpe): caen frutas según la fuerza (N)."
function sacudir!(bo::Bosque, a::Arbol, fuerza::Real)
    n = min(a.frutas, floor(Int, fuerza / 400 * (0.5 + rand())))
    for _ in 1:n
        soltar_fruta!(bo, a)
    end
    return n
end

"Coge una fruta directamente del árbol (devuelve true si había)."
function tomar_fruta!(bo::Bosque, a::Arbol)
    a.frutas <= 0 && return false
    a.frutas -= 1; a.modificado = true
    return true
end

"Árboles en pie a menos de `radio` metros de p."
arboles_cerca(bo::Bosque, p::V3, radio::Real) =
    [a for a in values(bo.arboles) if !a.caido && (a.pos.x - p.x)^2 + (a.pos.z - p.z)^2 <= radio^2]

"Árbol al que pertenece un cuerpo (tronco/ramas), o nothing."
arbol_de(bo::Bosque, b::Body) = b.tipo == "arbol" ? get(bo.arboles, b.userData, nothing) : nothing

# ───────────────────────── Copas: sombra, lluvia, viento, combustible ─────────────────────────

function estampar_dosel!(bo::Bosque)
    amb = bo.amb; t = amb.terreno; n = t.n
    fill!(t.dosel, 0.0); fill!(t.doselSombra, 0.0)
    s = amb.solDir
    for a in values(bo.arboles)
        a.caido && continue
        cob = 0.85 * (1 - a.quemado)
        cob <= 0.02 && continue
        estampar_disco!(t.dosel, t, a.pos.x, a.pos.z, a.copa, cob)
        if s.y > 0.05
            hC = a.altura * 0.75
            ox = clamp(-s.x / s.y * hC, -80.0, 80.0); oz = clamp(-s.z / s.y * hC, -80.0, 80.0)
            estampar_disco!(t.doselSombra, t, a.pos.x + ox, a.pos.z + oz, a.copa, cob)
        end
    end
end

function estampar_disco!(M, t::Terreno, x::Float64, z::Float64, r::Float64, v::Float64)
    ci = indice(t, x); ck = indice_z(t, z)
    rr = ceil(Int, r / t.dx)
    for a in -rr:rr, b in -rr:rr
        i = ci + a; k = ck + b
        (i < 1 || k < 1 || i > t.n || k > t.n) && continue
        d2 = (coord_x(t, i) - x)^2 + (coord_z(t, k) - z)^2
        d2 > r * r && continue
        M[i, k] = 1 - (1 - M[i, k]) * (1 - v * (1 - 0.3 * d2 / (r * r)))   # copas que se solapan
    end
end

# ───────────────────────── Fuego y rayos ─────────────────────────

function fuentes_bosque!(bo::Bosque, nuevas)
    for a in values(bo.arboles)
        a.ardiendo || continue
        push!(nuevas, FuenteCalor(a.pos + V3(0.0, a.altura * 0.6, 0.0), 5e6 * (1 - a.quemado) * (a.altura / 20)))
    end
end

"Un rayo busca lo más alto cerca de p (40 m). Devuelve el punto de impacto o nothing."
function rayo_en_bosque!(bo::Bosque, amb::Ambiente, p::V3)
    mejor = nothing; hmax = -Inf
    for a in arboles_cerca(bo, p, 40.0)
        top = a.pos.y + a.altura
        if top > hmax
            hmax = top; mejor = a
        end
    end
    mejor === nothing && return nothing
    if mejor.humedad < 0.45
        mejor.ardiendo = true; mejor.modificado = true
        bo.version += 1
    end
    return mejor.pos + V3(0.0, mejor.altura, 0.0)
end

function encender_arbol_cerca!(bo::Bosque, p::V3, radio::Real)
    for a in arboles_cerca(bo, p, radio)
        if a.humedad < 0.7 && a.quemado < 1
            a.ardiendo = true; a.modificado = true
            bo.version += 1
        end
    end
end
