# mundo.jl — Motor de física F (5/12)
# El mundo: paso fijo con interpolación, broadphase (SAP + rejilla estática),
# caché de contactos (warm starting), solver de impulsos secuenciales,
# fricción de Coulomb + rodadura, flotación, aire, viento, sueño y eventos.
#
# Novedad respecto a la versión Swift (sin tocar el solver):
#   • el agua y el viento pueden ser CAMPOS locales (ríos, lagos, ráfagas en las cumbres),
#   • el terreno es un SDF (admite cuevas, salientes y huellas que cambian en vivo),
#   • la fricción usa lo mojado de cada cuerpo (lluvia, charcos),
#   • el mundo apunta las cargas sobre el suelo para que el terreno se deforme (barro, nieve).

# ───────────────────────── Tipos internos del solver ─────────────────────────

struct ManifoldPoint
    localA::V3
    localB::V3
    p::V3
    n::V3
    d::Float64
    jn::Float64
    jt1::Float64
    jt2::Float64
end

mutable struct Manifold
    a::Collider{Body}
    b::Collider{Body}
    points::Vector{ManifoldPoint}
    stamp::Int
    isNew::Bool
    friction::Float64
    restitution::Float64
    rolling::Float64       # coeficiente * radio (0 si no rueda)
end

function Manifold(a::Collider{Body}, b::Collider{Body})
    m = Manifold(a, b, ManifoldPoint[], 0, true, 0.0, 0.0, 0.0)
    update_material!(m)
    return m
end

"Recalcula fricción/rebote/rodadura (cambian si algo se moja o el suelo cambia de material)."
function update_material!(m::Manifold)
    a = m.a; b = m.b
    fa = friction_of(a.material, a.body.wetness)
    fb = friction_of(b.material, b.body.wetness)
    m.friction = sqrt(fa * fb)
    m.restitution = max(a.material.restitution, b.material.restitution)
    r = 0.0
    for c in (a, b)
        k = c.shape.kind
        (k == SPHERE || k == CAPSULE) && (r = max(r, c.shape.radius))
    end
    m.rolling = r > 0 ? max(a.material.rollingFriction, b.material.rollingFriction) * r : 0.0
    return m
end

struct ContactC
    a::Int
    b::Int
    rA::V3
    rB::V3
    n::V3
    t1::V3
    t2::V3
    mN::Float64
    mT1::Float64
    mT2::Float64
    target::Float64
    jn::Float64
    jt1::Float64
    jt2::Float64
    mu::Float64
    mi::Int
    pi::Int
end

@inline with_j(c::ContactC, jn, jt1, jt2) =
    ContactC(c.a, c.b, c.rA, c.rB, c.n, c.t1, c.t2, c.mN, c.mT1, c.mT2, c.target, jn, jt1, jt2, c.mu, c.mi, c.pi)

struct RollC
    a::Int
    b::Int
    K::M3
    first::Int
    count::Int
    coef::Float64
    j::V3
end

struct ContactInfo
    point::V3
    normal::V3
    impulse::Float64
    other::Body
end

struct RayHit
    body::Body
    collider::Union{Nothing,Collider{Body}}
    point::V3
    normal::V3
    distance::Float64
end

"Carga sobre el terreno (la usa el clima para hundir barro, nieve, aplastar hierba...)."
struct TerrainLoad
    point::V3
    force::Float64     # N
    area::Float64      # m² de la huella de contacto
    dt::Float64        # s que actuó
    body::Body
    slip::Float64      # m/s de patinaje (ruedas que escarban)
end

@inline pair_key(a::Int, b::Int) = (UInt64(a % UInt32) << 32) | UInt64(b % UInt32)

# Campos de agua y viento (los implementa el clima/terreno)
function water_field_at end   # (campo, p) -> (nivel, corriente)
function wind_field_at end    # (campo, p) -> V3

# ───────────────────────── Mundo ─────────────────────────

mutable struct World
    # Parámetros físicos
    gravity::V3
    airDensity::Float64            # kg/m³
    wind::V3                       # m/s
    waterLevel::Union{Nothing,Float64}
    waterDensity::Float64
    waterDrag::Float64
    waterCurrent::V3
    terrain::Any                   # nothing, HeightTerrain, Terreno...
    terrainMaterial::Material
    waterField::Any                # nothing o campo con water_field_at
    windField::Any                 # nothing o campo con wind_field_at
    killY::Float64

    # Solver
    fixedTimeStep::Float64
    maxSubSteps::Int
    solverIterations::Int
    baumgarte::Float64
    slop::Float64
    maxCorrectionSpeed::Float64
    restitutionThreshold::Float64
    speculativeMargin::Float64
    sleepLinear::Float64
    sleepAngular::Float64
    sleepTime::Float64

    # Eventos
    onContact::Any                 # (A, B, ContactInfo)
    onTrigger::Any                 # (trigger, otro, :enter | :exit)
    collectTerrainLoads::Bool
    terrainLoads::Vector{TerrainLoad}

    # Estado
    bodies::Vector{Body}
    joints::Vector{Joint}
    controllers::Vector{Any}
    frame::Int
    time::Float64
    contactCount::Int
    accumulator::Float64
    nextBodyId::Int
    nextColliderId::Int
    bodyIndex::Dict{Int,Int}
    terrainBody::Body
    terrainCollider::Collider{Body}

    # Broadphase
    sapList::Vector{Collider{Body}}
    sapDirty::Bool
    staticGrid::Dict{Int64,Vector{Collider{Body}}}
    bigStatics::Vector{Collider{Body}}
    staticDirty::Bool
    cellSize::Float64
    queryCounter::Int

    # Contactos
    manifolds::Dict{UInt64,Manifold}
    active::Vector{Manifold}
    triggerNow::Dict{UInt64,Tuple{Body,Body}}
    triggerPrev::Dict{UInt64,Tuple{Body,Body}}
    jointPairs::Set{UInt64}
    scratch::Vector{ContactOut}

    # Solver
    sb::Vector{SolverBody}
    cc::Vector{ContactC}
    rc::Vector{RollC}

    function World()
        w = new()
        w.gravity = V3(0.0, -9.81, 0.0); w.airDensity = 1.225; w.wind = CERO
        w.waterLevel = nothing; w.waterDensity = 1000.0; w.waterDrag = 2.0; w.waterCurrent = CERO
        w.terrain = nothing; w.terrainMaterial = MAT.grass
        w.waterField = nothing; w.windField = nothing; w.killY = -1000.0
        w.fixedTimeStep = 1 / 120; w.maxSubSteps = 6; w.solverIterations = 8
        w.baumgarte = 0.25; w.slop = 0.004; w.maxCorrectionSpeed = 3.0
        w.restitutionThreshold = 0.8; w.speculativeMargin = 0.02
        w.sleepLinear = 0.06; w.sleepAngular = 0.08; w.sleepTime = 0.6
        w.onContact = nothing; w.onTrigger = nothing
        w.collectTerrainLoads = false; w.terrainLoads = TerrainLoad[]
        w.bodies = Body[]; w.joints = Joint[]; w.controllers = Any[]
        w.frame = 0; w.time = 0.0; w.contactCount = 0; w.accumulator = 0.0
        w.nextBodyId = 0; w.nextColliderId = 1; w.bodyIndex = Dict{Int,Int}()
        tb = Body("terreno", STATIC, CERO, Q_ID)
        tc = Collider(PlaneShape())
        tc.id = 0; tc.body = tb
        tb.solverIndex = 1
        w.terrainBody = tb; w.terrainCollider = tc
        w.sapList = Collider{Body}[]; w.sapDirty = true
        w.staticGrid = Dict{Int64,Vector{Collider{Body}}}(); w.bigStatics = Collider{Body}[]
        w.staticDirty = true; w.cellSize = 4.0; w.queryCounter = 0
        w.manifolds = Dict{UInt64,Manifold}(); w.active = Manifold[]
        w.triggerNow = Dict{UInt64,Tuple{Body,Body}}(); w.triggerPrev = Dict{UInt64,Tuple{Body,Body}}()
        w.jointPairs = Set{UInt64}(); w.scratch = ContactOut[]
        w.sb = SolverBody[]; w.cc = ContactC[]; w.rc = RollC[]
        return w
    end
end

"Nivel y corriente del agua en `p` (campo local, o nivel global como en Swift)."
function water_at(w::World, p::V3)
    lvl = -Inf; cur = CERO
    if w.waterField !== nothing
        lvl, cur = water_field_at(w.waterField, p)
    end
    if w.waterLevel !== nothing && w.waterLevel > lvl
        lvl = w.waterLevel; cur = w.waterCurrent
    end
    return lvl, cur
end

wind_at(w::World, p::V3) = w.windField === nothing ? w.wind : wind_field_at(w.windField, p)

function terrain_material_at(w::World, p::V3)
    w.terrain === nothing && return w.terrainMaterial
    m = terrain_material(w.terrain, p)
    return m === nothing ? w.terrainMaterial : m
end

# ───────────────────────── Añadir / quitar ─────────────────────────

function add!(w::World, b::Body)
    (b.id >= 0 && haskey(w.bodyIndex, b.id)) && return b
    b.id = w.nextBodyId; w.nextBodyId += 1
    for c in b.colliders
        c.id = w.nextColliderId; w.nextColliderId += 1
        c.body = b
    end
    update_world_inertia!(b)
    for c in b.colliders
        update_world!(c, b)
    end
    w.bodyIndex[b.id] = length(w.bodies) + 1
    push!(w.bodies, b)
    b.kind == STATIC ? (w.staticDirty = true) : (w.sapDirty = true)
    return b
end

function remove!(w::World, b::Body)
    idx = get(w.bodyIndex, b.id, 0)
    idx == 0 && return
    last = length(w.bodies)
    if idx != last
        w.bodies[idx] = w.bodies[last]
        w.bodyIndex[w.bodies[idx].id] = idx
    end
    pop!(w.bodies)
    delete!(w.bodyIndex, b.id)
    ids = Set(c.id for c in b.colliders)
    filter!(kv -> !(kv.second.a.id in ids) && !(kv.second.b.id in ids), w.manifolds)
    for j in copy(w.joints)
        (j.bodyA === b || j.bodyB === b) && remove!(w, j)
    end
    b.kind == STATIC ? (w.staticDirty = true) : (w.sapDirty = true)
    b.id = -1
end

function add!(w::World, j::Joint)
    push!(w.joints, j)
    rebuild_joint_pairs!(w)
    wake!(j.bodyA)
    j.bodyB === nothing || wake!(j.bodyB)
    return j
end

function remove!(w::World, j::Joint)
    filter!(x -> x !== j, w.joints)
    rebuild_joint_pairs!(w)
end

"Añade un controlador (vehículo, personaje, clima...): cualquier objeto con `physics_update!(c, dt, world)`."
add!(w::World, c) = (push!(w.controllers, c); c)
remove!(w::World, c) = filter!(x -> x !== c, w.controllers)

function physics_update! end

"Llama esto si añades/quitas colliders a un cuerpo que ya está en el mundo."
function refresh!(w::World, b::Body)
    for c in b.colliders
        if c.id < 0
            c.id = w.nextColliderId; w.nextColliderId += 1
            c.body = b
        end
    end
    update_world_inertia!(b)
    for c in b.colliders
        update_world!(c, b)
    end
    b.kind == STATIC ? (w.staticDirty = true) : (w.sapDirty = true)
    wake!(b)
end

"Llama esto si mueves o cambias un cuerpo ESTÁTICO."
function static_changed!(w::World, b::Body)
    update_world_inertia!(b)
    for c in b.colliders
        update_world!(c, b)
    end
    w.staticDirty = true
    wake_all!(w, isempty(b.colliders) ? AABB_INF : b.colliders[1].aabb)
end

function wake_all!(w::World, box::Union{Nothing,AABB} = nothing)
    for b in w.bodies
        b.kind == DYNAMIC || continue
        if box !== nothing && !isempty(b.colliders) && !overlaps(expanded(b.colliders[1].aabb, 0.5), box)
            continue
        end
        wake!(b)
    end
end

function rebuild_joint_pairs!(w::World)
    empty!(w.jointPairs)
    for j in w.joints
        (j.collideConnected || j.bodyB === nothing) && continue
        lo = min(j.bodyA.id, j.bodyB.id); hi = max(j.bodyA.id, j.bodyB.id)
        push!(w.jointPairs, pair_key(lo, hi))
    end
end

# ───────────────────────── Bucle principal ─────────────────────────

"Llama esto una vez por frame con el tiempo real transcurrido (segundos)."
function update!(w::World, deltaTime::Real)
    w.accumulator += min(Float64(deltaTime), 0.25)
    n = 0
    while w.accumulator >= w.fixedTimeStep && n < w.maxSubSteps
        step!(w, w.fixedTimeStep)
        w.accumulator -= w.fixedTimeStep
        n += 1
    end
    if n == w.maxSubSteps && w.accumulator > w.fixedTimeStep
        w.accumulator = 0.0   # evita la "espiral de la muerte"
    end
    alpha = w.accumulator / w.fixedTimeStep
    for b in w.bodies
        b.kind == STATIC && continue
        b.renderPosition = b.prevPosition + (b.position - b.prevPosition) * alpha
        b.renderOrientation = qslerp(b.prevOrientation, b.orientation, alpha)
    end
end

"Un paso de simulación de dt segundos."
function step!(w::World, dt::Float64)
    w.frame += 1
    w.time += dt

    for b in w.bodies
        b.kind == STATIC && continue
        b.prevPosition = b.position
        b.prevOrientation = b.orientation
    end

    # 1. Fuerzas externas
    for c in w.controllers
        physics_update!(c, dt, w)
    end
    apply_environment_forces!(w, dt)

    # (los controladores pueden añadir/quitar cuerpos: reconstruir aquí)
    w.staticDirty && rebuild_static_grid!(w)
    w.sapDirty && rebuild_sap!(w)

    # 2. Actualizar formas en mundo (solo lo que se mueve)
    for b in w.bodies
        (b.kind == STATIC || b.isSleeping) && continue
        for c in b.colliders
            update_world!(c, b)
        end
    end

    # 3. Colisiones
    detect_collisions!(w, dt)

    # 4. Integrar velocidades
    for b in w.bodies
        (b.kind == DYNAMIC && !b.isSleeping) || continue
        acc = w.gravity * b.gravityScale + b.force * b.invMass
        v = b.velocity + acc * dt
        wv = b.angularVelocity + (b.invInertiaWorld * b.torque) * dt
        v = v * (1 / (1 + dt * b.linearDamping))
        wv = wv * (1 / (1 + dt * b.angularDamping))
        ws = len2(wv)
        if ws > b.maxAngularSpeed^2
            wv = wv * (b.maxAngularSpeed / sqrt(ws))
        end
        b.lockRotation && (wv = CERO)
        b.velocity = v
        b.angularVelocity = wv
    end

    # 5. Resolver contactos y juntas
    solve!(w, dt)

    # 6. Integrar posiciones + sueño
    toRemove = Body[]
    for b in w.bodies
        (b.kind == STATIC || b.isSleeping) && continue
        b.position += b.velocity * dt
        if !b.lockRotation || b.kind == KINEMATIC
            b.orientation = qintegrate(b.orientation, b.angularVelocity, dt)
        end
        update_world_inertia!(b)
        b.force = CERO
        b.torque = CERO
        if b.kind == DYNAMIC
            if b.canSleep && len2(b.velocity) < w.sleepLinear^2 && len2(b.angularVelocity) < w.sleepAngular^2
                b.sleepTimer += dt
                b.sleepTimer > w.sleepTime && sleep!(b)
            else
                b.sleepTimer = 0.0
            end
            b.position.y < w.killY && push!(toRemove, b)
        end
    end
    for b in toRemove
        remove!(w, b)
    end

    # 7. Eventos de triggers
    fire_trigger_events!(w)
end

# ───────────────────────── Fuerzas del entorno ─────────────────────────

function apply_environment_forces!(w::World, dt::Float64)
    g = len(w.gravity)
    for b in w.bodies
        (b.kind == DYNAMIC && !b.isSleeping) || continue
        # Resistencia del aire cuadrática: F = ½ ρ Cd A |v| v  (con el viento LOCAL)
        if w.airDensity > 0 && b.frontalArea > 0
            vr = b.velocity - wind_at(w, b.position)
            sp = len(vr)
            if sp > 0.5
                k = 0.5 * w.airDensity * b.dragCoefficient * b.frontalArea * sp
                b.force -= vr * k
            end
        end
        # Flotación de Arquímedes por collider (con el agua LOCAL: ríos, lagos, charcos, mar)
        b.buoyancyScale > 0 || continue
        nc = length(b.colliders)
        for c in b.colliders
            c.isTrigger && continue
            wl, cur = water_at(w, c.wPos)
            bx = c.aabb
            bx.min.y >= wl && continue
            h = max(bx.max.y - bx.min.y, 1e-4)
            f = clamp((wl - bx.min.y) / h, 0.0, 1.0)
            vol = volume(c.shape) * f
            lift = w.waterDensity * g * vol * b.buoyancyScale
            cy = (bx.min.y + min(wl, bx.max.y)) * 0.5
            at = V3(c.wPos.x, cy, c.wPos.z)
            b.force += V3(0.0, lift, 0.0)
            b.torque += cross3(at - b.position, V3(0.0, lift, 0.0))
            # arrastre del agua (la corriente del río empuja)
            vRel = velocity_at(b, at) - cur
            dragF = vRel * (-w.waterDrag * f * b.mass / nc)
            b.force += dragF
            b.torque += cross3(at - b.position, dragF)
            b.angularVelocity = b.angularVelocity * (1 / (1 + dt * w.waterDrag * 0.5 * f))
            # lo que entra al agua se moja
            b.wetness = min(1.0, b.wetness + dt * 4 * f)
        end
    end
end

# ───────────────────────── Broadphase ─────────────────────────

@inline cell_key(x::Int, y::Int, z::Int) =
    ((Int64(x) & Int64(0x1FFFFF)) << 42) | ((Int64(y) & Int64(0x1FFFFF)) << 21) | (Int64(z) & Int64(0x1FFFFF))

@inline function cell_range(w::World, box::AABB)
    inv = 1 / w.cellSize
    lo = (floor(Int, box.min.x * inv), floor(Int, box.min.y * inv), floor(Int, box.min.z * inv))
    hi = (floor(Int, box.max.x * inv), floor(Int, box.max.y * inv), floor(Int, box.max.z * inv))
    return lo, hi
end

function rebuild_static_grid!(w::World)
    empty!(w.staticGrid)
    empty!(w.bigStatics)
    bigLimit = w.cellSize * 16
    for b in w.bodies
        b.kind == STATIC || continue
        for c in b.colliders
            if c.shape.kind == PLANE
                push!(w.bigStatics, c); continue
            end
            size = c.aabb.max - c.aabb.min
            if size.x > bigLimit || size.y > bigLimit || size.z > bigLimit
                push!(w.bigStatics, c); continue
            end
            lo, hi = cell_range(w, c.aabb)
            for x in lo[1]:hi[1], y in lo[2]:hi[2], z in lo[3]:hi[3]
                push!(get!(Vector{Collider{Body}}, w.staticGrid, cell_key(x, y, z)), c)
            end
        end
    end
    w.staticDirty = false
end

function rebuild_sap!(w::World)
    empty!(w.sapList)
    for b in w.bodies
        b.kind == STATIC || append!(w.sapList, b.colliders)
    end
    w.sapDirty = false
end

"Recorre los estáticos que tocan `box`, sin duplicados."
function for_each_static(f::F, w::World, box::AABB) where {F}
    w.queryCounter += 1
    stamp = w.queryCounter
    lo, hi = cell_range(w, box)
    cells = Float64(hi[1] - lo[1] + 1) * Float64(hi[2] - lo[2] + 1) * Float64(hi[3] - lo[3] + 1)
    if cells > 512
        # objeto gigante: más barato recorrer la lista
        for b in w.bodies
            b.kind == STATIC || continue
            for c in b.colliders
                if c.qStamp != stamp && overlaps(c.aabb, box)
                    c.qStamp = stamp
                    f(c)
                end
            end
        end
    else
        for x in lo[1]:hi[1], y in lo[2]:hi[2], z in lo[3]:hi[3]
            list = get(w.staticGrid, cell_key(x, y, z), nothing)
            list === nothing && continue
            for c in list
                c.qStamp == stamp && continue
                c.qStamp = stamp
                overlaps(c.aabb, box) && f(c)
            end
        end
    end
    for c in w.bigStatics
        c.qStamp == stamp && continue
        c.qStamp = stamp
        f(c)
    end
end

function detect_collisions!(w::World, dt::Float64)
    empty!(w.active)
    empty!(w.triggerNow)

    # AABB barridos (CCD especulativo)
    for c in w.sapList
        b = c.body
        b.isSleeping && continue
        c.aabb = expanded(swept(c.aabb, b.velocity * dt), w.speculativeMargin)
    end
    # Ordenación por inserción (casi O(n): el orden cambia poco entre frames)
    L = w.sapList
    n = length(L)
    for i in 2:n
        item = L[i]
        key = item.aabb.min.x
        j = i - 1
        while j >= 1 && L[j].aabb.min.x > key
            L[j + 1] = L[j]
            j -= 1
        end
        L[j + 1] = item
    end
    # Barrido
    for i in 1:n
        a = L[i]
        maxX = a.aabb.max.x
        j = i + 1
        while j <= n
            b = L[j]
            b.aabb.min.x > maxX && break
            overlaps(a.aabb, b.aabb) && narrow!(w, a, b, dt)
            j += 1
        end
        body = a.body
        if body.kind == DYNAMIC && !body.isSleeping
            for_each_static(w, a.aabb) do s
                narrow!(w, a, s, dt)
            end
            (w.terrain !== nothing && !a.isTrigger) && narrow_terrain!(w, a, dt)
        end
    end
    # Tirar contactos viejos
    if length(w.manifolds) > length(w.active)
        fr = w.frame
        filter!(kv -> kv.second.stamp == fr, w.manifolds)
    end
    w.contactCount = 0
    for m in w.active
        w.contactCount += length(m.points)
    end
end

@inline function is_active(b::Body)
    b.kind == DYNAMIC && return !b.isSleeping
    b.kind == KINEMATIC && return len2(b.velocity) > 1e-6 || len2(b.angularVelocity) > 1e-6
    return false
end

function narrow!(w::World, c1::Collider{Body}, c2::Collider{Body}, dt::Float64)
    a, b = c1.id < c2.id ? (c1, c2) : (c2, c1)
    A = a.body; B = b.body
    A === B && return
    aAct = is_active(A); bAct = is_active(B)
    (!aAct && !bAct) && return
    (A.kind != DYNAMIC && B.kind != DYNAMIC) && return
    ((A.group & B.mask) == 0 || (B.group & A.mask) == 0) && return
    if !isempty(w.jointPairs)
        lo = min(A.id, B.id); hi = max(A.id, B.id)
        pair_key(lo, hi) in w.jointPairs && return
    end
    # margen especulativo según velocidad relativa
    rel = len(B.velocity - A.velocity) * dt
    cap = (A.bullet || B.bullet) ? 50.0 : 1.0
    margin = w.speculativeMargin + min(rel, cap)

    empty!(w.scratch)
    collide!(w.scratch, a, b, margin)
    isempty(w.scratch) && return

    if a.isTrigger || b.isTrigger
        touching = any(c -> c.d > 0, w.scratch)
        if touching
            w.triggerNow[pair_key(a.id, b.id)] = a.isTrigger ? (A, B) : (B, A)
        end
        return
    end

    # despertar al que duerme si el otro se mueve de verdad
    thr = w.sleepLinear^2 * 4
    (A.isSleeping && bAct && len2(B.velocity - A.velocity) > thr) && wake!(A)
    (B.isSleeping && aAct && len2(A.velocity - B.velocity) > thr) && wake!(B)
    (A.isSleeping && B.kind == KINEMATIC) && wake!(A)
    (B.isSleeping && A.kind == KINEMATIC) && wake!(B)

    store_manifold!(w, a, b, pair_key(a.id, b.id))
end

function narrow_terrain!(w::World, c::Collider{Body}, dt::Float64)
    margin = w.speculativeMargin + min(len(c.body.velocity) * dt, c.body.bullet ? 50.0 : 1.0)
    empty!(w.scratch)
    terrain_contacts!(w.scratch, c, w.terrain, margin)
    isempty(w.scratch) && return
    # el material depende del sitio: roca, hierba, barro, nieve, hielo, charco...
    w.terrainCollider.material = terrain_material_at(w, w.scratch[1].p)
    store_manifold!(w, c, w.terrainCollider, pair_key(c.id, 0))
end

function store_manifold!(w::World, a::Collider{Body}, b::Collider{Body}, key::UInt64)
    m = get(w.manifolds, key, nothing)
    if m === nothing
        m = Manifold(a, b)
        w.manifolds[key] = m
    else
        m.isNew = m.stamp < w.frame - 1
        update_material!(m)
    end
    A = a.body; B = b.body
    RA = transpose3(A.rotMatrix); RB = transpose3(B.rotMatrix)
    pts = Vector{ManifoldPoint}(undef, length(w.scratch))
    for (k, c) in enumerate(w.scratch)
        la = RA * (c.p - A.position)
        lb = RB * (c.p - B.position)
        jn = 0.0; jt1 = 0.0; jt2 = 0.0
        # warm starting: heredar impulsos del punto más cercano del frame anterior
        bestD = 0.0025
        for o in m.points
            dd = len2(o.localA - la)
            if dd < bestD
                bestD = dd
                jn = o.jn; jt1 = o.jt1; jt2 = o.jt2
            end
        end
        pts[k] = ManifoldPoint(la, lb, c.p, c.n, c.d, jn, jt1, jt2)
    end
    m.points = pts
    m.stamp = w.frame
    push!(w.active, m)
end

function fire_trigger_events!(w::World)
    if w.onTrigger === nothing
        w.triggerPrev = copy(w.triggerNow)
        return
    end
    for (k, v) in w.triggerNow
        haskey(w.triggerPrev, k) || w.onTrigger(v[1], v[2], :enter)
    end
    for (k, v) in w.triggerPrev
        haskey(w.triggerNow, k) || w.onTrigger(v[1], v[2], :exit)
    end
    w.triggerPrev = copy(w.triggerNow)
end

"Área aproximada de la huella de un collider sobre el suelo (para la presión)."
function contact_area(c::Collider)
    s = c.shape
    if s.kind == SPHERE || s.kind == CAPSULE
        return max(π * (0.3 * s.radius)^2, 0.005)
    elseif s.kind == BOX
        h = sort([s.half.x, s.half.y, s.half.z])
        return max(4 * h[2] * h[3] * 0.25, 0.01)
    end
    return 1.0
end

# ───────────────────────── Solver ─────────────────────────

function solve!(w::World, dt::Float64)
    invDt = 1 / dt
    sb = w.sb; cc = w.cc; rc = w.rc
    # Cuerpos del solver: índice 1 = mundo estático
    empty!(sb)
    push!(sb, SolverBody(CERO, CERO, 0.0, M3_ZERO, CERO))
    for b in w.bodies
        if b.kind == STATIC
            b.solverIndex = 1
            continue
        end
        b.solverIndex = length(sb) + 1
        awake = b.kind == DYNAMIC && !b.isSleeping
        push!(sb, SolverBody(b.isSleeping ? CERO : b.velocity,
                             b.isSleeping ? CERO : b.angularVelocity,
                             awake ? b.invMass : 0.0,
                             awake ? b.invInertiaWorld : M3_ZERO,
                             b.position))
    end
    w.terrainBody.solverIndex = 1

    # Preparar contactos
    empty!(cc); empty!(rc)
    for (mi, m) in enumerate(w.active)
        ia = m.a.body.solverIndex; ib = m.b.body.solverIndex
        A = sb[ia]; B = sb[ib]
        (A.im == 0 && B.im == 0) && continue
        first = length(cc) + 1
        for (pidx, pt) in enumerate(m.points)
            n = pt.n
            rA = pt.p - A.p
            rB = pt.p - B.p
            rnA = cross3(rA, n); rnB = cross3(rB, n)
            kN = A.im + B.im + dot3(rnA, A.iI * rnA) + dot3(rnB, B.iI * rnB)
            t1, t2 = basis(n)
            r1A = cross3(rA, t1); r1B = cross3(rB, t1)
            r2A = cross3(rA, t2); r2B = cross3(rB, t2)
            k1 = A.im + B.im + dot3(r1A, A.iI * r1A) + dot3(r1B, B.iI * r1B)
            k2 = A.im + B.im + dot3(r2A, A.iI * r2A) + dot3(r2B, B.iI * r2B)
            vrel = B.v + cross3(B.w, rB) - A.v - cross3(A.w, rA)
            vn = dot3(vrel, n)
            if pt.d > 0
                target = min(w.baumgarte * max(pt.d - w.slop, 0.0) * invDt, w.maxCorrectionSpeed)
            else
                target = pt.d * invDt      # contacto especulativo: se acerca justo hasta tocar
            end
            if vn < -w.restitutionThreshold && vn * dt <= pt.d + w.slop && m.restitution > 0
                target = max(target, -m.restitution * vn)
            end
            push!(cc, ContactC(ia, ib, rA, rB, n, t1, t2,
                               kN > 0 ? 1 / kN : 0.0, k1 > 0 ? 1 / k1 : 0.0, k2 > 0 ? 1 / k2 : 0.0,
                               target, pt.jn, pt.jt1, pt.jt2, m.friction, mi, pidx))
        end
        if m.rolling > 0
            K = A.iI + B.iI
            if abs(det3(K)) > 1e-12
                push!(rc, RollC(ia, ib, inv3(K), first, length(cc) - first + 1, m.rolling, CERO))
            end
        end
    end

    # Juntas
    for j in w.joints
        (j.enabled && !j.isBroken) && prepare!(j, sb, dt)
    end

    # Warm starting
    for c in cc
        P = c.n * c.jn + c.t1 * c.jt1 + c.t2 * c.jt2
        apply_linear!(sb, c.a, c.b, c.rA, c.rB, P)
    end
    for j in w.joints
        (j.enabled && !j.isBroken) && warm_start!(j, sb)
    end

    # Iteraciones
    for _ in 1:w.solverIterations
        for j in w.joints
            (j.enabled && !j.isBroken) && solve!(j, sb)
        end
        for i in eachindex(cc)
            c = cc[i]
            A = sb[c.a]; B = sb[c.b]
            Av = A.v; Aw = A.w; Bv = B.v; Bw = B.w
            # Fricción (antes que la normal: más estable en pilas)
            maxF = c.mu * c.jn
            vr = Bv + cross3(Bw, c.rB) - Av - cross3(Aw, c.rA)
            l1 = -dot3(vr, c.t1) * c.mT1
            n1 = clamp(c.jt1 + l1, -maxF, maxF)
            l1 = n1 - c.jt1
            l2 = -dot3(vr, c.t2) * c.mT2
            n2 = clamp(c.jt2 + l2, -maxF, maxF)
            l2 = n2 - c.jt2
            P = c.t1 * l1 + c.t2 * l2
            Av -= P * A.im; Aw -= A.iI * cross3(c.rA, P)
            Bv += P * B.im; Bw += B.iI * cross3(c.rB, P)
            # Normal
            vr = Bv + cross3(Bw, c.rB) - Av - cross3(Aw, c.rA)
            vn = dot3(vr, c.n)
            ln = (c.target - vn) * c.mN
            nn = max(c.jn + ln, 0.0)
            ln = nn - c.jn
            P = c.n * ln
            Av -= P * A.im; Aw -= A.iI * cross3(c.rA, P)
            Bv += P * B.im; Bw += B.iI * cross3(c.rB, P)
            sb[c.a] = SolverBody(Av, Aw, A.im, A.iI, A.p)
            sb[c.b] = SolverBody(Bv, Bw, B.im, B.iI, B.p)
            cc[i] = with_j(c, nn, n1, n2)
        end
        # Fricción de rodadura
        for i in eachindex(rc)
            r = rc[i]
            sumN = 0.0
            for k in r.first:(r.first + r.count - 1)
                sumN += cc[k].jn
            end
            maxJ = r.coef * sumN
            relW = sb[r.b].w - sb[r.a].w
            nj = r.j - r.K * relW
            l = len(nj)
            if l > maxJ && l > 0
                nj = nj * (maxJ / l)
            end
            d = nj - r.j
            rc[i] = RollC(r.a, r.b, r.K, r.first, r.count, r.coef, nj)
            sa = sb[r.a]; set_vw!(sb, r.a, sa.v, sa.w - sa.iI * d)
            sbb = sb[r.b]; set_vw!(sb, r.b, sbb.v, sbb.w + sbb.iI * d)
        end
    end

    # Guardar resultados
    for b in w.bodies
        (b.kind == DYNAMIC && !b.isSleeping) || continue
        s = sb[b.solverIndex]
        b.velocity = s.v
        b.angularVelocity = s.w
    end
    for c in cc
        m = w.active[c.mi]
        p = m.points[c.pi]
        m.points[c.pi] = ManifoldPoint(p.localA, p.localB, p.p, p.n, p.d, c.jn, c.jt1, c.jt2)
    end
    for j in w.joints
        (j.enabled && !j.isBroken) && check_break!(j, dt)
    end

    # Eventos de contacto + detección de suelo + cargas sobre el terreno
    for b in w.bodies
        (b.kind == DYNAMIC && !b.isSleeping) && (b.groundContactNormal = nothing)
    end
    for m in w.active
        A = m.a.body; B = m.b.body
        total = 0.0
        pSum = CERO
        nAvg = CERO
        for p in m.points
            total += p.jn; pSum += p.p; nAvg += p.n
            (-p.n.y > 0.6 && p.d > -0.02) && (A.groundContactNormal = -p.n)
            (p.n.y > 0.6 && p.d > -0.02) && (B.groundContactNormal = p.n)
        end
        np = length(m.points)
        if w.collectTerrainLoads && B === w.terrainBody && total > 0 && np > 0
            length(w.terrainLoads) > 50_000 && empty!(w.terrainLoads)
            push!(w.terrainLoads, TerrainLoad(pSum / np, total / dt, contact_area(m.a), dt, A, 0.0))
        end
        if m.isNew && total > 0 && np > 0
            m.isNew = false
            pt = pSum / np
            nn = normalize3(nAvg)
            infoA = ContactInfo(pt, nn, total, B)
            infoB = ContactInfo(pt, -nn, total, A)
            A.onCollision === nothing || A.onCollision(A, infoA)
            B.onCollision === nothing || B.onCollision(B, infoB)
            w.onContact === nothing || w.onContact(A, B, infoA)
        end
    end
end

# ───────────────────────── Consultas ─────────────────────────

"Lanza un rayo. Devuelve el primer impacto (RayHit) o `nothing`."
function raycast(w::World, o::V3, direction::V3; maxDistance::Real = 1000.0, mask::UInt32 = 0xffffffff,
                 ignore::Union{Nothing,Body} = nothing, includeTriggers::Bool = false)
    d = normalize3(direction)
    inv = V3(1 / (abs(d.x) > 1e-9 ? d.x : 1e-9), 1 / (abs(d.y) > 1e-9 ? d.y : 1e-9), 1 / (abs(d.z) > 1e-9 ? d.z : 1e-9))
    bestT = Float64(maxDistance)
    best = nothing
    test = function (c::Collider{Body})
        (c.isTrigger && !includeTriggers) && return
        b = c.body
        (b === ignore || (b.group & mask) == 0) && return
        if c.shape.kind != PLANE
            ray_aabb(c.aabb, o, inv, bestT) || return
        end
        hit = ray_collider(o, d, bestT, c)
        if hit !== nothing && hit[1] < bestT
            bestT = hit[1]
            best = RayHit(b, c, o + d * hit[1], hit[2], hit[1])
        end
    end
    for c in w.sapList
        test(c)
    end
    # estáticos: recorremos la rejilla a lo largo del rayo por tramos
    t0 = 0.0
    seg = w.cellSize
    while t0 < bestT
        t1 = min(t0 + seg, bestT)
        p0 = o + d * t0; p1 = o + d * t1
        for_each_static(test, w, AABB(vmin(p0, p1), vmax(p0, p1)))
        t0 = t1
    end
    if w.terrain !== nothing
        hit = ray_terrain(o, d, bestT, w.terrain)
        if hit !== nothing && hit[1] < bestT
            bestT = hit[1]
            best = RayHit(w.terrainBody, nothing, o + d * hit[1], hit[2], hit[1])
        end
    end
    return best
end

"Cuerpos cuyo volumen toca una esfera."
function query_bodies(w::World, center::V3, radius::Real; includeStatic::Bool = false)
    result = Body[]
    seen = Set{Int}()
    box = AABB(center - V3(radius), center + V3(radius))
    probe = Collider(SphereShape(radius))
    probe.wPos = center
    tmp = ContactOut[]
    check = function (c::Collider{Body})
        (c.body.id in seen || !overlaps(c.aabb, box)) && return
        empty!(tmp)
        collide!(tmp, probe, c, 0.0)
        if !isempty(tmp)
            push!(seen, c.body.id)
            push!(result, c.body)
        end
    end
    for c in w.sapList
        check(c)
    end
    includeStatic && for_each_static(check, w, box)
    return result
end

"Explosión: empuja con impulso que decae con la distancia."
function explosion!(w::World, center::V3, radius::Real, impulse::Real; upwardBias::Real = 0.3)
    for b in query_bodies(w, center, radius)
        b.kind == DYNAMIC || continue
        d = b.position - center
        dist = max(len(d), 0.1)
        fall = 1 - min(dist / radius, 1.0)
        dir = d / dist
        dir = V3(dir.x, dir.y + upwardBias, dir.z)
        j = normalize3(dir) * (impulse * fall)
        # un poco por debajo del centro de masa para que gire (se ve más real)
        apply_impulse!(b, j, b.position - d * 0.1)
    end
end
