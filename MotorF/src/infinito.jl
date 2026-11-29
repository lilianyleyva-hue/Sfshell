# infinito.jl — Mundo infinito por "ventana deslizante" (técnica de streaming de juegos AAA)
#
# El mundo entero sale de funciones de ruido deterministas (misma semilla = mismo mundo), así
# que no hace falta guardarlo: se genera solo donde estás. Se simula con todo detalle (agua,
# clima, química, física) una VENTANA alrededor del foco (la manada); cuando el foco se aleja,
# la ventana se desplaza: lo que sale se guarda solo si cambió (memoria de deltas) y lo que entra
# se genera al momento (en paralelo). Los cuerpos que quedan fuera se "congelan" y vuelven
# exactamente como estaban cuando la ventana los alcanza otra vez.
#
#   AAA: world streaming + simulación por niveles de detalle (LOD) + deltas persistentes +
#        origen flotante para el dibujo (Godot usa float32).

struct GenMundo
    semilla::Int
    nivelMar::Float64
    alturaMontanas::Float64
    P1::Perlin; P2::Perlin; P3::Perlin; P4::Perlin; P5::Perlin; P6::Perlin
end
GenMundo(semilla::Int, nivelMar::Float64, alturaMontanas::Float64) =
    GenMundo(semilla, nivelMar, alturaMontanas, Perlin(semilla), Perlin(semilla + 1), Perlin(semilla + 2),
             Perlin(semilla + 3), Perlin(semilla + 4), Perlin(semilla + 77))

"fBm con 'erosión' (la pendiente acumulada amortigua los detalles: valles suaves, crestas nítidas)."
function fbm_erosionado(P::Perlin, x::Float64, z::Float64, oct::Int)
    s = 0.0; a = 0.5; f = 1.0; gx = 0.0; gz = 0.0; norm = 0.0
    e = 1e-3
    for _ in 1:oct
        n0 = noise2(P, x * f, z * f)
        gx += (noise2(P, x * f + e, z * f) - n0) / e
        gz += (noise2(P, x * f, z * f + e) - n0) / e
        s += a * n0 / (1 + gx * gx + gz * gz)
        norm += a
        a *= 0.5; f *= 2.0
    end
    return s / norm
end

"Altura del suelo (roca + tierra) en cualquier punto del mundo infinito."
function relieve_global(g::GenMundo, x::Float64, z::Float64)
    wx = fbm2(g.P2, x / 900 + 5.2, z / 900 + 1.3, 3)
    wz = fbm2(g.P2, x / 900 + 9.1, z / 900 + 2.8, 3)
    xx = x + 250 * wx; zz = z + 250 * wz
    cont = fbm2(g.P1, xx / 5000, zz / 5000, 4)                    # continentes y océanos
    tierra = smoothstep(-0.12, 0.08, cont)
    mascara = smoothstep(-0.05, 0.4, fbm2(g.P1, xx / 1800 + 20, zz / 1800 + 20, 3) + 0.1)
    cresta = ridged2(g.P3, xx / 650, zz / 650, 6)                 # cordilleras
    colinas = fbm_erosionado(g.P4, xx / 280, zz / 280, 6)
    rio = abs(fbm2(g.P5, xx / 1100, zz / 1100, 3))                 # red de cauces
    cauce = 1 - smoothstep(0.0, 0.05, rio)
    h = cont * 90 + tierra * (10 + mascara * cresta^1.7 * g.alturaMontanas + colinas * 16) - cauce * tierra * 8
    return h + g.nivelMar
end

"Busca un punto de tierra firme cerca de (x, z) para empezar."
function buscar_tierra(g::GenMundo; x::Float64 = 0.0, z::Float64 = 0.0)
    for r in 0:200:20000
        for a in 0:(π / 8):(2π)
            px = x + r * cos(a); pz = z + r * sin(a)
            h = relieve_global(g, px, pz)
            (g.nivelMar + 8 < h < g.nivelMar + 60) && return (px, pz)
            r == 0 && break
        end
    end
    return (x, z)
end

mutable struct MundoInfinito
    terreno::Terreno
    gen::GenMundo
    amb::Any
    bosque::Any
    fluido::Any
    memoria::Dict{Tuple{Int,Int},NTuple{8,Float32}}   # celdas que cambiaron y salieron de la ventana
    paso::Int                                          # celdas por desplazamiento (múltiplo de 4)
    guardados::Vector{Body}                            # cuerpos congelados fuera de la ventana
    foco::V3
end

@inline celda_global(t::Terreno, i::Int, k::Int) = (round(Int, coord_x(t, i) / t.dx), round(Int, coord_z(t, k) / t.dx))

"Genera (o recupera de la memoria) una celda."
function llenar_celda!(t::Terreno, g::GenMundo, mem, i::Int, k::Int)
    x = coord_x(t, i); z = coord_z(t, k); d = t.dx
    h = relieve_global(g, x, z)
    gx = (relieve_global(g, x + d, z) - relieve_global(g, x - d, z)) / (2 * d)
    gz = (relieve_global(g, x, z + d) - relieve_global(g, x, z - d)) / (2 * d)
    pend = sqrt(gx * gx + gz * gz)
    alt = h - g.nivelMar
    s = clamp(2.5 - pend * 3.5, 0.05, 3.0) * (0.8 + 0.4 * (fbm2(g.P5, x / 120, z / 120, 3) + 0.5))
    s = alt < 0 ? 1.0 : max(s, 0.03)
    t.roca[i, k] = h - s; t.suelo[i, k] = s
    t.nieve[i, k] = alt > g.alturaMontanas * 0.7 ? 0.05 + (alt - g.alturaMontanas * 0.7) * 0.01 : 0.0
    t.hielo[i, k] = 0.0; t.agua[i, k] = 0.0; t.sedimento[i, k] = 0.0
    t.humedad[i, k] = clamp(0.35 + 0.25 * fbm2(g.P4, x / 400 + 7, z / 400 + 3, 3), 0.05, 0.95)
    ok = alt > 1.5 && pend < 0.9 && alt < g.alturaMontanas * 0.6 && s > 0.2
    t.vegetacion[i, k] = ok ? clamp(0.55 + 0.5 * fbm2(g.P5, x / 200, z / 200, 3), 0.0, 1.0) : 0.0
    t.temperatura[i, k] = 15.0 - 0.0065 * max(alt, 0.0)
    t.fL[i, k] = 0.0; t.fR[i, k] = 0.0; t.fT[i, k] = 0.0; t.fB[i, k] = 0.0
    t.vx[i, k] = 0.0; t.vz[i, k] = 0.0
    t.fuego[i, k] = 0.0; t.ceniza[i, k] = 0.0; t.dosel[i, k] = 0.0; t.doselSombra[i, k] = 0.0
    m = get(mem, celda_global(t, i, k), nothing)
    if m !== nothing
        t.roca[i, k] = m[1]; t.suelo[i, k] = m[2]; t.nieve[i, k] = m[3]; t.hielo[i, k] = m[4]
        t.agua[i, k] = m[5]; t.humedad[i, k] = m[6]; t.vegetacion[i, k] = m[7]; t.ceniza[i, k] = m[8]
    end
end

function guardar_celda!(mi::MundoInfinito, i::Int, k::Int)
    t = mi.terreno
    mi.memoria[celda_global(t, i, k)] = (Float32(t.roca[i, k]), Float32(t.suelo[i, k]), Float32(t.nieve[i, k]),
                                         Float32(t.hielo[i, k]), Float32(t.agua[i, k]), Float32(t.humedad[i, k]),
                                         Float32(t.vegetacion[i, k]), Float32(t.ceniza[i, k]))
end

"""
    crear_mundo_infinito(; n=256, dx=2.0, semilla=1, nivelMar=0.0, alturaMontanas=220.0, centro=nothing)

Ventana de n×n celdas (n·dx metros de lado) sobre un mundo sin fin. Si no das `centro`, busca
tierra firme cerca del origen.
"""
function crear_mundo_infinito(; n::Integer = 256, dx::Real = 2.0, semilla::Integer = 1, nivelMar::Real = 0.0,
                              alturaMontanas::Real = 220.0, centro = nothing, pasosAsentar::Integer = 60,
                              verbose::Bool = true)
    n = Int(n); dx = Float64(dx)
    g = GenMundo(Int(semilla), Float64(nivelMar), Float64(alturaMontanas))
    cx, cz = centro === nothing ? buscar_tierra(g) : (Float64(centro[1]), Float64(centro[2]))
    t = Terreno(n, dx, Float64(nivelMar), Int(semilla))
    t.gen = g
    t.x0 = (round(Int, cx / dx) - n ÷ 2) * dx
    t.z0 = (round(Int, cz / dx) - n ÷ 2) * dx
    mi = MundoInfinito(t, g, nothing, nothing, nothing, Dict{Tuple{Int,Int},NTuple{8,Float32}}(), 8, Body[],
                       V3(cx, 0.0, cz))
    verbose && println("· Generando la ventana del mundo infinito ($(n)×$(n) celdas, $(round(Int, (n - 1) * dx)) m)...")
    mem = mi.memoria
    Threads.@threads for k in 1:n
        for i in 1:n
            llenar_celda!(t, g, mem, i, k)
        end
    end
    actualizar_base!(t)
    calcular_oceano!(t)
    for k in 1:n, i in 1:n
        t.oceano[i, k] && (t.agua[i, k] = max(nivelMar - t.base[i, k], 0.0))
    end
    verbose && println("· El agua busca su camino (ríos y lagos)...")
    for s in 1:pasosAsentar
        for k in 1:n, i in 1:n
            t.oceano[i, k] || (t.agua[i, k] += 0.003)
        end
        paso_agua!(t, 1.0; erosion = 1.0, maxSub = 4)
        for k in 1:n, i in 1:n
            (t.oceano[i, k] || t.agua[i, k] > 0.3) || (t.agua[i, k] *= 0.97)
        end
    end
    reconstruir_cuevas!(mi)
    actualizar_altura!(t)
    t.version += 1
    return mi
end

"Cuevas de las regiones (128 m) que toca la ventana. Deterministas: siempre las mismas."
function reconstruir_cuevas!(mi::MundoInfinito)
    t = mi.terreno; g = mi.gen
    t.cuevas = Cuevas()
    fill!(t.sumidero, false)
    R = 128.0
    L = (t.n - 1) * t.dx
    for rx in floor(Int, t.x0 / R):floor(Int, (t.x0 + L) / R), rz in floor(Int, t.z0 / R):floor(Int, (t.z0 + L) / R)
        rng = MersenneTwister(hash((g.semilla, rx, rz, 0xC0E7A)))
        u = rand(rng)
        num = u < 0.15 ? 2 : (u < 0.55 ? 1 : 0)
        cola = Tuple{V3,Float64,Float64,Float64,Int,Bool}[]
        for _ in 1:num
            x = (rx + rand(rng)) * R; z = (rz + rand(rng)) * R
            entrada = rand(rng) < 0.5
            yaw = rand(rng) * 2π; r = 2.0 + rand(rng) * 2.0; pasos = rand(rng, 50:130); prof = rand(rng)
            dentro_ventana(t, x, z; margen = 12.0) || continue
            h = altura_en(t, x, z)
            alt = h - g.nivelMar
            alt < 8 && continue
            y = entrada ? h + 1.0 : h - (8 + prof * min(alt * 0.6, 50.0))
            push!(cola, (V3(x, y, z), yaw, entrada ? -0.45 : 0.0, r, pasos, entrada))
        end
        isempty(cola) || excavar_cola!(t, rng, g.P6, cola, 400)
    end
end

function mover!(M::AbstractMatrix, di::Int, dk::Int, tmp::AbstractMatrix, relleno)
    n1, n2 = size(M)
    for k in 1:n2, i in 1:n1
        si = i + di; sk = k + dk
        tmp[i, k] = (1 <= si <= n1 && 1 <= sk <= n2) ? M[si, sk] : relleno
    end
    copyto!(M, tmp)
end

"Desplaza la ventana di, dk celdas (múltiplos de 4)."
function desplazar!(mi::MundoInfinito, di::Int, dk::Int)
    t = mi.terreno; n = t.n
    # 1. lo que sale se recuerda
    for k in 1:n, i in 1:n
        (1 <= i - di <= n && 1 <= k - dk <= n) && continue
        guardar_celda!(mi, i, k)
    end
    # 2. mover todas las capas
    for M in (t.roca, t.suelo, t.nieve, t.hielo, t.agua, t.sedimento, t.humedad, t.vegetacion, t.temperatura,
              t.fL, t.fR, t.fT, t.fB, t.vx, t.vz, t.base, t.altura, t.dosel, t.doselSombra, t.fuego, t.ceniza)
        mover!(M, di, dk, t.tmp1, 0.0)
    end
    t.x0 += di * t.dx; t.z0 += dk * t.dx
    # 3. generar lo nuevo (en paralelo)
    nuevas = Tuple{Int,Int}[]
    for k in 1:n, i in 1:n
        (1 <= i + di <= n && 1 <= k + dk <= n) || push!(nuevas, (i, k))
    end
    g = mi.gen; mem = mi.memoria
    Threads.@threads for j in eachindex(nuevas)
        i, k = nuevas[j]
        llenar_celda!(t, g, mem, i, k)
    end
    actualizar_base!(t)
    calcular_oceano!(t)
    for k in 1:n, i in 1:n
        t.oceano[i, k] && (t.agua[i, k] = max(t.nivelMar - t.base[i, k], 0.0))
    end
    reconstruir_cuevas!(mi)
    # huellas lejanas fuera
    for key in collect(keys(t.huellas.tiles))
        cx = (key[1] + 0.5) * HT * HDX; cz = (key[2] + 0.5) * HT * HDX
        dentro_ventana(t, cx, cz) || delete!(t.huellas.tiles, key)
    end
    actualizar_altura!(t)
    t.version += 5
    # 4. la atmósfera se desplaza con la ventana
    amb = mi.amb
    if amb !== nothing
        f = amb.f
        tmp = zeros(amb.m, amb.m)
        Di = di ÷ f; Dk = dk ÷ f
        mover!(amb.vapor, Di, Dk, tmp, amb.humedadMar * 0.7)
        for M in (amb.nube, amb.precip, amb.evap)
            mover!(M, Di, Dk, tmp, 0.0)
        end
        for M in (amb.luz, amb.sombraTerreno)
            mover!(M, di, dk, t.tmp1, 0.0)
        end
        calcular_alt_gruesa!(amb)
        amb.solDirSombras = amb.solDir
        amb.versionSombras = t.version
        amb.filaSombras = 0
        calcular_sombras_terreno!(amb)
        calcular_luz!(amb)
    end
    # 5. bosque y cuerpos
    mi.bosque === nothing || actualizar_regiones!(mi.bosque)
    gestionar_cuerpos_lejanos!(mi)
    return mi
end

"Congela los cuerpos que quedan fuera de la ventana y despierta los que vuelven a entrar."
function gestionar_cuerpos_lejanos!(mi::MundoInfinito)
    mi.amb === nothing && return
    w = mi.amb.mundo; t = mi.terreno
    for b in copy(w.bodies)
        (b.kind == DYNAMIC && b.tipo != "arbol") || continue
        if !dentro_ventana(t, b.position.x, b.position.z; margen = 12.0)
            remove!(w, b)
            b.velocity = CERO; b.angularVelocity = CERO
            push!(mi.guardados, b)
        end
    end
    vuelven = filter(b -> dentro_ventana(t, b.position.x, b.position.z; margen = 20.0), mi.guardados)
    for b in vuelven
        add!(w, b)
        wake!(b)
    end
    filter!(b -> !(b in vuelven), mi.guardados)
end

"""
    seguir!(mi, p)

Llama esto cada cuadro con el centro de atención (la manada, la cámara...). Cuando te alejas del
centro de la ventana, el mundo se genera hacia donde vas.
"""
function seguir!(mi::MundoInfinito, p::V3)
    mi.foco = p
    t = mi.terreno
    mi.bosque === nothing || (mi.bosque.foco = p)
    L = (t.n - 1) * t.dx
    cx = t.x0 + L / 2; cz = t.z0 + L / 2
    umbral = L / 8
    ddx = p.x - cx; ddz = p.z - cz
    if abs(ddx) > umbral || abs(ddz) > umbral
        di = round(Int, ddx / t.dx / mi.paso) * mi.paso
        dk = round(Int, ddz / t.dx / mi.paso) * mi.paso
        (di != 0 || dk != 0) && desplazar!(mi, di, dk)
    end
    return mi
end

"Origen para el dibujo (Godot usa float32: se resta a todo para que no tiemble lejos del 0)."
origen_render(mi::MundoInfinito) = V3(round(mi.foco.x / 512) * 512, 0.0, round(mi.foco.z / 512) * 512)
