# fluidos.jl — Agua como líquido de verdad cerca de la cámara (Position Based Fluids)
#
# Técnica AAA híbrida: los ríos, lagos y el mar son una superficie de agua someras (hidrologia.jl),
# barata y enorme; y donde el agua SALPICA, CAE o SE DERRAMA se usan partículas de fluido
# (PBF, Macklin y Müller 2013): incompresibles, con viscosidad, que chocan con el terreno y los
# objetos, los mojan y los empujan (acoplamiento en los dos sentidos).
# Cuando una partícula se calma o cae al río, se convierte otra vez en agua de la superficie:
# el agua total se conserva entre los dos sistemas.

mutable struct Fluido
    pos::Vector{V3}
    vel::Vector{V3}
    pred::Vector{V3}
    lam::Vector{Float64}
    quieto::Vector{Float64}
    radio::Float64           # radio de partícula (m)
    h::Float64               # radio del núcleo SPH
    rho0::Float64
    masa::Float64            # kg por partícula
    iteraciones::Int
    viscosidad::Float64
    maxParticulas::Int
    celdas::Dict{NTuple{3,Int},Vector{Int}}
    acumulado::Float64
    dtPaso::Float64
    mundo::World
    amb::Any
    dentroAgua::Dict{Int,Bool}
end

"""
    Fluido(amb; radio=0.05, maxParticulas=6000)

Crea el sistema de partículas de agua y lo conecta al mundo (salpicaduras automáticas).
"""
function Fluido(amb::Ambiente; radio::Real = 0.05, maxParticulas::Integer = 6000)
    r = Float64(radio)
    f = Fluido(V3[], V3[], V3[], Float64[], Float64[], r, 4r, 1000.0, 1000.0 * (2r)^3, 3, 0.02,
               Int(maxParticulas), Dict{NTuple{3,Int},Vector{Int}}(), 0.0, 1 / 60, amb.mundo, amb, Dict{Int,Bool}())
    amb.fluido = f
    add!(amb.mundo, f)
    return f
end

num_particulas(f::Fluido) = length(f.pos)

"Echa agua: n partículas en p con velocidad v (y un poco de dispersión)."
function emitir!(f::Fluido, p::V3, v::V3, n::Integer; dispersion::Real = 0.3)
    for _ in 1:n
        length(f.pos) >= f.maxParticulas && return
        j = V3(randn(), randn(), randn())
        push!(f.pos, p + j * (f.radio * 1.5))
        push!(f.vel, v + j * dispersion)
        push!(f.pred, p); push!(f.lam, 0.0); push!(f.quieto, 0.0)
    end
end

"Chorro continuo de agua (caudal en litros/s) durante un paso dt."
verter!(f::Fluido, p::V3, v::V3, caudal::Real, dt::Real) =
    emitir!(f, p, v, round(Int, caudal / 1000 * dt / (f.masa / f.rho0) + rand()); dispersion = 0.05)

@inline function poly6(r2::Float64, h::Float64)
    r2 >= h * h && return 0.0
    d = h * h - r2
    return 315 / (64π * h^9) * d * d * d
end

@inline function spiky_grad(r::V3, h::Float64)
    l = len(r)
    (l >= h || l < 1e-9) && return CERO
    return r * (-45 / (π * h^6) * (h - l)^2 / l)
end

function quitar_particula!(f::Fluido, i::Int)
    last = length(f.pos)
    if i != last
        f.pos[i] = f.pos[last]; f.vel[i] = f.vel[last]; f.pred[i] = f.pred[last]
        f.lam[i] = f.lam[last]; f.quieto[i] = f.quieto[last]
    end
    pop!(f.pos); pop!(f.vel); pop!(f.pred); pop!(f.lam); pop!(f.quieto)
end

"Devuelve el agua de una partícula a la superficie del terreno (charco, río)."
function absorber!(f::Fluido, i::Int)
    t = f.amb.terreno
    p = f.pos[i]
    if dentro_ventana(t, p.x, p.z)
        ci = indice(t, p.x); ck = indice_z(t, p.z)
        t.agua[ci, ck] += (f.masa / f.rho0) / t.dx^2
    end
    quitar_particula!(f, i)
end

@inline celda_f(f::Fluido, p::V3) = (floor(Int, p.x / f.h), floor(Int, p.y / f.h), floor(Int, p.z / f.h))

"Punto más cercano de la superficie de un collider y la normal hacia fuera (o nothing si lejos)."
function empujar_fuera(c::Collider, p::V3, r::Float64)
    s = c.shape
    if s.kind == SPHERE
        d = p - c.wPos; l = len(d)
        l < s.radius + r || return nothing
        n = l > 1e-9 ? d / l : ARRIBA
        return (c.wPos + n * (s.radius + r), n)
    elseif s.kind == CAPSULE
        a0, a1 = capsule_segment(c)
        q = closest_on_segment(p, a0, a1)
        d = p - q; l = len(d)
        l < s.radius + r || return nothing
        n = l > 1e-9 ? d / l : ARRIBA
        return (q + n * (s.radius + r), n)
    elseif s.kind == BOX
        R = c.wRot; h = s.half
        l = transpose3(R) * (p - c.wPos)
        q = V3(clamp(l.x, -h.x, h.x), clamp(l.y, -h.y, h.y), clamp(l.z, -h.z, h.z))
        d = l - q; dl = len(d)
        if dl > 1e-9
            dl < r || return nothing
            n = R * (d / dl)
            return (c.wPos + R * q + n * r, n)
        end
        dx = h.x - abs(l.x); dy = h.y - abs(l.y); dz = h.z - abs(l.z)
        if dx <= dy && dx <= dz
            nl = V3(l.x >= 0 ? 1.0 : -1.0, 0.0, 0.0); q = V3(nl.x * h.x, l.y, l.z)
        elseif dy <= dz
            nl = V3(0.0, l.y >= 0 ? 1.0 : -1.0, 0.0); q = V3(l.x, nl.y * h.y, l.z)
        else
            nl = V3(0.0, 0.0, l.z >= 0 ? 1.0 : -1.0); q = V3(l.x, l.y, nl.z * h.z)
        end
        n = R * nl
        return (c.wPos + R * q + n * r, n)
    elseif s.kind == PLANE
        n = c.wRot.c2
        d = dot3(p - c.wPos, n)
        d < r || return nothing
        return (p + n * (r - d), n)
    end
    return nothing
end

function paso_fluido!(f::Fluido, dt::Float64)
    w = f.mundo; amb = f.amb; t = amb.terreno
    N = length(f.pos)
    N == 0 && return
    g = w.gravity
    h = f.h; m = f.masa; rho0 = f.rho0
    # 1. predecir
    for i in 1:N
        f.vel[i] += g * dt
        f.pred[i] = f.pos[i] + f.vel[i] * dt
    end
    # 2. vecinos (rejilla hash)
    empty!(f.celdas)
    lo = V3(Inf); hi = V3(-Inf)
    for i in 1:N
        push!(get!(Vector{Int}, f.celdas, celda_f(f, f.pred[i])), i)
        lo = vmin(lo, f.pred[i]); hi = vmax(hi, f.pred[i])
    end
    vecinos = Vector{Vector{Int}}(undef, N)
    for i in 1:N
        ci = celda_f(f, f.pred[i])
        lst = Int[]
        for a in -1:1, b in -1:1, c in -1:1
            cel = get(f.celdas, (ci[1] + a, ci[2] + b, ci[3] + c), nothing)
            cel === nothing && continue
            for j in cel
                len2(f.pred[j] - f.pred[i]) < h * h && push!(lst, j)
            end
        end
        vecinos[i] = lst
    end
    # colliders cerca del fluido
    caja = AABB(lo - V3(h + 1), hi + V3(h + 1))
    cols = Collider{Body}[]
    for c in w.sapList
        overlaps(c.aabb, caja) && push!(cols, c)
    end
    for_each_static(c -> push!(cols, c), w, caja)
    # 3. restricción de densidad (incompresible)
    eps = 100.0
    Wq = poly6((0.2h)^2, h)
    for _ in 1:f.iteraciones
        for i in 1:N
            pi_ = f.pred[i]
            rho = 0.0; sg = 0.0; gi = CERO
            for j in vecinos[i]
                rij = pi_ - f.pred[j]
                rho += m * poly6(len2(rij), h)
                if j != i
                    gj = spiky_grad(rij, h) * (m / rho0)
                    sg += len2(gj); gi += gj
                end
            end
            C = max(rho / rho0 - 1, 0.0)        # superficie libre: solo empuja, no pega
            f.lam[i] = -C / (sg + len2(gi) + eps)
        end
        for i in 1:N
            pi_ = f.pred[i]
            dp = CERO
            for j in vecinos[i]
                j == i && continue
                rij = pi_ - f.pred[j]
                scorr = -0.001 * (poly6(len2(rij), h) / Wq)^4   # evita grumos (tensión artificial)
                dp += spiky_grad(rij, h) * (f.lam[i] + f.lam[j] + scorr)
            end
            f.pred[i] = pi_ + dp * (m / rho0)
        end
        # colisiones: terreno (SDF, sirve en cuevas) y objetos (empujan y son empujados)
        for i in 1:N
            p = f.pred[i]
            if t !== nothing && dentro_ventana(t, p.x, p.z)
                d = terrain_sdf(t, p)
                if d < f.radio
                    nrm = terrain_normal(t, p)
                    f.pred[i] = p + nrm * (f.radio - d)
                    p = f.pred[i]
                end
            end
            for c in cols
                c.isTrigger && continue
                r = empujar_fuera(c, p, f.radio)
                r === nothing && continue
                nuevo, nrm = r
                b = c.body
                if b.kind == DYNAMIC
                    # el agua empuja al objeto (impulso) y lo moja
                    dv = (nuevo - p) / dt
                    apply_impulse!(b, -dv * (m * 0.5), p)
                    b.wetness = min(1.0, b.wetness + 0.01)
                end
                f.pred[i] = nuevo
                p = nuevo
            end
        end
    end
    # 4. velocidad, viscosidad (XSPH) y actualizar
    for i in 1:N
        f.vel[i] = (f.pred[i] - f.pos[i]) / dt
    end
    for i in 1:N
        acc = CERO
        for j in vecinos[i]
            j == i && continue
            acc += (f.vel[j] - f.vel[i]) * poly6(len2(f.pred[i] - f.pred[j]), h) * (m / rho0)
        end
        f.vel[i] += acc * f.viscosidad
        f.pos[i] = f.pred[i]
    end
    # 5. volver a la superficie de agua (charco, río, lago) o salir de la ventana
    i = 1
    while i <= length(f.pos)
        p = f.pos[i]; v = f.vel[i]
        if t !== nothing && !dentro_ventana(t, p.x, p.z)
            quitar_particula!(f, i); continue
        end
        wl, _ = water_at(w, p)
        if wl > p.y && v.y < 0.5
            absorber!(f, i); continue
        end
        if len2(v) < 0.15^2
            f.quieto[i] += dt
            if f.quieto[i] > 1.5
                absorber!(f, i); continue
            end
        else
            f.quieto[i] = 0.0
        end
        p.y < w.killY && (quitar_particula!(f, i); continue)
        i += 1
    end
end

"Salpicaduras: un objeto que entra rápido en el agua levanta agua."
function salpicaduras!(f::Fluido)
    w = f.mundo
    for b in w.bodies
        b.kind == DYNAMIC || continue
        wl, _ = water_at(w, b.position)
        dentro = wl > b.position.y
        antes = get(f.dentroAgua, b.id, dentro)
        f.dentroAgua[b.id] = dentro
        if dentro && !antes && b.velocity.y < -2
            v = abs(b.velocity.y)
            nump = clamp(round(Int, b.mass * v * 0.3), 10, 400)
            p0 = V3(b.position.x, wl + 0.05, b.position.z)
            for _ in 1:nump
                a = rand() * 2π; s = 0.3 + rand()
                emitir!(f, p0 + V3(cos(a), 0.0, sin(a)) * (0.2 + 0.3 * rand()),
                        V3(cos(a) * s * v * 0.3, v * (0.3 + 0.4 * rand()), sin(a) * s * v * 0.3), 1; dispersion = 0.1)
            end
            push!(f.amb.eventos, (:salpica, p0))
        end
    end
end

function physics_update!(f::Fluido, dt::Float64, world::World)
    f.acumulado += dt
    f.acumulado < f.dtPaso && return
    paso = f.acumulado
    f.acumulado = 0.0
    salpicaduras!(f)
    paso_fluido!(f, min(paso, 1 / 30))
end
