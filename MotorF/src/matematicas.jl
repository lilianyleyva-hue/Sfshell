# matematicas.jl — Motor de física F (1/12)
# Vectores 3D, matrices 3x3 (por columnas) y cuaterniones. Float64, sin dependencias.

# ───────────────────────── Vector 3D ─────────────────────────

struct V3
    x::Float64
    y::Float64
    z::Float64
end
V3(s::Real) = V3(s, s, s)

const CERO = V3(0.0, 0.0, 0.0)
const ARRIBA = V3(0.0, 1.0, 0.0)

Base.:+(a::V3, b::V3) = V3(a.x + b.x, a.y + b.y, a.z + b.z)
Base.:-(a::V3, b::V3) = V3(a.x - b.x, a.y - b.y, a.z - b.z)
Base.:-(a::V3) = V3(-a.x, -a.y, -a.z)
Base.:*(a::V3, s::Real) = V3(a.x * s, a.y * s, a.z * s)
Base.:*(s::Real, a::V3) = V3(a.x * s, a.y * s, a.z * s)
Base.:/(a::V3, s::Real) = V3(a.x / s, a.y / s, a.z / s)
Base.getindex(a::V3, i::Int) = i == 1 ? a.x : (i == 2 ? a.y : a.z)

@inline vmul(a::V3, b::V3) = V3(a.x * b.x, a.y * b.y, a.z * b.z)
@inline dot3(a::V3, b::V3) = a.x * b.x + a.y * b.y + a.z * b.z
@inline cross3(a::V3, b::V3) = V3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
@inline len2(a::V3) = a.x * a.x + a.y * a.y + a.z * a.z
@inline len(a::V3) = sqrt(len2(a))
@inline function normalize3(a::V3)
    l = len(a)
    return l > 1e-12 ? a / l : CERO
end
@inline vmin(a::V3, b::V3) = V3(min(a.x, b.x), min(a.y, b.y), min(a.z, b.z))
@inline vmax(a::V3, b::V3) = V3(max(a.x, b.x), max(a.y, b.y), max(a.z, b.z))
@inline vabs(a::V3) = V3(abs(a.x), abs(a.y), abs(a.z))
@inline lerp(a, b, t) = a + (b - a) * t

# ───────────────────────── Matriz 3x3 (columnas) ─────────────────────────

struct M3
    c1::V3
    c2::V3
    c3::V3
end

const M3_ZERO = M3(CERO, CERO, CERO)
const M3_ID = M3(V3(1.0, 0.0, 0.0), V3(0.0, 1.0, 0.0), V3(0.0, 0.0, 1.0))

M3diag(v::V3) = M3(V3(v.x, 0.0, 0.0), V3(0.0, v.y, 0.0), V3(0.0, 0.0, v.z))

Base.:*(m::M3, v::V3) = m.c1 * v.x + m.c2 * v.y + m.c3 * v.z
Base.:*(a::M3, b::M3) = M3(a * b.c1, a * b.c2, a * b.c3)
Base.:*(m::M3, s::Real) = M3(m.c1 * s, m.c2 * s, m.c3 * s)
Base.:+(a::M3, b::M3) = M3(a.c1 + b.c1, a.c2 + b.c2, a.c3 + b.c3)
Base.:-(a::M3, b::M3) = M3(a.c1 - b.c1, a.c2 - b.c2, a.c3 - b.c3)
Base.getindex(m::M3, i::Int) = i == 1 ? m.c1 : (i == 2 ? m.c2 : m.c3)   # columna i

transpose3(m::M3) = M3(V3(m.c1.x, m.c2.x, m.c3.x), V3(m.c1.y, m.c2.y, m.c3.y), V3(m.c1.z, m.c2.z, m.c3.z))
det3(m::M3) = dot3(m.c1, cross3(m.c2, m.c3))

function inv3(m::M3)
    d = det3(m)
    abs(d) < 1e-300 && return M3_ZERO
    r1 = cross3(m.c2, m.c3) / d
    r2 = cross3(m.c3, m.c1) / d
    r3 = cross3(m.c1, m.c2) / d
    return transpose3(M3(r1, r2, r3))   # r1..r3 son las filas de la inversa
end

"Matriz antisimétrica: skew(v) * u == cross3(v, u)."
skew(v::V3) = M3(V3(0.0, v.z, -v.y), V3(-v.z, 0.0, v.x), V3(v.y, -v.x, 0.0))

"Producto exterior a·bᵀ."
outer(a::V3, b::V3) = M3(a * b.x, a * b.y, a * b.z)

# ───────────────────────── Cuaternión ─────────────────────────

struct Q
    w::Float64
    x::Float64
    y::Float64
    z::Float64
end

const Q_ID = Q(1.0, 0.0, 0.0, 0.0)

Base.:*(a::Q, b::Q) = Q(a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
                        a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
                        a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
                        a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w)

qconj(q::Q) = Q(q.w, -q.x, -q.y, -q.z)
qimag(q::Q) = V3(q.x, q.y, q.z)
qdot(a::Q, b::Q) = a.w * b.w + a.x * b.x + a.y * b.y + a.z * b.z

function qnorm(q::Q)
    n = sqrt(qdot(q, q))
    return n > 1e-12 ? Q(q.w / n, q.x / n, q.y / n, q.z / n) : Q_ID
end

"Cuaternión de un giro de `angle` radianes alrededor de `axis`."
function qaxis(angle::Real, axis::V3)
    a = normalize3(axis)
    s = sin(angle / 2)
    return Q(cos(angle / 2), a.x * s, a.y * s, a.z * s)
end

function rotmat(q::Q)
    xx = q.x * q.x; yy = q.y * q.y; zz = q.z * q.z
    xy = q.x * q.y; xz = q.x * q.z; yz = q.y * q.z
    wx = q.w * q.x; wy = q.w * q.y; wz = q.w * q.z
    return M3(V3(1 - 2 * (yy + zz), 2 * (xy + wz), 2 * (xz - wy)),
              V3(2 * (xy - wz), 1 - 2 * (xx + zz), 2 * (yz + wx)),
              V3(2 * (xz + wy), 2 * (yz - wx), 1 - 2 * (xx + yy)))
end

qrotate(q::Q, v::V3) = rotmat(q) * v

"Integra la orientación con velocidad angular `w` (rad/s) durante `dt`."
function qintegrate(q::Q, w::V3, dt::Real)
    dq = Q(0.0, w.x, w.y, w.z) * q
    h = 0.5 * dt
    return qnorm(Q(q.w + dq.w * h, q.x + dq.x * h, q.y + dq.y * h, q.z + dq.z * h))
end

function qslerp(a::Q, b::Q, t::Real)
    d = qdot(a, b)
    if d < 0
        b = Q(-b.w, -b.x, -b.y, -b.z)
        d = -d
    end
    if d > 0.9995
        return qnorm(Q(a.w + (b.w - a.w) * t, a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, a.z + (b.z - a.z) * t))
    end
    th = acos(clamp(d, -1.0, 1.0))
    s = sin(th)
    ka = sin((1 - t) * th) / s
    kb = sin(t * th) / s
    return Q(a.w * ka + b.w * kb, a.x * ka + b.x * kb, a.y * ka + b.y * kb, a.z * ka + b.z * kb)
end

"Dos tangentes ortonormales a `n`."
function basis(n::V3)
    t1 = abs(n.x) >= 0.57735 ? normalize3(V3(n.y, -n.x, 0.0)) : normalize3(V3(0.0, n.z, -n.y))
    return t1, cross3(n, t1)
end

@inline sgn(x::Real) = x > 0 ? 1.0 : (x < 0 ? -1.0 : 0.0)
@inline smoothstep(a, b, x) = (t = clamp((x - a) / (b - a), 0.0, 1.0); t * t * (3 - 2 * t))
