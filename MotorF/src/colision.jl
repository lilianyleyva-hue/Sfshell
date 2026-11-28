# colision.jl — Motor de física F (3/12)
# Narrowphase (esfera, cápsula, caja, plano), terreno como campo de distancia (SDF, admite cuevas)
# y rayos contra todas las formas.

struct ContactOut
    p::V3        # punto de contacto (mundo)
    n::V3        # normal de A hacia B
    d::Float64   # >0 penetración, <0 separación (contacto especulativo)
end

# ───────────────────────── Interfaz del terreno ─────────────────────────
# Cualquier tipo puede ser terreno si implementa:
#   terrain_sdf(t, p)      distancia con signo al suelo (>0 aire, <0 dentro de roca)
#   terrain_normal(t, p)   normal del suelo (hacia el aire)
#   terrain_material(t, p) Material en ese punto (o `nothing` para usar world.terrainMaterial)

function terrain_sdf end
function terrain_material end

"Normal por diferencias centrales del SDF (sirve para cualquier terreno)."
function sdf_normal(t, p::V3, h::Float64 = 0.05)
    gx = terrain_sdf(t, p + V3(h, 0.0, 0.0)) - terrain_sdf(t, p - V3(h, 0.0, 0.0))
    gy = terrain_sdf(t, p + V3(0.0, h, 0.0)) - terrain_sdf(t, p - V3(0.0, h, 0.0))
    gz = terrain_sdf(t, p + V3(0.0, 0.0, h)) - terrain_sdf(t, p - V3(0.0, 0.0, h))
    n = normalize3(V3(gx, gy, gz))
    return len2(n) > 0 ? n : ARRIBA
end
terrain_normal(t, p::V3) = sdf_normal(t, p)

"Terreno simple por función de altura h(x, z), igual que `world.terrain` en la versión Swift."
struct HeightTerrain{F}
    height::F
end

function terrain_sdf(t::HeightTerrain, p::V3)
    h = t.height(p.x, p.z)
    s = 0.05
    gx = (t.height(p.x + s, p.z) - t.height(p.x - s, p.z)) / (2 * s)
    gz = (t.height(p.x, p.z + s) - t.height(p.x, p.z - s)) / (2 * s)
    return (p.y - h) / sqrt(1 + gx * gx + gz * gz)
end
function terrain_normal(t::HeightTerrain, p::V3)
    s = 0.05
    gx = (t.height(p.x + s, p.z) - t.height(p.x - s, p.z)) / (2 * s)
    gz = (t.height(p.x, p.z + s) - t.height(p.x, p.z - s)) / (2 * s)
    return normalize3(V3(-gx, 1.0, -gz))
end
terrain_material(t::HeightTerrain, p::V3) = nothing

# ───────────────────────── Utilidades geométricas ─────────────────────────

@inline function closest_on_segment(p::V3, a::V3, b::V3)
    ab = b - a
    l2 = len2(ab)
    l2 < 1e-12 && return a
    return a + ab * clamp(dot3(p - a, ab) / l2, 0.0, 1.0)
end

"Puntos más cercanos entre los segmentos p1q1 y p2q2 (Ericson)."
function closest_seg_seg(p1::V3, q1::V3, p2::V3, q2::V3)
    d1 = q1 - p1; d2 = q2 - p2; r = p1 - p2
    a = len2(d1); e2 = len2(d2); f = dot3(d2, r)
    tiny = 1e-12
    if a <= tiny && e2 <= tiny
        return p1, p2
    end
    if a <= tiny
        s = 0.0
        t = clamp(f / e2, 0.0, 1.0)
    else
        c = dot3(d1, r)
        if e2 <= tiny
            t = 0.0
            s = clamp(-c / a, 0.0, 1.0)
        else
            b = dot3(d1, d2)
            den = a * e2 - b * b
            s = den != 0 ? clamp((b * f - c * e2) / den, 0.0, 1.0) : 0.0
            t = (b * s + f) / e2
            if t < 0
                t = 0.0
                s = clamp(-c / a, 0.0, 1.0)
            elseif t > 1
                t = 1.0
                s = clamp((b - c) / a, 0.0, 1.0)
            end
        end
    end
    return p1 + d1 * s, p2 + d2 * t
end

@inline function capsule_segment(c::Collider)
    ax = c.wRot.c2 * c.shape.halfHeight
    return c.wPos - ax, c.wPos + ax
end

# ───────────────────────── Pares básicos ─────────────────────────

function sphere_sphere!(out, pa::V3, ra::Float64, pb::V3, rb::Float64, margin::Float64)
    d = pb - pa
    dist = len(d)
    sep = dist - ra - rb
    sep > margin && return
    n = dist > 1e-9 ? d / dist : ARRIBA
    push!(out, ContactOut(pa + n * (ra + sep * 0.5), n, -sep))
end

"Esfera (A) contra caja (B)."
function sphere_box!(out, c::V3, r::Float64, box::Collider, margin::Float64)
    R = box.wRot; h = box.shape.half
    l = transpose3(R) * (c - box.wPos)
    q = V3(clamp(l.x, -h.x, h.x), clamp(l.y, -h.y, h.y), clamp(l.z, -h.z, h.z))
    diff = l - q
    d2 = len2(diff)
    if d2 > 1e-12
        dist = sqrt(d2)
        sep = dist - r
        sep > margin && return
        nw = R * (diff / dist)           # de la caja hacia la esfera
        pbox = box.wPos + R * q
        push!(out, ContactOut((pbox + c - nw * r) * 0.5, -nw, -sep))
    else
        # centro dentro de la caja: salir por la cara más cercana
        dx = h.x - abs(l.x); dy = h.y - abs(l.y); dz = h.z - abs(l.z)
        if dx <= dy && dx <= dz
            nl = V3(sgn(l.x) == 0 ? 1.0 : sgn(l.x), 0.0, 0.0); dm = dx
        elseif dy <= dz
            nl = V3(0.0, sgn(l.y) == 0 ? 1.0 : sgn(l.y), 0.0); dm = dy
        else
            nl = V3(0.0, 0.0, sgn(l.z) == 0 ? 1.0 : sgn(l.z)); dm = dz
        end
        nw = R * nl
        push!(out, ContactOut(c + nw * dm, -nw, dm + r))
    end
end

"Esfera (A) contra plano (B)."
function sphere_plane!(out, c::V3, r::Float64, plane::Collider, margin::Float64)
    n = plane.wRot.c2
    dist = dot3(c - plane.wPos, n)
    sep = dist - r
    sep > margin && return
    push!(out, ContactOut(c - n * ((r + dist) * 0.5), -n, -sep))
end

function box_vertices(c::Collider)
    R = c.wRot; h = c.shape.half
    a = R.c1 * h.x; b = R.c2 * h.y; d = R.c3 * h.z; o = c.wPos
    return (o + a + b + d, o + a + b - d, o + a - b + d, o + a - b - d,
            o - a + b + d, o - a + b - d, o - a - b + d, o - a - b - d)
end

function box_plane!(out, box::Collider, plane::Collider, margin::Float64)
    n = plane.wRot.c2
    for v in box_vertices(box)
        dist = dot3(v - plane.wPos, n)
        dist < margin && push!(out, ContactOut(v - n * (dist * 0.5), -n, -dist))
    end
end

function capsule_box!(out, cap::Collider, box::Collider, margin::Float64)
    a0, a1 = capsule_segment(cap)
    r = cap.shape.radius
    sphere_box!(out, a0, r, box, margin)
    sphere_box!(out, a1, r, box, margin)
    m = closest_on_segment(box.wPos, a0, a1)
    if len2(m - a0) > (r * 0.5)^2 && len2(m - a1) > (r * 0.5)^2
        sphere_box!(out, m, r, box, margin)
    end
end

function capsule_capsule!(out, A::Collider, B::Collider, margin::Float64)
    a0, a1 = capsule_segment(A)
    b0, b1 = capsule_segment(B)
    ra = A.shape.radius; rb = B.shape.radius
    da = normalize3(a1 - a0); db = normalize3(b1 - b0)
    if len2(cross3(da, db)) < 0.01 && A.shape.halfHeight > 0 && B.shape.halfHeight > 0
        # casi paralelas: dos contactos para que se apilen estables
        sphere_sphere!(out, a0, ra, closest_on_segment(a0, b0, b1), rb, margin)
        sphere_sphere!(out, a1, ra, closest_on_segment(a1, b0, b1), rb, margin)
    else
        p, q = closest_seg_seg(a0, a1, b0, b1)
        sphere_sphere!(out, p, ra, q, rb, margin)
    end
end

# ───────────────────────── Caja contra caja (SAT + recorte) ─────────────────────────

@inline proj_box(ax::NTuple{3,V3}, h::NTuple{3,Float64}, L::V3) =
    h[1] * abs(dot3(ax[1], L)) + h[2] * abs(dot3(ax[2], L)) + h[3] * abs(dot3(ax[3], L))

function clip_poly(poly::Vector{V3}, pn::V3, off::Float64)
    res = V3[]
    nv = length(poly)
    for i in 1:nv
        a = poly[i]
        b = poly[i % nv + 1]
        da = dot3(pn, a) - off
        db = dot3(pn, b) - off
        da <= 0 && push!(res, a)
        if (da <= 0) != (db <= 0)
            push!(res, a + (b - a) * (da / (da - db)))
        end
    end
    return res
end

"Reduce un conjunto de contactos a 4 bien repartidos."
function reduce4(pts::Vector{ContactOut}, n::V3)
    length(pts) <= 4 && return pts
    i1 = argmax([p.d for p in pts])
    p1 = pts[i1].p
    i2 = argmax([len2(p.p - p1) for p in pts])
    p2 = pts[i2].p
    areas = [dot3(cross3(p2 - p1, p.p - p1), n) for p in pts]
    i3 = argmax(areas)
    i4 = argmin(areas)
    idx = unique([i1, i2, i3, i4])
    return pts[idx]
end

function box_box!(out, A::Collider, B::Collider, margin::Float64)
    RA = A.wRot; RB = B.wRot
    aA = (RA.c1, RA.c2, RA.c3); aB = (RB.c1, RB.c2, RB.c3)
    hA = (A.shape.half.x, A.shape.half.y, A.shape.half.z)
    hB = (B.shape.half.x, B.shape.half.y, B.shape.half.z)
    t = B.wPos - A.wPos

    bestSep = -Inf; bestAxis = CERO; bestType = 0; bestI = 0; bestJ = 0
    for i in 1:3
        L = aA[i]
        sep = abs(dot3(t, L)) - (hA[i] + proj_box(aB, hB, L))
        sep > margin && return
        if sep > bestSep
            bestSep = sep; bestAxis = L; bestType = 1; bestI = i
        end
    end
    for j in 1:3
        L = aB[j]
        sep = abs(dot3(t, L)) - (proj_box(aA, hA, L) + hB[j])
        sep > margin && return
        if sep > bestSep + 1e-4
            bestSep = sep; bestAxis = L; bestType = 2; bestJ = j
        end
    end
    faceSep = bestSep
    for i in 1:3, j in 1:3
        L = cross3(aA[i], aB[j])
        l = len(L)
        l < 1e-6 && continue
        L = L / l
        sep = abs(dot3(t, L)) - (proj_box(aA, hA, L) + proj_box(aB, hB, L))
        sep > margin && return
        # solo aristas si son claramente mejores que las caras (más estable)
        if sep > faceSep + 0.01 + 0.05 * abs(faceSep) && sep > bestSep
            bestSep = sep; bestAxis = L; bestType = 3; bestI = i; bestJ = j
        end
    end
    n = dot3(t, bestAxis) < 0 ? -bestAxis : bestAxis   # de A hacia B

    if bestType == 3
        pA = A.wPos
        for k in 1:3
            k == bestI && continue
            pA += aA[k] * (hA[k] * (dot3(aA[k], n) >= 0 ? 1.0 : -1.0))
        end
        pB = B.wPos
        for k in 1:3
            k == bestJ && continue
            pB += aB[k] * (hB[k] * (dot3(aB[k], n) <= 0 ? 1.0 : -1.0))
        end
        eA = aA[bestI] * hA[bestI]; eB = aB[bestJ] * hB[bestJ]
        c1, c2 = closest_seg_seg(pA - eA, pA + eA, pB - eB, pB + eB)
        push!(out, ContactOut((c1 + c2) * 0.5, n, -bestSep))
        return
    end

    # Cara de referencia / cara incidente
    if bestType == 1
        ref = A; refAx = aA; refH = hA; ri = bestI
        inc = B; incAx = aB; incH = hB; want = n
    else
        ref = B; refAx = aB; refH = hB; ri = bestJ
        inc = A; incAx = aA; incH = hA; want = -n
    end
    refN = refAx[ri] * (dot3(refAx[ri], want) >= 0 ? 1.0 : -1.0)
    refC = ref.wPos + refN * refH[ri]

    m = 1; best = -1.0
    for k in 1:3
        dd = abs(dot3(incAx[k], refN))
        if dd > best
            best = dd; m = k
        end
    end
    incN = incAx[m] * (dot3(incAx[m], refN) > 0 ? -1.0 : 1.0)
    incC = inc.wPos + incN * incH[m]
    u = m % 3 + 1; v = (m + 1) % 3 + 1
    U = incAx[u] * incH[u]; W = incAx[v] * incH[v]
    poly = V3[incC + U + W, incC - U + W, incC - U - W, incC + U - W]

    s1 = ri % 3 + 1; s2 = (ri + 1) % 3 + 1
    for k in (s1, s2)
        for sg in (1.0, -1.0)
            pn = refAx[k] * sg
            poly = clip_poly(poly, pn, dot3(pn, ref.wPos) + refH[k])
            isempty(poly) && return
        end
    end
    pts = ContactOut[]
    for p in poly
        sep = dot3(p - refC, refN)
        sep <= margin && push!(pts, ContactOut(p - refN * (sep * 0.5), n, -sep))
    end
    append!(out, reduce4(pts, n))
end

# ───────────────────────── Despacho ─────────────────────────

function collide_ordered!(out, a::Collider, b::Collider, margin::Float64)
    ka = a.shape.kind; kb = b.shape.kind
    if ka == SPHERE
        ra = a.shape.radius
        if kb == SPHERE
            sphere_sphere!(out, a.wPos, ra, b.wPos, b.shape.radius, margin)
        elseif kb == CAPSULE
            b0, b1 = capsule_segment(b)
            sphere_sphere!(out, a.wPos, ra, closest_on_segment(a.wPos, b0, b1), b.shape.radius, margin)
        elseif kb == BOX
            sphere_box!(out, a.wPos, ra, b, margin)
        else
            sphere_plane!(out, a.wPos, ra, b, margin)
        end
    elseif ka == CAPSULE
        if kb == CAPSULE
            capsule_capsule!(out, a, b, margin)
        elseif kb == BOX
            capsule_box!(out, a, b, margin)
        elseif kb == PLANE
            a0, a1 = capsule_segment(a)
            sphere_plane!(out, a0, a.shape.radius, b, margin)
            sphere_plane!(out, a1, a.shape.radius, b, margin)
        end
    elseif ka == BOX
        if kb == BOX
            box_box!(out, a, b, margin)
        elseif kb == PLANE
            box_plane!(out, a, b, margin)
        end
    end
    return out
end

"Contactos entre dos colliders (normal de `a` hacia `b`)."
function collide!(out::Vector{ContactOut}, a::Collider, b::Collider, margin::Float64)
    if Int(a.shape.kind) > Int(b.shape.kind)
        n0 = length(out)
        collide_ordered!(out, b, a, margin)
        for i in (n0 + 1):length(out)
            c = out[i]
            out[i] = ContactOut(c.p, -c.n, c.d)
        end
    else
        collide_ordered!(out, a, b, margin)
    end
    return out
end

# ───────────────────────── Contra el terreno (SDF) ─────────────────────────

function point_sdf!(out, p::V3, r::Float64, T, margin::Float64)
    d = terrain_sdf(T, p)
    sep = d - r
    sep > margin && return
    nrm = terrain_normal(T, p)
    push!(out, ContactOut(p - nrm * ((r + d) * 0.5), -nrm, -sep))
end

"Contactos de un collider (A) con el terreno (B). Funciona con montañas, cuevas y huellas."
function terrain_contacts!(out::Vector{ContactOut}, c::Collider, T, margin::Float64)
    k = c.shape.kind
    if k == SPHERE
        point_sdf!(out, c.wPos, c.shape.radius, T, margin)
    elseif k == CAPSULE
        a0, a1 = capsule_segment(c)
        r = c.shape.radius
        point_sdf!(out, a0, r, T, margin)
        point_sdf!(out, a1, r, T, margin)
        c.shape.halfHeight > r && point_sdf!(out, c.wPos, r, T, margin)
    elseif k == BOX
        n0 = length(out)
        R = c.wRot; h = c.shape.half
        for v in box_vertices(c)
            point_sdf!(out, v, 0.0, T, margin)
        end
        # centros de cara: detectan piedras/bultos que se meten por la cara
        for (ax, hh) in ((R.c1, h.x), (R.c2, h.y), (R.c3, h.z))
            point_sdf!(out, c.wPos + ax * hh, 0.0, T, margin)
            point_sdf!(out, c.wPos - ax * hh, 0.0, T, margin)
        end
        if length(out) - n0 > 6
            pts = out[(n0 + 1):end]
            sort!(pts, by = x -> -x.d)
            resize!(out, n0)
            append!(out, pts[1:6])
        end
    end
    return out
end

# ───────────────────────── Rayos ─────────────────────────

function ray_sphere(o::V3, d::V3, maxT::Float64, c::V3, r::Float64)
    oc = o - c
    b = dot3(oc, d)
    cc = len2(oc) - r * r
    (cc > 0 && b > 0) && return nothing
    disc = b * b - cc
    disc < 0 && return nothing
    t = -b - sqrt(disc)
    t < 0 && return (0.0, -d)
    t > maxT && return nothing
    return (t, normalize3(o + d * t - c))
end

function ray_box(o::V3, d::V3, maxT::Float64, c::Collider)
    R = c.wRot; h = c.shape.half
    Rt = transpose3(R)
    ol = Rt * (o - c.wPos); dl = Rt * d
    tmin = -Inf; tmax = Inf; nax = 1; nsg = -1.0
    for a in 1:3
        oa = ol[a]; da = dl[a]; ha = h[a]
        if abs(da) < 1e-12
            (oa < -ha || oa > ha) && return nothing
            continue
        end
        t1 = (-ha - oa) / da; t2 = (ha - oa) / da; s = -1.0
        if t1 > t2
            t1, t2 = t2, t1
            s = 1.0
        end
        if t1 > tmin
            tmin = t1; nax = a; nsg = s
        end
        tmax = min(tmax, t2)
        tmin > tmax && return nothing
    end
    tmax < 0 && return nothing
    tmin < 0 && return (0.0, -d)
    tmin > maxT && return nothing
    return (tmin, R[nax] * nsg)
end

function ray_capsule(o::V3, d::V3, maxT::Float64, c::Collider)
    p0, p1 = capsule_segment(c)
    r = c.shape.radius
    best = nothing
    bt = maxT
    for p in (p0, p1)
        h = ray_sphere(o, d, bt, p, r)
        if h !== nothing && h[1] <= bt
            best = h; bt = h[1]
        end
    end
    ax = p1 - p0
    L = len(ax)
    if L > 1e-9
        a = ax / L
        oc = o - p0
        dp = d - a * dot3(d, a)
        op = oc - a * dot3(oc, a)
        A = len2(dp); Bq = 2 * dot3(dp, op); C = len2(op) - r * r
        if A > 1e-12
            disc = Bq * Bq - 4 * A * C
            if disc >= 0
                t = (-Bq - sqrt(disc)) / (2 * A)
                if t >= 0 && t <= bt
                    hp = o + d * t
                    y = dot3(hp - p0, a)
                    if y >= 0 && y <= L
                        best = (t, normalize3(hp - (p0 + a * y)))
                    end
                end
            end
        end
    end
    return best
end

function ray_plane(o::V3, d::V3, maxT::Float64, c::Collider)
    n = c.wRot.c2
    den = dot3(d, n)
    den >= -1e-9 && return nothing
    t = dot3(c.wPos - o, n) / den
    (t < 0 || t > maxT) && return nothing
    return (t, n)
end

function ray_collider(o::V3, d::V3, maxT::Float64, c::Collider)
    k = c.shape.kind
    k == SPHERE && return ray_sphere(o, d, maxT, c.wPos, c.shape.radius)
    k == BOX && return ray_box(o, d, maxT, c)
    k == CAPSULE && return ray_capsule(o, d, maxT, c)
    return ray_plane(o, d, maxT, c)
end

"Rayo contra el terreno por 'sphere tracing' del SDF (sirve dentro de cuevas)."
function ray_terrain(o::V3, d::V3, maxT::Float64, T)
    t = 0.0
    for _ in 1:400
        p = o + d * t
        s = terrain_sdf(T, p)
        if s < 1e-3
            return (t, terrain_normal(T, p))
        end
        t += max(s * 0.8, 0.01)
        t > maxT && return nothing
    end
    return nothing
end
