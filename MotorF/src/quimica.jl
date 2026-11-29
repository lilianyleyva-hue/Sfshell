# quimica.jl — Materiales con propiedades reales, calor, fuego, rayos y pudrición
#
# No se simulan átomos: cada sustancia tiene las propiedades que medirías en un laboratorio
# (densidad, calor específico, temperatura de ignición, calor de combustión...) y con ellas se
# calcula lo que se VE en la vida real:
#   • los objetos se calientan al sol y con el fuego, se enfrían con el aire, el agua y la lluvia
#     (convección, radiación de Stefan-Boltzmann y evaporación con calor latente),
#   • lo mojado tiene que secarse antes de arder (por eso la madera húmeda no prende),
#   • al arder pierden masa, se carbonizan y calientan lo que tienen cerca (radiación),
#   • el fuego del suelo se propaga por la hierba y los árboles: más rápido a favor del viento,
#     cuesta arriba y con la vegetación seca; la lluvia lo apaga; deja ceniza,
#   • en las tormentas caen rayos sobre lo más alto (árboles) y pueden empezar incendios,
#   • la fruta madura y se pudre más rápido con calor y humedad.

struct Sustancia
    nombre::String
    densidad::Float64          # kg/m³
    calorEspecifico::Float64   # J/(kg·K)
    conductividad::Float64     # W/(m·K)
    tIgnicion::Float64         # °C (Inf = no arde)
    calorCombustion::Float64   # J/kg
    velQuemado::Float64        # kg/(m²·s) ardiendo con buen aire
    absorcion::Float64         # cuánta agua retiene (0 vidrio … 1 esponja)
    pudricion::Float64         # 1/s a 25 °C (0 = no se pudre)
    albedo::NTuple{3,Float64}  # color para el dibujo (PBR)
    rugosidad::Float64
    metalico::Float64
    material::Material         # fricción/rebote para la física
end

const SUSTANCIAS = Dict{Symbol,Sustancia}(
    :generica     => Sustancia("genérica", 1000, 1500, 0.5, Inf, 0, 0, 0.2, 0, (0.5, 0.5, 0.5), 0.7, 0, MAT.standard),
    :madera_seca  => Sustancia("madera seca", 550, 1700, 0.12, 300, 1.6e7, 0.012, 0.6, 0, (0.55, 0.40, 0.25), 0.8, 0, MAT.wood),
    :madera_verde => Sustancia("madera verde", 800, 2400, 0.2, 360, 1.0e7, 0.006, 0.5, 0, (0.45, 0.33, 0.20), 0.8, 0, MAT.wood),
    :hoja         => Sustancia("hojas", 400, 2000, 0.1, 260, 1.5e7, 0.02, 0.8, 1e-6, (0.20, 0.45, 0.12), 0.6, 0, MAT.grass),
    :fruta        => Sustancia("fruta", 950, 3600, 0.5, Inf, 0, 0, 0.2, 4e-6, (0.85, 0.55, 0.15), 0.45, 0,
                               Material(0.6, 0.15, 950, 0.05; wet = 0.4)),
    :carne        => Sustancia("carne/piel", 1050, 3500, 0.45, 600, 2.0e7, 0.002, 0.3, 2e-6, (0.55, 0.42, 0.38), 0.6, 0, MAT.standard),
    :hueso        => Sustancia("hueso", 1900, 1300, 0.4, Inf, 0, 0, 0.1, 0, (0.88, 0.85, 0.78), 0.6, 0, MAT.standard),
    :roca         => Sustancia("roca", 2600, 800, 2.5, Inf, 0, 0, 0.05, 0, (0.45, 0.43, 0.40), 0.85, 0, MAT.rock),
    :tierra       => Sustancia("tierra", 1600, 1000, 0.8, Inf, 0, 0, 0.5, 0, (0.45, 0.33, 0.22), 0.95, 0, MAT.dirt),
    :metal        => Sustancia("metal", 7800, 460, 50, Inf, 0, 0, 0.0, 0, (0.60, 0.60, 0.62), 0.35, 1.0, MAT.steel),
    :hielo        => Sustancia("hielo", 917, 2100, 2.2, Inf, 0, 0, 0.0, 0, (0.85, 0.92, 0.97), 0.1, 0, MAT.ice),
    :carbon       => Sustancia("carbón", 350, 1000, 0.1, 350, 3.0e7, 0.004, 0.5, 0, (0.06, 0.05, 0.05), 0.95, 0, MAT.wood),
    :ceniza       => Sustancia("ceniza", 300, 800, 0.1, Inf, 0, 0, 0.7, 0, (0.55, 0.55, 0.53), 1.0, 0, MAT.dirt),
)

sustancia(b::Body) = get(SUSTANCIAS, b.sustancia, SUSTANCIAS[:generica])

"Asigna una sustancia a un cuerpo (y su combustible: toda su masa si es inflamable)."
function asignar_sustancia!(b::Body, s::Symbol; combustible = nothing, material::Bool = true)
    haskey(SUSTANCIAS, s) || error("Sustancia desconocida: $s (añádela a MotorF.SUSTANCIAS)")
    b.sustancia = s
    su = SUSTANCIAS[s]
    material && for c in b.colliders
        c.material = su.material
    end
    b.combustible = combustible === nothing ? (isfinite(su.tIgnicion) ? volumen_cuerpo(b) * su.densidad : 0.0) :
                    Float64(combustible)
    return b
end

volumen_cuerpo(b::Body) = sum((c.isTrigger || c.shape.kind == PLANE) ? 0.0 : volume(c.shape) for c in b.colliders; init = 0.0)

function area_cuerpo(b::Body)
    A = 0.0
    for c in b.colliders
        (c.isTrigger || c.shape.kind == PLANE) && continue
        s = c.shape
        if s.kind == SPHERE
            A += 4π * s.radius^2
        elseif s.kind == CAPSULE
            A += 4π * s.radius^2 + 2π * s.radius * 2 * s.halfHeight
        elseif s.kind == BOX
            h = s.half
            A += 8 * (h.x * h.y + h.y * h.z + h.x * h.z)
        end
    end
    return max(A, 1e-3)
end

"Fuentes de calor de este paso: (posición, potencia en W)."
struct FuenteCalor
    p::V3
    potencia::Float64
end

const SIGMA = 5.670374e-8

# ───────────────────────── Calor y combustión de los cuerpos ─────────────────────────

function paso_calor_cuerpos!(amb::Ambiente, dt::Float64, fuentes, nuevas)
    w = amb.mundo
    t = amb.terreno
    L = t.n * t.dx
    quitar = Body[]
    for b in w.bodies
        b.kind == STATIC && b.combustible <= 0 && continue
        isempty(b.colliders) && continue
        s = sustancia(b)
        p = b.position
        dentro = t.x0 <= p.x <= t.x0 + L && t.z0 <= p.z <= t.z0 + L
        Ta = dentro ? t.temperatura[indice(t, p.x), indice_z(t, p.z)] : amb.tempAire
        A = area_cuerpo(b)
        mT = max(volumen_cuerpo(b) * s.densidad, 0.01)
        C = mT * s.calorEspecifico
        T = b.temperatura
        wl, _ = water_at(w, p)
        sumergido = wl > p.y
        vrel = len(b.velocity - wind_at(w, p))
        # convección (aire o agua) y radiación térmica
        hc = sumergido ? 500.0 : 10.0 + 4.0 * vrel
        Q = -hc * A * (T - Ta) - 0.9 * SIGMA * A * ((T + 273.15)^4 - (Ta + 273.15)^4)
        # sol (lo que no refleja su color)
        if dentro && amb.sol > 0
            alb = (s.albedo[1] + s.albedo[2] + s.albedo[3]) / 3 * (1 - 0.7 * b.carbonizado)
            Q += 1000 * amb.luz[indice(t, p.x), indice_z(t, p.z)] * (A / 4) * (1 - alb)
        end
        # radiación del fuego cercano
        for f in fuentes
            d2 = len2(f.p - p)
            d2 > 400 && continue
            Q += f.potencia * 0.3 * (A / 4) / (4π * max(d2, 0.25))
        end
        # agua sobre el cuerpo: evaporarla roba calor (calor latente 2.26 MJ/kg)
        if sumergido
            b.wetness = 1.0
        elseif b.wetness > 0
            mAgua = b.wetness * A * 0.5 * max(s.absorcion, 0.05)
            e = min(mAgua, dt * A * 2e-5 * (1 + 0.08 * max(T - 20, 0.0)) * (1 + 0.2 * vrel))
            Q -= e / dt * 2.26e6
            b.wetness = max(0.0, b.wetness - e / max(A * 0.5 * max(s.absorcion, 0.05), 1e-6))
        end
        # combustión
        if b.ardiendo
            r = s.velQuemado * A * (1 - 0.8 * b.wetness) * (1 + 0.15 * vrel)
            r = min(r, b.combustible / dt)
            b.combustible -= r * dt
            Q += r * s.calorCombustion * 0.35
            push!(nuevas, FuenteCalor(p, r * s.calorCombustion))
            b.carbonizado = min(1.0, b.carbonizado + r * dt / (mT * 0.8))
            if b.kind == DYNAMIC && r > 0
                set_mass!(b, max(b.mass - r * dt, 0.02))      # lo que arde pesa menos
            end
            if b.combustible <= 1e-3 || b.wetness > 0.5 || sumergido || T < s.tIgnicion - 200
                b.ardiendo = false
                b.combustible <= 1e-3 && (b.sustancia = b.carbonizado > 0.9 ? :ceniza : :carbon)
            end
        elseif T >= s.tIgnicion && b.wetness < 0.15 && b.combustible > 0 && !sumergido
            b.ardiendo = true
            push!(amb.eventos, (:prende, p))
        end
        b.temperatura = clamp(T + Q * dt / C, -60.0, 1500.0)
        # pudrición (fruta, carne...): calor y humedad la aceleran (Q10 ≈ 2)
        if s.pudricion > 0 && b.temperatura > 0
            b.estado += dt * amb.escalaTiempo * s.pudricion * 2.0^((b.temperatura - 25) / 10) * (1 + b.wetness)
            b.estado >= 1 && push!(quitar, b)
        end
    end
    for b in quitar
        push!(amb.eventos, (:podrido, b.position))
        remove!(w, b)
    end
end

# ───────────────────────── Fuego del suelo ─────────────────────────

"Combustible de una celda: hierba y hojarasca + copas de árboles."
@inline combustible_celda(t::Terreno, i, k) = t.vegetacion[i, k] * 0.6 + t.dosel[i, k] * 0.8

function paso_fuego_suelo!(amb::Ambiente, dt::Float64, fuentes::Vector{FuenteCalor})
    t = amb.terreno
    n = t.n
    F = t.fuego
    fill!(t.tmp2, 0.0)
    vw = amb.viento
    hay = false
    for k in 1:n, i in 1:n
        f = F[i, k]
        f <= 0 && continue
        hay = true
        comb = combustible_celda(t, i, k)
        lluvia = amb.precip[gruesa(amb, i), gruesa(amb, k)]
        if comb < 0.02 || t.agua[i, k] > 0.005 || t.oceano[i, k] || t.nieve[i, k] > 0.02
            F[i, k] = 0.0
            continue
        end
        # crece hasta lo que da el combustible; la lluvia lo apaga
        f += dt * 0.2 * (min(1.0, comb * 1.5) - f) - dt * lluvia * 2e5 - dt * 0.2 * max(t.humedad[i, k] - 0.6, 0.0)
        t.vegetacion[i, k] = max(t.vegetacion[i, k] - dt * 0.015 * f, 0.0)
        t.humedad[i, k] = max(t.humedad[i, k] - dt * 0.01 * f, 0.0)
        t.ceniza[i, k] = max(t.ceniza[i, k], 0.8 * f)
        if f <= 0.01
            F[i, k] = 0.0
            continue
        end
        F[i, k] = f
        push!(fuentes, FuenteCalor(V3(coord_x(t, i), t.altura[i, k] + 0.5, coord_z(t, k)), f * 4e5 * t.dx^2))
        # propagación a los 8 vecinos
        for a in -1:1, b in -1:1
            (a == 0 && b == 0) && continue
            ii = i + a; kk = k + b
            (ii < 1 || kk < 1 || ii > n || kk > n) && continue
            F[ii, kk] > 0 && continue
            cj = combustible_celda(t, ii, kk)
            cj < 0.05 && continue
            dist = sqrt(Float64(a * a + b * b))
            dirx = a / dist; dirz = b / dist
            vien = dirx * vw.x + dirz * vw.z                      # a favor del viento
            pend = (t.base[ii, kk] - t.base[i, k]) / (dist * t.dx)  # cuesta arriba
            seco = (1 - t.humedad[ii, kk])^3
            tasa = 0.08 * f * cj * seco * exp(0.25 * vien) * exp(3 * clamp(pend, -0.5, 1.0)) / dist
            rand() < tasa * dt && (t.tmp2[ii, kk] = 0.2)
        end
    end
    if hay
        for k in 1:n, i in 1:n
            t.tmp2[i, k] > 0 && F[i, k] == 0 && (F[i, k] = t.tmp2[i, k])
        end
    end
end

"Ceniza: la lluvia la lava poco a poco y la hierba vuelve a crecer encima."
function paso_ceniza!(amb::Ambiente, dtc::Float64)
    t = amb.terreno
    for k in 1:t.n, i in 1:t.n
        c = t.ceniza[i, k]
        c <= 0 && continue
        t.fuego[i, k] > 0 && continue
        lluvia = amb.precip[gruesa(amb, i), gruesa(amb, k)]
        t.ceniza[i, k] = max(0.0, c - dtc * (2e-7 + lluvia * 30) - dtc * t.vegetacion[i, k] * 1e-6)
    end
end

# ───────────────────────── Rayos ─────────────────────────

function paso_rayos!(amb::Ambiente, real::Float64)
    t = amb.terreno
    maxmm = maximum(amb.precip) * 3.6e6
    nubes = sum(nubes_cobertura(amb)) / amb.m^2
    (maxmm < 6 || nubes < 0.4) && return
    # probabilidad de rayo por segundo real (tormentas fuertes: varios por minuto)
    rand() < real * amb.escalaTiempo / 60 * 0.05 * (maxmm / 10) || return
    # cae donde llueve, sobre lo más alto de la zona
    I = rand(1:amb.m); K = rand(1:amb.m)
    amb.precip[I, K] * 3.6e6 < 2 && return
    x = gruesa_x(amb, I) + (rand() - 0.5) * t.dx * amb.f
    z = gruesa_x(amb, K) - t.x0 + t.z0 + (rand() - 0.5) * t.dx * amb.f
    p = V3(x, altura_en(t, x, z), z)
    if amb.bosque !== nothing
        q = rayo_en_bosque!(amb.bosque, amb, p)
        q === nothing || (p = q)
    else
        i = indice(t, x); k = indice_z(t, z)
        t.humedad[i, k] < 0.35 && (t.fuego[i, k] = 0.6)
    end
    push!(amb.eventos, (:rayo, p))
end

# ───────────────────────── Encender a mano ─────────────────────────

"Prende fuego en `p`: al cuerpo más cercano, al árbol, o a la hierba."
function encender!(amb::Ambiente, p::V3; radio::Float64 = 1.5)
    for b in query_bodies(amb.mundo, p, radio; includeStatic = true)
        s = sustancia(b)
        if isfinite(s.tIgnicion) && b.combustible > 0
            b.temperatura = s.tIgnicion + 80
        end
    end
    amb.bosque === nothing || encender_arbol_cerca!(amb.bosque, p, radio + 2)
    t = amb.terreno
    i = indice(t, p.x); k = indice_z(t, p.z)
    combustible_celda(t, i, k) > 0.05 && (t.fuego[i, k] = max(t.fuego[i, k], 0.5))
    push!(amb.eventos, (:prende, p))
end

# ───────────────────────── Paso completo ─────────────────────────

"Química de un paso del clima: fuego del suelo, calor de los cuerpos, rayos, ceniza."
function paso_quimica!(amb::Ambiente, real::Float64, dtc::Float64)
    viejas = amb.fuentesCalor
    nuevas = FuenteCalor[]
    paso_fuego_suelo!(amb, real, nuevas)
    amb.bosque === nothing || fuentes_bosque!(amb.bosque, nuevas)
    paso_calor_cuerpos!(amb, real, viejas, nuevas)
    paso_rayos!(amb, real)
    paso_ceniza!(amb, dtc)
    amb.fuentesCalor = nuevas
    # el fuego calienta el aire de su celda (derrite nieve, seca el suelo de al lado)
    t = amb.terreno
    for f in nuevas
        i = indice(t, f.p.x); k = indice_z(t, f.p.z)
        t.temperatura[i, k] += min(f.potencia / 2e4, 300.0)
        t.nieve[i, k] = max(0.0, t.nieve[i, k] - real * 1e-3)
    end
    length(amb.eventos) > 200 && deleteat!(amb.eventos, 1:(length(amb.eventos) - 200))
end
