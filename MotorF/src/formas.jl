# formas.jl — Motor de física F (2/12)
# Materiales (con fricción en mojado), formas, cajas envolventes, colliders y cuerpos rígidos.

# ───────────────────────── Materiales ─────────────────────────

"""
Material físico. `wetFriction` es la fricción cuando está totalmente mojado
(el agua reduce el agarre: asfalto 0.9 → 0.6, hielo 0.06 → 0.02...).
"""
struct Material
    friction::Float64
    restitution::Float64
    density::Float64          # kg/m³
    rollingFriction::Float64  # coeficiente de rodadura (≈ Crr)
    wetFriction::Float64
end
Material(friction::Real, restitution::Real, density::Real, rolling::Real = 0.0; wet::Real = friction * 0.7) =
    Material(Float64(friction), Float64(restitution), Float64(density), Float64(rolling), Float64(wet))

const MAT = (
    standard = Material(0.6, 0.2, 1000, 0.01; wet = 0.45),
    wood     = Material(0.5, 0.3, 700, 0.02; wet = 0.35),
    rubber   = Material(1.0, 0.75, 1100, 0.02; wet = 0.7),
    asphalt  = Material(0.9, 0.1, 2400, 0.0; wet = 0.6),
    concrete = Material(0.85, 0.15, 2300, 0.0; wet = 0.6),
    steel    = Material(0.5, 0.1, 7800, 0.001; wet = 0.35),
    grass    = Material(0.55, 0.1, 1500, 0.06; wet = 0.35),
    dirt     = Material(0.65, 0.05, 1600, 0.04; wet = 0.45),
    mud      = Material(0.3, 0.0, 1800, 0.22; wet = 0.25),
    sand     = Material(0.6, 0.02, 1600, 0.15; wet = 0.65),   # la arena mojada es más firme
    rock     = Material(0.8, 0.25, 2600, 0.01; wet = 0.55),
    snow     = Material(0.3, 0.0, 300, 0.12; wet = 0.2),
    ice      = Material(0.06, 0.05, 917, 0.002; wet = 0.02),  # hielo con agua encima: lo más resbaloso
)

"Fricción efectiva según lo mojado (0 seco … 1 empapado)."
@inline friction_of(m::Material, wet::Real) = m.friction + (m.wetFriction - m.friction) * clamp(wet, 0.0, 1.0)

"Mezcla de dos materiales (0 = a, 1 = b)."
function mixmat(a::Material, b::Material, t::Real)
    t = clamp(t, 0.0, 1.0)
    return Material(lerp(a.friction, b.friction, t), lerp(a.restitution, b.restitution, t),
                    lerp(a.density, b.density, t), lerp(a.rollingFriction, b.rollingFriction, t),
                    lerp(a.wetFriction, b.wetFriction, t))
end

# ───────────────────────── Formas ─────────────────────────

@enum ShapeKind SPHERE = 0 CAPSULE = 1 BOX = 2 PLANE = 3

struct Shape
    kind::ShapeKind
    radius::Float64
    halfHeight::Float64   # cápsula: mitad del tramo recto (eje Y local)
    half::V3              # caja: semiejes
end
SphereShape(r::Real) = Shape(SPHERE, Float64(r), 0.0, CERO)
CapsuleShape(r::Real, halfHeight::Real) = Shape(CAPSULE, Float64(r), Float64(halfHeight), CERO)
BoxShape(half::V3) = Shape(BOX, 0.0, 0.0, half)
PlaneShape() = Shape(PLANE, 0.0, 0.0, CERO)   # plano y = 0 local, normal +Y

function volume(s::Shape)
    if s.kind == SPHERE
        return 4 / 3 * π * s.radius^3
    elseif s.kind == CAPSULE
        return π * s.radius^2 * 2 * s.halfHeight + 4 / 3 * π * s.radius^3
    elseif s.kind == BOX
        return 8 * s.half.x * s.half.y * s.half.z
    end
    return 0.0
end

"Inercia (diagonal, en el marco de la forma) para una masa m."
function local_inertia(s::Shape, m::Float64)
    if s.kind == SPHERE
        return V3(0.4 * m * s.radius^2)
    elseif s.kind == BOX
        h = s.half
        return V3(m / 3 * (h.y^2 + h.z^2), m / 3 * (h.x^2 + h.z^2), m / 3 * (h.x^2 + h.y^2))
    elseif s.kind == CAPSULE
        r = s.radius; H = 2 * s.halfHeight
        vc = π * r^2 * H; vs = 4 / 3 * π * r^3
        mc = m * vc / (vc + vs); ms = m - mc
        iy = 0.5 * mc * r^2 + 0.4 * ms * r^2
        ix = mc * (3 * r^2 + H^2) / 12 + ms * (0.4 * r^2 + H^2 / 4 + 3 * H * r / 8)
        return V3(ix, iy, ix)
    end
    return V3(m)
end

# ───────────────────────── Caja envolvente ─────────────────────────

struct AABB
    min::V3
    max::V3
end
const AABB_INF = AABB(V3(-1e15), V3(1e15))

@inline overlaps(a::AABB, b::AABB) =
    a.min.x <= b.max.x && a.max.x >= b.min.x &&
    a.min.y <= b.max.y && a.max.y >= b.min.y &&
    a.min.z <= b.max.z && a.max.z >= b.min.z
@inline expanded(a::AABB, m::Real) = AABB(a.min - V3(m), a.max + V3(m))
@inline swept(a::AABB, d::V3) = AABB(vmin(a.min, a.min + d), vmax(a.max, a.max + d))

"¿El rayo o + d·t (inv = 1/d) toca la caja con t ∈ [0, maxT]?"
function ray_aabb(a::AABB, o::V3, inv::V3, maxT::Float64)
    t1 = (a.min.x - o.x) * inv.x; t2 = (a.max.x - o.x) * inv.x
    tmin = min(t1, t2); tmax = max(t1, t2)
    t1 = (a.min.y - o.y) * inv.y; t2 = (a.max.y - o.y) * inv.y
    tmin = max(tmin, min(t1, t2)); tmax = min(tmax, max(t1, t2))
    t1 = (a.min.z - o.z) * inv.z; t2 = (a.max.z - o.z) * inv.z
    tmin = max(tmin, min(t1, t2)); tmax = min(tmax, max(t1, t2))
    return tmax >= max(tmin, 0.0) && tmin <= maxT
end

# ───────────────────────── Collider y cuerpo ─────────────────────────

@enum BodyType DYNAMIC STATIC KINEMATIC

mutable struct Collider{B}
    shape::Shape
    localPos::V3          # relativo al ORIGEN del cuerpo
    localRot::Q
    material::Material
    isTrigger::Bool
    id::Int
    body::B               # se asigna al añadirlo a un cuerpo
    wPos::V3
    wRot::M3
    aabb::AABB
    qStamp::Int
    function Collider{B}(shape::Shape, pos::V3, rot::Q, mat::Material, trig::Bool) where {B}
        c = new{B}()
        c.shape = shape; c.localPos = pos; c.localRot = rot; c.material = mat; c.isTrigger = trig
        c.id = -1; c.wPos = pos; c.wRot = M3_ID; c.aabb = AABB(pos, pos); c.qStamp = 0
        return c
    end
end

mutable struct Body
    name::String
    kind::BodyType
    id::Int
    colliders::Vector{Collider{Body}}
    position::V3              # centro de masa (mundo)
    orientation::Q
    rotMatrix::M3
    velocity::V3
    angularVelocity::V3
    force::V3
    torque::V3
    mass::Float64
    invMass::Float64
    invInertiaLocal::M3
    invInertiaWorld::M3
    centerOfMassOffset::V3    # del origen al centro de masa (local)
    fixedMass::Float64        # NaN = calculada por densidad
    customCOM::Bool
    linearDamping::Float64
    angularDamping::Float64
    gravityScale::Float64
    buoyancyScale::Float64
    dragCoefficient::Float64
    frontalArea::Float64
    maxAngularSpeed::Float64
    lockRotation::Bool
    canSleep::Bool
    isSleeping::Bool
    sleepTimer::Float64
    bullet::Bool
    group::UInt32
    mask::UInt32
    solverIndex::Int
    prevPosition::V3
    prevOrientation::Q
    renderPosition::V3
    renderOrientation::Q
    groundContactNormal::Union{Nothing,V3}
    onCollision::Any          # nothing o (cuerpo, ContactInfo) -> ...
    wetness::Float64          # 0 seco … 1 empapado (lluvia, charcos, barro, ríos)
    userData::Any
    # Química y calor (ver quimica.jl)
    sustancia::Symbol         # :madera_seca, :fruta, :roca, :carne... (propiedades térmicas y químicas)
    temperatura::Float64      # °C
    combustible::Float64      # kg que pueden arder
    ardiendo::Bool
    carbonizado::Float64      # 0..1
    estado::Float64           # 0..1 deterioro (fruta que se pudre, etc.)
    tipo::String              # nombre libre para el dibujo (p. ej. "chimpance", "fruta", "roca")

    function Body(name::String, kind::BodyType, position::V3, orientation::Q)
        b = new()
        b.name = name; b.kind = kind; b.id = -1
        b.colliders = Collider{Body}[]
        b.position = position; b.orientation = orientation; b.rotMatrix = rotmat(orientation)
        b.velocity = CERO; b.angularVelocity = CERO; b.force = CERO; b.torque = CERO
        b.mass = 1.0; b.invMass = kind == DYNAMIC ? 1.0 : 0.0
        b.invInertiaLocal = kind == DYNAMIC ? M3_ID : M3_ZERO
        b.invInertiaWorld = b.invInertiaLocal
        b.centerOfMassOffset = CERO; b.fixedMass = NaN; b.customCOM = false
        b.linearDamping = 0.01; b.angularDamping = 0.05; b.gravityScale = 1.0
        b.buoyancyScale = 1.0; b.dragCoefficient = 0.5; b.frontalArea = 0.0
        b.maxAngularSpeed = 100.0; b.lockRotation = false; b.canSleep = true
        b.isSleeping = false; b.sleepTimer = 0.0; b.bullet = false
        b.group = 0x00000001; b.mask = 0xffffffff; b.solverIndex = 1
        b.prevPosition = position; b.prevOrientation = orientation
        b.renderPosition = position; b.renderOrientation = orientation
        b.groundContactNormal = nothing; b.onCollision = nothing
        b.wetness = 0.0; b.userData = nothing
        b.sustancia = :generica; b.temperatura = 15.0; b.combustible = 0.0
        b.ardiendo = false; b.carbonizado = 0.0; b.estado = 0.0; b.tipo = ""
        return b
    end
end

Body(; name::String = "", kind::BodyType = DYNAMIC, position::V3 = CERO, orientation::Q = Q_ID) =
    Body(name, kind, position, orientation)

Collider(shape::Shape; position::V3 = CERO, rotation::Q = Q_ID, material::Material = MAT.standard,
         isTrigger::Bool = false) = Collider{Body}(shape, position, rotation, material, isTrigger)

"Cuerpo con un solo collider. `position` es el ORIGEN (como en la versión Swift)."
function Body(shape::Shape; kind::BodyType = DYNAMIC, position::V3 = CERO, orientation::Q = Q_ID,
              material::Material = MAT.standard, mass = nothing, name::String = "")
    b = Body(name, kind, position, orientation)
    add_collider!(b, Collider(shape; material = material))
    mass === nothing || set_mass!(b, Float64(mass))
    return b
end

origin_position(b::Body) = b.position - b.rotMatrix * b.centerOfMassOffset
render_origin(b::Body) = b.renderPosition - rotmat(b.renderOrientation) * b.centerOfMassOffset

function update_world_inertia!(b::Body)
    R = rotmat(b.orientation)
    b.rotMatrix = R
    b.invInertiaWorld = b.kind == DYNAMIC ? R * b.invInertiaLocal * transpose3(R) : M3_ZERO
    return b
end

"Semiejes de la caja envolvente del collider en el marco del cuerpo."
function local_extent(c::Collider)
    s = c.shape
    R = rotmat(c.localRot)
    if s.kind == SPHERE
        return V3(s.radius)
    elseif s.kind == CAPSULE
        return vabs(R.c2 * s.halfHeight) + V3(s.radius)
    elseif s.kind == BOX
        return vabs(R.c1) * s.half.x + vabs(R.c2) * s.half.y + vabs(R.c3) * s.half.z
    end
    return CERO
end

"Recalcula masa, centro de masa, tensor de inercia y área frontal desde los colliders."
function recompute_mass!(b::Body)
    origin = origin_position(b)
    total = 0.0
    acc = CERO
    lo = V3(1e18); hi = V3(-1e18)
    for c in b.colliders
        (c.isTrigger || c.shape.kind == PLANE) && continue
        m = c.material.density * volume(c.shape)
        total += m
        acc += c.localPos * m
        e = local_extent(c)
        lo = vmin(lo, c.localPos - e); hi = vmax(hi, c.localPos + e)
    end
    hasMass = total > 0
    if !hasMass
        total = 1.0
    end
    com = b.customCOM ? b.centerOfMassOffset : (hasMass ? acc / total : CERO)
    I = M3_ZERO
    for c in b.colliders
        (c.isTrigger || c.shape.kind == PLANE) && continue
        m = c.material.density * volume(c.shape)
        Rc = rotmat(c.localRot)
        Ic = Rc * M3diag(local_inertia(c.shape, m)) * transpose3(Rc)
        d = c.localPos - com
        I = I + Ic + (M3diag(V3(len2(d))) - outer(d, d)) * m
    end
    if !hasMass
        I = M3diag(V3(0.4 * total))
    end
    scale = isnan(b.fixedMass) ? 1.0 : b.fixedMass / total
    b.mass = total * scale
    I = I * scale
    b.centerOfMassOffset = com
    if b.kind == DYNAMIC
        b.invMass = 1 / b.mass
        b.invInertiaLocal = abs(det3(I)) > 1e-12 ? inv3(I) : M3_ZERO
    else
        b.invMass = 0.0
        b.invInertiaLocal = M3_ZERO
    end
    if hasMass
        ext = hi - lo
        b.frontalArea = 0.8 * (ext.x * ext.y + ext.y * ext.z + ext.x * ext.z) / 3
    end
    update_world_inertia!(b)
    b.position = origin + b.rotMatrix * com
    return b
end

function add_collider!(b::Body, c::Collider{Body})
    push!(b.colliders, c)
    c.body = b
    recompute_mass!(b)
    return c
end

function set_mass!(b::Body, m::Real)
    b.fixedMass = Float64(m)
    recompute_mass!(b)
end

"Centro de masa relativo al origen del cuerpo (bajo = más estable)."
function set_center_of_mass!(b::Body, off::V3)
    origin = origin_position(b)
    b.customCOM = true
    b.centerOfMassOffset = off
    b.position = origin + b.rotMatrix * off
    recompute_mass!(b)
end

@inline velocity_at(b::Body, p::V3) = b.velocity + cross3(b.angularVelocity, p - b.position)

function wake!(b::Body)
    b.isSleeping = false
    b.sleepTimer = 0.0
end

function sleep!(b::Body)
    b.isSleeping = true
    b.velocity = CERO
    b.angularVelocity = CERO
end

function apply_force!(b::Body, f::V3, at::V3)
    b.kind == DYNAMIC || return
    b.force += f
    b.torque += cross3(at - b.position, f)
    b.isSleeping && wake!(b)
end
apply_force!(b::Body, f::V3) = (b.kind == DYNAMIC && (b.force += f; b.isSleeping && wake!(b)); nothing)
apply_torque!(b::Body, t::V3) = (b.kind == DYNAMIC && (b.torque += t; b.isSleeping && wake!(b)); nothing)

function apply_impulse!(b::Body, j::V3, at::V3)
    b.kind == DYNAMIC || return
    b.velocity += j * b.invMass
    b.angularVelocity += b.invInertiaWorld * cross3(at - b.position, j)
    wake!(b)
end

"Coloca el collider en el mundo y recalcula su caja."
function update_world!(c::Collider, b::Body)
    R = b.rotMatrix
    c.wPos = b.position + R * (c.localPos - b.centerOfMassOffset)
    c.wRot = c.localRot === Q_ID ? R : R * rotmat(c.localRot)
    c.aabb = compute_aabb(c)
    return c
end

function compute_aabb(c::Collider)
    s = c.shape
    if s.kind == SPHERE
        r = V3(s.radius)
    elseif s.kind == CAPSULE
        r = vabs(c.wRot.c2 * s.halfHeight) + V3(s.radius)
    elseif s.kind == BOX
        R = c.wRot
        r = vabs(R.c1) * s.half.x + vabs(R.c2) * s.half.y + vabs(R.c3) * s.half.z
    else
        return AABB_INF
    end
    return AABB(c.wPos - r, c.wPos + r)
end
