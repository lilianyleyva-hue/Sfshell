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
