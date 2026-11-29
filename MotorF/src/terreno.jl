# terreno.jl — Motor de física F (9/12)
# Generador de terreno: continente con costa, montañas de crestas, colinas, valles tallados por
# erosión, ríos, lagos y CUEVAS (túneles tipo "gusano de Perlin" y cavernas).
#
# El terreno NO es un dibujo aparte: es directamente el suelo del motor de física
# (implementa terrain_sdf / terrain_normal / terrain_material / water_field_at).
# Por eso cuando el clima lo cambia (lluvia, ríos, deslizamientos, roderas) la física lo nota al
# instante y los objetos ruedan, resbalan, se hunden o flotan de forma natural.

# ───────────────────────── Cuevas (SDF exacto de túneles) ─────────────────────────

mutable struct Cuevas
    a::Vector{V3}
    b::Vector{V3}
    r::Vector{Float64}
    celda::Float64
    tope::Float64     # distancia máxima que hace falta conocer con exactitud
    rejilla::Dict{NTuple{3,Int},Vector{Int}}
end
Cuevas() = Cuevas(V3[], V3[], Float64[], 12.0, 6.0, Dict{NTuple{3,Int},Vector{Int}}())

function agregar_tunel!(cv::Cuevas, a::V3, b::V3, r::Float64)
    push!(cv.a, a); push!(cv.b, b); push!(cv.r, r)
    k = length(cv.a)
    m = r + cv.tope
    lo = vmin(a, b) - V3(m); hi = vmax(a, b) + V3(m)
    c = cv.celda
    for x in floor(Int, lo.x / c):floor(Int, hi.x / c),
        y in floor(Int, lo.y / c):floor(Int, hi.y / c),
        z in floor(Int, lo.z / c):floor(Int, hi.z / c)
        push!(get!(Vector{Int}, cv.rejilla, (x, y, z)), k)
    end
end

"Distancia con signo a la cueva más cercana (<0 dentro del túnel)."
function sdf_cuevas(cv::Cuevas, p::V3)
    c = cv.celda
    lst = get(cv.rejilla, (floor(Int, p.x / c), floor(Int, p.y / c), floor(Int, p.z / c)), nothing)
    lst === nothing && return cv.tope
    d = cv.tope
    for k in lst
        q = closest_on_segment(p, cv.a[k], cv.b[k])
        d = min(d, len(p - q) - cv.r[k])
    end
    return d
end

# ───────────────────────── Huellas (detalle fino de 25 cm) ─────────────────────────
# El terreno grueso tiene celdas de metros; las roderas y pisadas se guardan aparte en
# baldosas finas que solo existen donde algo pisó.

const HT = 32          # celdas por baldosa
const HDX = 0.25       # m por celda fina

mutable struct Huellas
    tiles::Dict{Tuple{Int,Int},Matrix{Float64}}
    version::Int
end
Huellas() = Huellas(Dict{Tuple{Int,Int},Matrix{Float64}}(), 0)

@inline function hval(hu::Huellas, gi::Int, gk::Int)
    t = get(hu.tiles, (fld(gi, HT), fld(gk, HT)), nothing)
    t === nothing && return 0.0
    return t[mod(gi, HT) + 1, mod(gk, HT) + 1]
end

"Desplazamiento fino del suelo en (x, z): negativo = hundido (rodera), positivo = borde levantado."
function huella_en(hu::Huellas, x::Float64, z::Float64)
    isempty(hu.tiles) && return 0.0
    fx = x / HDX; fz = z / HDX
    gi = floor(Int, fx); gk = floor(Int, fz)
    tx = fx - gi; tz = fz - gk
    li = mod(gi, HT); lk = mod(gk, HT)
    if li < HT - 1 && lk < HT - 1
        t = get(hu.tiles, (fld(gi, HT), fld(gk, HT)), nothing)
        t === nothing && return 0.0
        a = t[li + 1, lk + 1]; b = t[li + 2, lk + 1]; c = t[li + 1, lk + 2]; d = t[li + 2, lk + 2]
    else
        a = hval(hu, gi, gk); b = hval(hu, gi + 1, gk); c = hval(hu, gi, gk + 1); d = hval(hu, gi + 1, gk + 1)
    end
    return (a * (1 - tx) + b * tx) * (1 - tz) + (c * (1 - tx) + d * tx) * tz
end

function sumar_huella!(hu::Huellas, gi::Int, gk::Int, dv::Float64)
    key = (fld(gi, HT), fld(gk, HT))
    t = get!(() -> zeros(HT, HT), hu.tiles, key)
    t[mod(gi, HT) + 1, mod(gk, HT) + 1] += dv
end

# ───────────────────────── Terreno ─────────────────────────

mutable struct Terreno
    n::Int                       # vértices por lado
    dx::Float64                  # metros entre vértices
    x0::Float64                  # esquina (x, z) del vértice [1, 1]
    z0::Float64
    nivelMar::Float64
    # Capas (m)
    roca::Matrix{Float64}
    suelo::Matrix{Float64}       # tierra/sedimento sobre la roca
    nieve::Matrix{Float64}
    hielo::Matrix{Float64}       # hielo flotando sobre el agua
    agua::Matrix{Float64}        # lámina de agua (charcos, ríos, lagos, mar)
    sedimento::Matrix{Float64}   # tierra que arrastra el agua
    # Estado
    humedad::Matrix{Float64}     # 0..1 humedad del suelo
    vegetacion::Matrix{Float64}  # 0..1
    temperatura::Matrix{Float64} # °C a ras de suelo
    # Agua (modelo de "tuberías virtuales")
    fL::Matrix{Float64}; fR::Matrix{Float64}; fT::Matrix{Float64}; fB::Matrix{Float64}
    vx::Matrix{Float64}; vz::Matrix{Float64}
    # Derivados
    base::Matrix{Float64}        # roca + suelo + nieve
    altura::Matrix{Float64}      # superficie sólida que ve la física (+ hielo grueso)
    oceano::BitMatrix
    sumidero::BitMatrix          # bocas de cueva: el agua se cuela dentro
    tmp1::Matrix{Float64}
    tmp2::Matrix{Float64}
    cuevas::Cuevas
    huellas::Huellas
    ruido::Perlin
    version::Int                 # sube cuando cambia la forma (para redibujar)
    # Bosque, fuego y mundo infinito
    dosel::Matrix{Float64}       # cobertura de copas de árboles 0..1 (lluvia, viento, raíces)
    doselSombra::Matrix{Float64} # sombra de las copas proyectada según el sol
    fuego::Matrix{Float64}       # intensidad del fuego en la celda 0..1
    ceniza::Matrix{Float64}      # 0..1 suelo quemado
    gen::Any                     # generador del mundo infinito (o nothing si es un mapa fijo)
end

@inline coord_x(t::Terreno, i::Int) = t.x0 + (i - 1) * t.dx
@inline coord_z(t::Terreno, k::Int) = t.z0 + (k - 1) * t.dx
@inline indice(t::Terreno, x::Float64) = clamp(round(Int, (x - t.x0) / t.dx) + 1, 1, t.n)
@inline indice_z(t::Terreno, z::Float64) = clamp(round(Int, (z - t.z0) / t.dx) + 1, 1, t.n)

"Muestra bilineal de una capa en coordenadas de mundo."
@inline function bilineal(M::Matrix{Float64}, t::Terreno, x::Float64, z::Float64)
    n = t.n
    gx = clamp((x - t.x0) / t.dx, 0.0, n - 1.000001)
    gz = clamp((z - t.z0) / t.dx, 0.0, n - 1.000001)
    i = floor(Int, gx); k = floor(Int, gz)
    fx = gx - i; fz = gz - k
    i += 1; k += 1
    return (M[i, k] * (1 - fx) + M[i + 1, k] * fx) * (1 - fz) + (M[i, k + 1] * (1 - fx) + M[i + 1, k + 1] * fx) * fz
end

"Muestra bilineal en coordenadas de rejilla (1..n)."
@inline function muestra(M::Matrix{Float64}, n::Int, fi::Float64, fk::Float64)
    fi = clamp(fi, 1.0, n - 0.000001); fk = clamp(fk, 1.0, n - 0.000001)
    i = floor(Int, fi); k = floor(Int, fk)
    tx = fi - i; tz = fk - k
    i2 = min(i + 1, n); k2 = min(k + 1, n)
    return (M[i, k] * (1 - tx) + M[i2, k] * tx) * (1 - tz) + (M[i, k2] * (1 - tx) + M[i2, k2] * tx) * tz
end

"Altura del suelo sólido y su pendiente (gx, gz) en (x, z)."
function altura_y_gradiente(t::Terreno, x::Float64, z::Float64)
    n = t.n; M = t.altura
    gx = clamp((x - t.x0) / t.dx, 0.0, n - 1.000001)
    gz = clamp((z - t.z0) / t.dx, 0.0, n - 1.000001)
    i = floor(Int, gx); k = floor(Int, gz)
    fx = gx - i; fz = gz - k
    i += 1; k += 1
    a = M[i, k]; b = M[i + 1, k]; c = M[i, k + 1]; d = M[i + 1, k + 1]
    h = (a * (1 - fx) + b * fx) * (1 - fz) + (c * (1 - fx) + d * fx) * fz
    dhx = ((b - a) * (1 - fz) + (d - c) * fz) / t.dx
    dhz = ((c - a) * (1 - fx) + (d - b) * fx) / t.dx
    return h + huella_en(t.huellas, x, z), dhx, dhz
end

altura_en(t::Terreno, x::Real, z::Real) = altura_y_gradiente(t, Float64(x), Float64(z))[1]

"¿(x, z) está dentro de la zona simulada del terreno (la ventana, en un mundo infinito)?"
@inline dentro_ventana(t::Terreno, x::Real, z::Real; margen::Real = 0.0) =
    t.x0 + margen <= x <= t.x0 + (t.n - 1) * t.dx - margen && t.z0 + margen <= z <= t.z0 + (t.n - 1) * t.dx - margen

# ───────────────────────── Interfaz con el motor de física ─────────────────────────

function terrain_sdf(t::Terreno, p::V3)
    h, gx, gz = altura_y_gradiente(t, p.x, p.z)
    dy = p.y - h
    s = dy / sqrt(1 + gx * gx + gz * gz)
    (dy > 12.0 || isempty(t.cuevas.a)) && return s
    return max(s, -sdf_cuevas(t.cuevas, p))
end

terrain_normal(t::Terreno, p::V3) = sdf_normal(t, p, 0.08)

"¿El punto está dentro de una cueva (bajo tierra, en un túnel)?"
en_cueva(t::Terreno, p::V3) = !isempty(t.cuevas.a) && p.y < altura_en(t, p.x, p.z) - 0.5 && sdf_cuevas(t.cuevas, p) < 0.5

"Material del suelo en p: sale de la roca, la tierra, la hierba, la humedad, la nieve y el hielo."
function terrain_material(t::Terreno, p::V3)
    i = indice(t, p.x); k = indice_z(t, p.z)
    hum = t.humedad[i, k]
    if en_cueva(t, p)
        # dentro de la cueva: roca, mojada si el agua se filtra desde arriba
        return Material(friction_of(MAT.rock, hum), 0.25, 2600.0, 0.01; wet = friction_of(MAT.rock, hum))
    end
    T = t.temperatura[i, k]
    if t.hielo[i, k] > 0.08
        return MAT.ice   # lago o charco congelado
    end
    s = t.suelo[i, k]
    # base: roca desnuda, arena de playa o tierra
    if s < 0.15
        m = MAT.rock
        f = friction_of(MAT.rock, hum)
        m = Material(f, m.restitution, m.density, m.rollingFriction; wet = f)
    else
        playa = (t.base[i, k] < t.nivelMar + 2.0) ? 1.0 : 0.0
        m = mixmat(MAT.dirt, MAT.sand, playa)
        m = mixmat(m, MAT.grass, t.vegetacion[i, k] * 0.8)
        # mojado: la tierra se vuelve barro (la arena no)
        barro = clamp((hum - 0.45) / 0.4, 0.0, 1.0) * (1 - playa)
        f = friction_of(m, hum)
        m = Material(f, m.restitution, m.density, m.rollingFriction; wet = f)
        m = mixmat(m, MAT.mud, barro)
    end
    # charco encima: superficie mojada
    if t.agua[i, k] > 0.003
        f = min(m.friction, m.wetFriction)
        m = Material(f, m.restitution * 0.5, m.density, m.rollingFriction + 0.01; wet = f)
    end
    # helada: el agua del suelo se congela (hielo negro)
    if T < 0 && (t.agua[i, k] > 0.001 || hum > 0.8) && t.nieve[i, k] < 0.02
        m = mixmat(m, MAT.ice, clamp(-T / 3, 0.0, 1.0))
    end
    # nieve: cubre todo
    if t.nieve[i, k] > 0.01
        nv = MAT.snow
        if T > 0.5   # nieve húmeda y pesada
            nv = Material(0.2, 0.0, 500.0, 0.18; wet = 0.15)
        end
        m = mixmat(m, nv, clamp(t.nieve[i, k] / 0.08, 0.0, 1.0))
    end
    return m
end

"Nivel y corriente del agua en p (bajo tierra, dentro de una cueva, no hay lámina)."
function water_field_at(t::Terreno, p::V3)
    d = bilineal(t.agua, t, p.x, p.z)
    d < 0.01 && return (-Inf, CERO)
    b = bilineal(t.base, t, p.x, p.z)
    p.y < b - 0.5 && return (-Inf, CERO)
    return (b + d, V3(bilineal(t.vx, t, p.x, p.z), 0.0, bilineal(t.vz, t, p.x, p.z)))
end

# ───────────────────────── Superficie / forma ─────────────────────────

"Recalcula base y altura física. Devuelve la caja (i1, k1, i2, k2) de lo que cambió más de `umbral`."
function actualizar_altura!(t::Terreno; umbral::Float64 = 0.002)
    n = t.n
    i1 = n + 1; k1 = n + 1; i2 = 0; k2 = 0
    for k in 1:n, i in 1:n
        b = t.roca[i, k] + t.suelo[i, k] + t.nieve[i, k]
        t.base[i, k] = b
        hs = b + (t.hielo[i, k] > 0.08 ? t.agua[i, k] + t.hielo[i, k] : 0.0)
        if abs(hs - t.altura[i, k]) > umbral
            i1 = min(i1, i); k1 = min(k1, k); i2 = max(i2, i); k2 = max(k2, k)
        end
        t.altura[i, k] = hs
    end
    i2 > 0 && (t.version += 1)
    return (i1, k1, i2, k2)
end

"Color aproximado de una celda (para el visor): roca, tierra, hierba, arena, barro, nieve, hielo."
function color_celda(t::Terreno, i::Int, k::Int)
    s = t.suelo[i, k]; v = t.vegetacion[i, k]; hum = t.humedad[i, k]
    roca = (0.45, 0.43, 0.42); tierra = (0.50, 0.38, 0.25); hierba = (0.25, 0.50, 0.18)
    arena = (0.82, 0.74, 0.52); barro = (0.30, 0.22, 0.14)
    mezcla(a, b, x) = (a[1] + (b[1] - a[1]) * x, a[2] + (b[2] - a[2]) * x, a[3] + (b[3] - a[3]) * x)
    c = tierra
    t.base[i, k] < t.nivelMar + 2.0 && (c = arena)
    c = mezcla(c, hierba, clamp(v, 0.0, 1.0))
    c = mezcla(c, roca, clamp(1 - s / 0.3, 0.0, 1.0))
    c = mezcla(c, barro, clamp((hum - 0.5) / 0.4, 0.0, 1.0) * clamp(s / 0.3, 0.0, 1.0) * (1 - v * 0.6))
    c = (c[1] * (1 - 0.25 * hum), c[2] * (1 - 0.25 * hum), c[3] * (1 - 0.2 * hum))   # mojado = más oscuro
    c = mezcla(c, (0.95, 0.96, 0.98), clamp(t.nieve[i, k] / 0.05, 0.0, 1.0))
    t.hielo[i, k] > 0.02 && (c = mezcla(c, (0.75, 0.88, 0.95), 0.8))
    return (Float32(c[1]), Float32(c[2]), Float32(c[3]))
end

# ───────────────────────── Generación ─────────────────────────

function Terreno(n::Int, dx::Float64, nivelMar::Float64, semilla::Int)
    L = (n - 1) * dx
    z() = zeros(n, n)
    return Terreno(n, dx, -L / 2, -L / 2, nivelMar,
                   z(), z(), z(), z(), z(), z(), z(), z(), fill(15.0, n, n),
                   z(), z(), z(), z(), z(), z(),
                   z(), z(), falses(n, n), falses(n, n), z(), z(),
                   Cuevas(), Huellas(), Perlin(semilla), 0,
                   z(), z(), z(), z(), nothing)
end

"""
    generar_terreno(; n=256, dx=2.5, semilla=1, nivelMar=0.0, alturaMontanas=170.0,
                      numCuevas=24, pasosErosion=300)

Crea un mundo natural: isla/continente con playas, montañas de crestas, colinas, valles
tallados por la lluvia (erosión hidráulica real con el mismo simulador de agua que se usa en
vivo), deslizamientos, ríos y lagos que quedan donde el agua se acumula, y cuevas.
"""
function generar_terreno(; n::Integer = 256, dx::Real = 2.5, semilla::Integer = 1, nivelMar::Real = 0.0,
                         alturaMontanas::Real = 170.0, numCuevas::Integer = 24, pasosErosion::Integer = 300,
                         verbose::Bool = true)
    n = Int(n); dx = Float64(dx); semilla = Int(semilla); nivelMar = Float64(nivelMar)
    alturaMontanas = Float64(alturaMontanas); numCuevas = Int(numCuevas)
    t = Terreno(n, dx, nivelMar, semilla)
    P = t.ruido
    P2 = Perlin(semilla + 101)
    L = (n - 1) * dx
    verbose && println("· Relieve base (continente, montañas, colinas)...")
    for k in 1:n, i in 1:n
        u = coord_x(t, i) / L; v = coord_z(t, k) / L          # -0.5..0.5
        # domain warping: formas orgánicas, no cuadriculadas
        wx = fbm2(P2, u * 3 + 5.2, v * 3 + 1.3, 4)
        wz = fbm2(P2, u * 3 + 9.1, v * 3 + 2.8, 4)
        uu = u + 0.12 * wx; vv = v + 0.12 * wz
        r = sqrt(u * u + v * v) * 2                             # 0 centro … 1 borde
        cont = fbm2(P, uu * 2 + 0.5, vv * 2 + 0.5, 5) * 0.6 + 0.55 - r^2 * 1.15
        mascara = smoothstep(-0.05, 0.4, fbm2(P, uu * 1.5 + 20, vv * 1.5 + 20, 3) + 0.12)
        cresta = ridged2(P, uu * 4 + 7, vv * 4 + 3, 6)
        colinas = fbm2(P, uu * 9 + 40, vv * 9 + 40, 5)
        tierra = clamp(cont * 2.5 + 0.2, 0.0, 1.0)
        h = cont * 55 + mascara * cresta^1.7 * alturaMontanas * tierra + colinas * 7 * tierra
        # llanuras suaves cerca de la costa
        h = h > 0 ? h * smoothstep(0.0, 25.0, h) * 0.6 + h * 0.4 : h
        t.roca[i, k] = h + nivelMar
    end
    # suelo: grueso en llano, fino en pendientes (roca al aire en los riscos)
    for k in 1:n, i in 1:n
        ia = max(i - 1, 1); ib = min(i + 1, n); ka = max(k - 1, 1); kb = min(k + 1, n)
        gx = (t.roca[ib, k] - t.roca[ia, k]) / ((ib - ia) * dx)
        gz = (t.roca[i, kb] - t.roca[i, ka]) / ((kb - ka) * dx)
        pend = sqrt(gx * gx + gz * gz)
        s = clamp(2.5 - pend * 3.5, 0.05, 3.0) * (0.8 + 0.4 * (fbm2(P2, i * 0.05, k * 0.05, 3) + 0.5))
        t.suelo[i, k] = max(s, 0.03)
        t.roca[i, k] -= t.suelo[i, k]
    end
    calcular_oceano!(t)
    actualizar_altura!(t)
    for k in 1:n, i in 1:n
        t.oceano[i, k] && (t.agua[i, k] = max(nivelMar - t.base[i, k], 0.0))
    end

    if pasosErosion > 0
        verbose && println("· Erosión: lluvia sobre el relieve durante $pasosErosion pasos (valles, ríos)...")
        for s in 1:pasosErosion
            for k in 1:n, i in 1:n
                t.oceano[i, k] || (t.agua[i, k] += 0.004)
            end
            paso_agua!(t, 1.0; erosion = 6.0, maxSub = 4)
            s % 3 == 0 && paso_deslizamientos!(t, 30.0)
            for k in 1:n, i in 1:n
                t.oceano[i, k] || (t.agua[i, k] *= 0.985)
            end
        end
        verbose && println("· El agua se asienta en lagos y ríos...")
        for s in 1:120
            paso_agua!(t, 1.0; erosion = 0.0, maxSub = 4)
            for k in 1:n, i in 1:n
                (t.oceano[i, k] || t.agua[i, k] > 0.3) || (t.agua[i, k] *= 0.97)
            end
        end
    end

    # humedad, vegetación y temperatura iniciales
    for k in 1:n, i in 1:n
        t.humedad[i, k] = t.oceano[i, k] ? 1.0 : clamp(0.3 + t.agua[i, k] * 3 + 0.15 * fbm2(P2, i * 0.03, k * 0.03, 3), 0.05, 1.0)
        alt = t.base[i, k] - nivelMar
        t.temperatura[i, k] = 15.0 - 0.0065 * max(alt, 0.0)
        ok = !t.oceano[i, k] && t.suelo[i, k] > 0.2 && alt > 1.5 && alt < alturaMontanas * 0.7
        t.vegetacion[i, k] = ok ? clamp(0.5 + 0.6 * fbm2(P, i * 0.04 + 3, k * 0.04 + 9, 4) + t.humedad[i, k] * 0.3, 0.0, 1.0) : 0.0
        # nieve en las cumbres
        alt > alturaMontanas * 0.65 && (t.nieve[i, k] = 0.05 + (alt - alturaMontanas * 0.65) * 0.01)
    end

    numCuevas > 0 && (verbose && println("· Excavando $numCuevas sistemas de cuevas..."); generar_cuevas!(t, numCuevas, semilla))
    fill!(t.vx, 0.0); fill!(t.vz, 0.0)
    fill!(t.fL, 0.0); fill!(t.fR, 0.0); fill!(t.fT, 0.0); fill!(t.fB, 0.0)
    actualizar_altura!(t)
    t.version += 1
    verbose && println("· Terreno listo: $(n)×$(n) vértices, $(round(L, digits = 1)) m de lado, $(length(t.cuevas.a)) tramos de cueva.")
    return t
end

"Marca como océano lo que está bajo el nivel del mar y conectado con el borde."
function calcular_oceano!(t::Terreno)
    n = t.n
    fill!(t.oceano, false)
    cola = Tuple{Int,Int}[]
    for i in 1:n, k in (1, n)
        push!(cola, (i, k)); push!(cola, (k, i))
    end
    while !isempty(cola)
        i, k = pop!(cola)
        (i < 1 || k < 1 || i > n || k > n) && continue
        t.oceano[i, k] && continue
        (t.roca[i, k] + t.suelo[i, k]) < t.nivelMar || continue
        t.oceano[i, k] = true
        push!(cola, (i + 1, k)); push!(cola, (i - 1, k)); push!(cola, (i, k + 1)); push!(cola, (i, k - 1))
    end
    # el borde del mapa siempre es mar abierto (el agua de los ríos sale por ahí)
    for i in 1:n
        t.oceano[i, 1] = true; t.oceano[i, n] = true; t.oceano[1, i] = true; t.oceano[n, i] = true
    end
end

"Túneles serpenteantes guiados por ruido 3D, con cavernas y ramificaciones."
function generar_cuevas!(t::Terreno, num::Int, semilla::Int)
    rng = MersenneTwister(semilla + 7)
    P3 = Perlin(semilla + 77)
    n = t.n
    cola = Tuple{V3,Float64,Float64,Float64,Int,Bool}[]   # (pos, yaw, pitch, radio, pasos, entrada)
    intentos = 0
    while length(cola) < num && intentos < num * 50
        intentos += 1
        i = rand(rng, 8:(n - 8)); k = rand(rng, 8:(n - 8))
        t.oceano[i, k] && continue
        alt = t.base[i, k] - t.nivelMar
        alt < 8 && continue
        x = coord_x(t, i); z = coord_z(t, k)
        h = altura_en(t, x, z)
        entrada = rand(rng) < 0.45
        y = entrada ? h + 1.0 : h - (8 + rand(rng) * min(alt * 0.6, 50.0))
        push!(cola, (V3(x, y, z), rand(rng) * 2π, entrada ? -0.45 : 0.0, 2.0 + rand(rng) * 2.0,
                     rand(rng, 50:130), entrada))
    end
    excavar_cola!(t, rng, P3, cola, num * 160)
end

"Excava los túneles de la cola (gusanos de Perlin). Usado por el mapa fijo y el mundo infinito."
function excavar_cola!(t::Terreno, rng, P3::Perlin, cola, maxTramos::Int)
    n = t.n
    tramos = 0
    while !isempty(cola) && tramos < maxTramos
        pos, yaw, pitch, r, pasos, entrada = popfirst!(cola)
        for s in 1:pasos
            nx = noise3(P3, pos.x * 0.03, pos.y * 0.03, pos.z * 0.03)
            ny = noise3(P3, pos.x * 0.03 + 50, pos.y * 0.03, pos.z * 0.03 + 50)
            yaw += nx * 0.5
            objetivo = entrada && s < 8 ? -0.5 : ny * 0.35
            pitch += (objetivo - pitch) * 0.3
            hsup = altura_en(t, pos.x, pos.z)
            # mantenerse bajo tierra (salvo la boca de entrada)
            if !(entrada && s < 8) && pos.y > hsup - (r + 3)
                pitch = min(pitch, -0.3)
            end
            pos.y < hsup - 90 && (pitch = max(pitch, 0.2))
            dir = V3(cos(yaw) * cos(pitch), sin(pitch), sin(yaw) * cos(pitch))
            sig = pos + dir * 3.0
            # dentro del mapa
            if !dentro_ventana(t, sig.x, sig.z; margen = 10.0)
                break
            end
            r = clamp(r + noise3(P3, pos.x * 0.07, 9.0, pos.z * 0.07) * 0.4, 1.4, 5.0)
            agregar_tunel!(t.cuevas, pos, sig, r)
            tramos += 1
            # boca de cueva: el agua de la superficie se cuela
            hs2 = altura_en(t, sig.x, sig.z)
            if abs(sig.y - hs2) < r + 0.5
                ci = indice(t, sig.x); ck = indice_z(t, sig.z)
                rr = max(1, ceil(Int, r / t.dx))
                for a in -rr:rr, b in -rr:rr
                    ii = clamp(ci + a, 1, n); kk = clamp(ck + b, 1, n)
                    t.sumidero[ii, kk] = true
                end
            end
            # caverna
            if rand(rng) < 0.02
                agregar_tunel!(t.cuevas, sig, sig + V3(0.0, 1.5, 0.0), 5.0 + rand(rng) * 4.0)
            end
            # ramificación
            if rand(rng) < 0.03 && length(cola) < 64
                push!(cola, (sig, yaw + (rand(rng) < 0.5 ? 1.0 : -1.0) * (0.6 + rand(rng)), 0.0, r * 0.8,
                             rand(rng, 20:60), false))
            end
            pos = sig
        end
    end
end
