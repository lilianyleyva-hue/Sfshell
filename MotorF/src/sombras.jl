# sombras.jl — Sol y sombras físicas
#
# El sol se mueve de verdad (hora, día del año, latitud). La luz que llega a cada punto depende de:
#   • la pendiente: una ladera mirando al sol recibe más luz que una de espaldas,
#   • las montañas: tapan el sol y proyectan su sombra sobre los valles (largas al amanecer),
#   • las nubes: su sombra cae desplazada según dónde esté el sol y se mueve con el viento,
#   • los objetos: cualquier cuerpo, techo o roca entre un punto y el sol le da sombra.
#
# Y la sombra AFECTA al mundo: el suelo a la sombra está más frío, evapora menos, la nieve y el
# hielo duran más en las laderas de umbría, las plantas crecen menos y lo mojado tarda más en secarse.

"Dirección (unitaria) hacia el sol. x = este, y = arriba, z = sur."
function direccion_sol(hora::Real, diaAnio::Integer, latitud::Real = 40.0)
    φ = deg2rad(latitud)
    δ = deg2rad(23.44) * sin(2π * (284 + diaAnio) / 365)     # declinación solar
    H = deg2rad(15 * (hora - 12))                             # ángulo horario
    este = -cos(δ) * sin(H)
    norte = sin(δ) * cos(φ) - cos(δ) * sin(φ) * cos(H)
    arriba = sin(δ) * sin(φ) + cos(δ) * cos(φ) * cos(H)
    return normalize3(V3(este, arriba, -norte))
end

function actualizar_sol!(amb::Ambiente)
    amb.solDir = direccion_sol(amb.hora, amb.diaAnio + amb.dia - 1, amb.latitud)
    amb.sol = max(0.0, amb.solDir.y)
    return amb
end

"Cobertura de nubes 0..1 en (x, z)."
@inline function cobertura_en(amb::Ambiente, x::Float64, z::Float64)
    t = amb.terreno; f = amb.f
    fi = (x - t.x0) / (t.dx * f) - (f - 1) / (2 * f) + 1
    fk = (z - t.z0) / (t.dx * f) - (f - 1) / (2 * f) + 1
    return clamp(muestra(amb.nube, amb.m, fi, fk) / 0.002, 0.0, 1.0)
end

altura_nubes(amb::Ambiente) = maximum(amb.terreno.altura) + 60.0

"Nubes entre el punto p y el sol (0 despejado … 1 tapado)."
function nube_hacia_sol(amb::Ambiente, p::V3, hN::Float64 = altura_nubes(amb))
    s = amb.solDir
    s.y <= 0.02 && return 1.0
    tt = max(hN - p.y, 0.0) / s.y
    return cobertura_en(amb, p.x + s.x * tt, p.z + s.z * tt)
end

"Sombras que proyectan las montañas (0 al sol … 1 a la sombra), con penumbra suave."
function calcular_sombras_terreno!(amb::Ambiente)
    t = amb.terreno; s = amb.solDir; n = t.n
    amb.solDirSombras = s
    amb.versionSombras = t.version
    if s.y <= 0.0
        fill!(amb.sombraTerreno, 1.0)
        return
    end
    hd = sqrt(s.x^2 + s.z^2)
    if hd < 1e-6
        fill!(amb.sombraTerreno, 0.0)   # sol justo encima: sin sombras de relieve
        return
    end
    dirx = s.x / hd; dirz = s.z / hd
    sube = s.y / hd                     # cuánto sube el rayo por metro horizontal
    hmax = maximum(t.altura)
    paso = t.dx
    L = -t.x0
    Threads.@threads for k in 1:n
        for i in 1:n
            x = coord_x(t, i); z = coord_z(t, k)
            h0 = t.altura[i, k] + 0.3
            margen = Inf                # menor ángulo libre sobre el relieve (tangente)
            d = paso
            while true
                hr = h0 + sube * d
                hr > hmax && break
                px = x + dirx * d; pz = z + dirz * d
                (abs(px) > L || abs(pz) > L) && break
                margen = min(margen, (hr - bilineal(t.altura, t, px, pz)) / d)
                margen < -0.05 && break
                d += paso
            end
            # el disco del sol no es un punto: borde de la sombra suave (penumbra)
            amb.sombraTerreno[i, k] = clamp(0.5 - margen / 0.04, 0.0, 1.0)
        end
    end
end

"Calcula la luz directa del sol en cada celda (pendiente × montañas × nubes)."
function calcular_luz!(amb::Ambiente)
    t = amb.terreno; s = amb.solDir; n = t.n; dx = t.dx
    if s.y <= 0.0
        fill!(amb.luz, 0.0)
        return amb
    end
    # las sombras de montaña solo se recalculan si el sol se movió o el terreno cambió bastante
    if dot3(s, amb.solDirSombras) < cos(0.004) || t.version - amb.versionSombras >= 25
        calcular_sombras_terreno!(amb)
    end
    hN = altura_nubes(amb)
    Threads.@threads for k in 1:n
        for i in 1:n
            ia = max(i - 1, 1); ib = min(i + 1, n); ka = max(k - 1, 1); kb = min(k + 1, n)
            gx = (t.altura[ib, k] - t.altura[ia, k]) / ((ib - ia) * dx)
            gz = (t.altura[i, kb] - t.altura[i, ka]) / ((kb - ka) * dx)
            lam = max(0.0, dot3(normalize3(V3(-gx, 1.0, -gz)), s))
            h = t.altura[i, k]
            tt = (hN - h) / s.y
            nub = cobertura_en(amb, coord_x(t, i) + s.x * tt, coord_z(t, k) + s.z * tt)
            amb.luz[i, k] = lam * (1 - amb.sombraTerreno[i, k]) * (1 - 0.8 * nub)
        end
    end
    return amb
end

"Luz directa del sol en (x, z), 0..1."
luz_en(amb::Ambiente, x::Real, z::Real) = bilineal(amb.luz, amb.terreno, Float64(x), Float64(z))

"¿Le da el sol al punto p? (nada en medio: ni montaña, ni techo, ni otro objeto, ni cueva)"
function al_sol(amb::Ambiente, p::V3, ignore::Union{Nothing,Body} = nothing)
    amb.sol <= 0.01 && return false
    en_cueva(amb.terreno, p) && return false
    return raycast(amb.mundo, p, amb.solDir; maxDistance = 400.0, ignore = ignore) === nothing
end

"""
    sombra_de_cuerpo(amb, b)

Sombras que un cuerpo proyecta sobre el terreno: una por collider, como
(centro, semieje_x, semieje_z, intensidad). Se alargan con el sol bajo y se
desvanecen cuando el objeto está alto. Vacío si es de noche o ya está a la sombra.
"""
function sombra_de_cuerpo(amb::Ambiente, b::Body)
    res = Tuple{V3,Float64,Float64,Float64}[]
    s = amb.solDir
    s.y < 0.05 && return res
    t = amb.terreno
    for c in b.colliders
        c.isTrigger && continue
        bx = c.aabb
        e = (bx.max - bx.min) * 0.5
        p = c.wPos
        q = p
        ok = true
        for _ in 1:3                       # dónde corta el rayo de sol con el suelo
            tt = (p.y - altura_en(t, q.x, q.z)) / s.y
            if tt < -0.2
                ok = false
                break
            end
            q = p - s * max(tt, 0.0)
        end
        ok || continue
        luz_en(amb, q.x, q.z) < 0.05 && continue      # ya está a la sombra de una montaña/nube
        alto = p.y - altura_en(t, q.x, q.z)
        intensidad = clamp(1 - alto / (8 * max(e.x, e.z) + 6), 0.0, 1.0)
        intensidad <= 0 && continue
        ex = e.x + e.y * abs(s.x) / s.y
        ez = e.z + e.y * abs(s.z) / s.y
        push!(res, (q, min(ex, 6 * e.x + 1), min(ez, 6 * e.z + 1), intensidad))
    end
    return res
end

# ───────────────────────── Iluminación realista ─────────────────────────
# Una superficie recibe dos luces: la del CIELO (difusa, azulada, entra aunque estés a la
# sombra salvo en rincones cerrados) y la del SOL (directa, blanca a mediodía y anaranjada al
# amanecer/atardecer). Una sombra es simplemente "solo luz del cielo": por eso es azulada y
# nunca negra, y su oscuridad depende de cuánto sol hay (con nubes casi no se ven sombras).

@inline luminancia(c) = 0.3 * c[1] + 0.59 * c[2] + 0.11 * c[3]

"Colores (r, g, b) de la luz del cielo y del sol ahora mismo."
function iluminacion(amb::Ambiente)
    d = clamp(amb.sol * 4, 0.0, 1.0)
    nb = sum(nubes_cobertura(amb)) / amb.m^2
    intCielo = (0.10 + 0.42 * d) * (1 + 0.5 * nb)          # nublado: más difusa
    noche = (0.30, 0.35, 0.55); dia = (0.60, 0.70, 0.95)
    nublado = (0.75, 0.77, 0.80)
    cc = ntuple(j -> lerp(lerp(noche[j], dia[j], d), nublado[j], nb * d) * intCielo, 3)
    calido = clamp(1 - amb.sol / 0.35, 0.0, 1.0)            # sol bajo = luz anaranjada
    fuerza = 1.1 * clamp(amb.sol * 6, 0.0, 1.0)             # se apaga al ponerse
    cs = (1.0 * fuerza, (0.97 - 0.37 * calido) * fuerza, (0.92 - 0.6 * calido) * fuerza)
    return cc, cs
end

"""
    oclusion_ambiental(t; radio = 40.0)

Cuánto cielo ve cada punto (1 = todo, en una cumbre; menos en valles, cañones y grietas).
Los rincones reciben menos luz del cielo y se ven más oscuros, como en la realidad.
"""
function oclusion_ambiental(t::Terreno; radio::Float64 = 40.0)
    n = t.n
    ao = ones(n, n)
    dirs = [(cos(a), sin(a)) for a in (0:7) .* (π / 4)]
    L = -t.x0
    Threads.@threads for k in 1:n
        for i in 1:n
            h0 = t.altura[i, k]; x = coord_x(t, i); z = coord_z(t, k)
            vis = 0.0
            for (ddx, ddz) in dirs
                mx = 0.0
                d = t.dx
                while d <= radio
                    px = x + ddx * d; pz = z + ddz * d
                    (abs(px) > L || abs(pz) > L) && break
                    mx = max(mx, (bilineal(t.altura, t, px, pz) - h0) / d)
                    d += t.dx
                end
                vis += 1 - sin(atan(mx))
            end
            ao[i, k] = vis / 8
        end
    end
    return ao
end

"Color final de un punto del terreno: albedo × (cielo × oclusión + sol × luz directa)."
function color_iluminado(albedo, luz::Float64, ao::Float64, cc, cs)
    return ntuple(j -> min(albedo[j] * (cc[j] * ao + cs[j] * luz), 1.0), 3)
end

# ───────────────────────── Sombra geométrica de un cuerpo ─────────────────────────

"Puntos de la silueta de un cuerpo vista desde el sol (cajas: vértices; esferas/cápsulas: su contorno)."
function puntos_silueta(amb::Ambiente, b::Body)
    s = amb.solDir
    u, v = basis(s)
    pts = V3[]
    circulo(c, r) = for j in 0:15
        a = 2π * j / 16
        push!(pts, c + (u * cos(a) + v * sin(a)) * r)
    end
    for c in b.colliders
        c.isTrigger && continue
        k = c.shape.kind
        if k == BOX
            append!(pts, collect(box_vertices(c)))
        elseif k == SPHERE
            circulo(c.wPos, c.shape.radius)
        elseif k == CAPSULE
            a0, a1 = capsule_segment(c)
            circulo(a0, c.shape.radius); circulo(a1, c.shape.radius)
        end
    end
    return pts
end

"Contorno de las ruedas de un vehículo (para que también den sombra)."
function puntos_ruedas(v::Vehicle)
    pts = V3[]
    for i in eachindex(v.wheels)
        w = v.wheels[i]
        pos, q = wheel_transform(v, i)
        R = rotmat(q)
        eje = R.c1 * (w.width / 2)
        for j in 0:11
            a = 2π * j / 12
            p = pos + (R.c2 * cos(a) + R.c3 * sin(a)) * w.radius
            push!(pts, p + eje); push!(pts, p - eje)
        end
    end
    return pts
end

@inline cruz2(a1, a2, b1, b2) = a1 * b2 - a2 * b1

"Envolvente convexa 2D (cadena monótona de Andrew)."
function casco_convexo(p::Vector{NTuple{2,Float64}})
    pts = sort(unique(p))
    length(pts) < 3 && return pts
    h = NTuple{2,Float64}[]
    for pass in 1:2
        inicio = length(h)
        for q in (pass == 1 ? pts : reverse(pts))
            while length(h) >= inicio + 2
                a = h[end - 1]; b = h[end]
                cruz2(b[1] - a[1], b[2] - a[2], q[1] - a[1], q[2] - a[2]) <= 0 || break
                pop!(h)
            end
            push!(h, q)
        end
        pop!(h)
    end
    return h
end

"Distancia desde (cx, cz) en la dirección (dx, dz) hasta el borde del polígono convexo."
function rayo_poligono(h, cx, cz, dx, dz)
    best = 0.0
    m = length(h)
    for i in 1:m
        p1 = h[i]; p2 = h[i % m + 1]
        ex = p2[1] - p1[1]; ez = p2[2] - p1[2]
        den = cruz2(dx, dz, ex, ez)
        abs(den) < 1e-12 && continue
        wx = p1[1] - cx; wz = p1[2] - cz
        t = cruz2(wx, wz, ex, ez) / den
        s = cruz2(wx, wz, dx, dz) / den
        (t >= 0 && -1e-9 <= s <= 1 + 1e-9) && (best = max(best, t))
    end
    return best
end

"""
    sombra_poligono(amb, puntos; K = 48)

Sombra real de un objeto: cada punto de su silueta se proyecta siguiendo el rayo de sol hasta
el terreno (se adapta a cuestas y bultos). Devuelve `(centro, umbra, penumbra, opacidad)`:
`umbra` es el contorno de la sombra oscura y `penumbra` el borde difuminado, que se ensancha
cuanto más lejos está el objeto del suelo (el sol no es un punto: mide 0.53°). Un objeto alto
da una sombra borrosa y tenue; uno apoyado, una sombra nítida. `nothing` si no hay sombra.
"""
function sombra_poligono(amb::Ambiente, pts::Vector{V3}; K::Int = 48)
    s = amb.solDir
    (s.y < 0.03 || isempty(pts)) && return nothing
    t = amb.terreno
    proj = NTuple{2,Float64}[]
    dsum = 0.0
    for P in pts
        q = P; ok = true
        for _ in 1:3
            tt = (P.y - altura_en(t, q.x, q.z)) / s.y
            if tt < -0.3
                ok = false
                break
            end
            q = P - s * max(tt, 0.0)
        end
        ok || continue
        push!(proj, (q.x, q.z))
        dsum += len(P - q)
    end
    length(proj) < 3 && return nothing
    h = casco_convexo(proj)
    length(h) < 3 && return nothing
    cx = sum(p[1] for p in h) / length(h); cz = sum(p[2] for p in h) / length(h)
    r = [rayo_poligono(h, cx, cz, cos(2π * (j - 1) / K), sin(2π * (j - 1) / K)) for j in 1:K]
    rmed = sum(r) / K
    rmed < 1e-3 && return nothing
    dist = dsum / length(proj)
    w = 0.0093 * dist + 0.03                  # ancho de la penumbra
    nitidez = clamp(2 * rmed / (w + 1e-6), 0.0, 1.0)   # muy alto → sombra borrosa y tenue
    cc, cs = iluminacion(amb)
    S = luminancia(cs) * luz_en(amb, cx, cz)  # ¿llega sol aquí? (si ya hay sombra de montaña/nube, no)
    C = luminancia(cc) * 0.9
    opacidad = (S / (S + C + 1e-9)) * nitidez
    opacidad < 0.01 && return nothing
    y(x, z) = altura_en(t, x, z) + 0.03
    umbra = V3[]; pen = V3[]
    for j in 1:K
        a = 2π * (j - 1) / K
        ri = max(r[j] - w / 2, 0.0); ro = r[j] + w / 2
        xi = cx + cos(a) * ri; zi = cz + sin(a) * ri
        xo = cx + cos(a) * ro; zo = cz + sin(a) * ro
        push!(umbra, V3(xi, y(xi, zi), zi)); push!(pen, V3(xo, y(xo, zo), zo))
    end
    return (V3(cx, y(cx, cz), cz), umbra, pen, opacidad)
end
