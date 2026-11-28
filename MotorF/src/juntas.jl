# juntas.jl — Motor de física F (4/12)
# Juntas: rótula, bisagra (límites y motor), soldadura, distancia/cuerda/muelle.
# Todas se pueden romper (breakForce) — útil para puertas, remolques, puentes...

"Cuerpo tal como lo ve el solver (índice 1 = mundo estático)."
struct SolverBody
    v::V3
    w::V3
    im::Float64
    iI::M3
    p::V3
end

@inline function set_vw!(s::Vector{SolverBody}, i::Int, v::V3, w::V3)
    b = s[i]
    s[i] = SolverBody(v, w, b.im, b.iI, b.p)
end

@inline function apply_linear!(s::Vector{SolverBody}, a::Int, b::Int, rA::V3, rB::V3, P::V3)
    A = s[a]
    set_vw!(s, a, A.v - P * A.im, A.w - A.iI * cross3(rA, P))
    B = s[b]
    set_vw!(s, b, B.v + P * B.im, B.w + B.iI * cross3(rB, P))
end

@inline function apply_angular!(s::Vector{SolverBody}, a::Int, b::Int, L::V3)
    A = s[a]
    set_vw!(s, a, A.v, A.w - A.iI * L)
    B = s[b]
    set_vw!(s, b, B.v, B.w + B.iI * L)
end

"Matriz de masa efectiva de un punto (3x3)."
function point_mass(A::SolverBody, B::SolverBody, rA::V3, rB::V3)
    sA = skew(rA); sB = skew(rB)
    K = M3diag(V3(A.im + B.im)) - sA * A.iI * sA - sB * B.iI * sB
    abs(det3(K)) < 1e-12 && return M3_ZERO
    return inv3(K)
end

abstract type Joint end

# Todas las juntas tienen los campos: bodyA, bodyB, collideConnected, enabled, breakForce,
# isBroken, onBreak, ia, ib, appliedImpulse.

function init_joint!(j::Joint, a::Body, b::Union{Nothing,Body})
    j.bodyA = a; j.bodyB = b
    j.collideConnected = false; j.enabled = true; j.breakForce = Inf
    j.isBroken = false; j.onBreak = nothing
    j.ia = 1; j.ib = 1; j.appliedImpulse = 0.0
    return j
end

@inline jpos(b::Union{Nothing,Body}) = b === nothing ? CERO : b.position
@inline jrot(b::Union{Nothing,Body}) = b === nothing ? M3_ID : b.rotMatrix
@inline jori(b::Union{Nothing,Body}) = b === nothing ? Q_ID : b.orientation

function prepare_base!(j::Joint)
    j.ia = j.bodyA.solverIndex
    j.ib = j.bodyB === nothing ? 1 : j.bodyB.solverIndex
    j.bodyA.kind == STATIC && (j.ia = 1)
end

function check_break!(j::Joint, dt::Float64)
    if isfinite(j.breakForce) && j.appliedImpulse / dt > j.breakForce
        j.isBroken = true
        wake!(j.bodyA)
        j.bodyB === nothing || wake!(j.bodyB)
        j.onBreak === nothing || j.onBreak(j)
    end
end

# ───────────────────────── Rótula ─────────────────────────

mutable struct BallJoint <: Joint
    bodyA::Body
    bodyB::Union{Nothing,Body}       # nothing = anclada al mundo
    collideConnected::Bool
    enabled::Bool
    breakForce::Float64
    isBroken::Bool
    onBreak::Any
    ia::Int
    ib::Int
    appliedImpulse::Float64
    localA::V3
    localB::V3
    softness::Float64
    rA::V3
    rB::V3
    M::M3
    bias::V3
    acc::V3
    function BallJoint(a::Body, b::Union{Nothing,Body}, anchor::V3)
        j = new()
        init_joint!(j, a, b)
        j.localA = transpose3(a.rotMatrix) * (anchor - a.position)
        j.localB = transpose3(jrot(b)) * (anchor - jpos(b))
        j.softness = 0.2
        j.rA = CERO; j.rB = CERO; j.M = M3_ZERO; j.bias = CERO; j.acc = CERO
        return j
    end
end
BallJoint(a::Body, b::Union{Nothing,Body}; anchor::V3) = BallJoint(a, b, anchor)

function prepare!(j::BallJoint, s::Vector{SolverBody}, dt::Float64)
    prepare_base!(j)
    j.rA = j.bodyA.rotMatrix * j.localA
    j.rB = jrot(j.bodyB) * j.localB
    j.M = point_mass(s[j.ia], s[j.ib], j.rA, j.rB)
    err = (jpos(j.bodyB) + j.rB) - (j.bodyA.position + j.rA)
    j.bias = err * (-j.softness / dt)
end
warm_start!(j::BallJoint, s::Vector{SolverBody}) = apply_linear!(s, j.ia, j.ib, j.rA, j.rB, j.acc)
function solve!(j::BallJoint, s::Vector{SolverBody})
    A = s[j.ia]; B = s[j.ib]
    cdot = B.v + cross3(B.w, j.rB) - A.v - cross3(A.w, j.rA)
    l = j.M * (j.bias - cdot)
    j.acc += l
    j.appliedImpulse = len(j.acc)
    apply_linear!(s, j.ia, j.ib, j.rA, j.rB, l)
end

# ───────────────────────── Bisagra ─────────────────────────

mutable struct HingeJoint <: Joint
    bodyA::Body
    bodyB::Union{Nothing,Body}       # nothing = anclada al mundo
    collideConnected::Bool
    enabled::Bool
    breakForce::Float64
    isBroken::Bool
    onBreak::Any
    ia::Int
    ib::Int
    appliedImpulse::Float64
    ball::BallJoint
    axisA::V3
    axisB::V3
    refA::V3
    refB::V3
    lowerLimit::Union{Nothing,Float64}
    upperLimit::Union{Nothing,Float64}
    motorEnabled::Bool
    motorSpeed::Float64        # rad/s
    maxMotorTorque::Float64    # N·m
    friction::Float64          # N·m (puertas que no se mueven solas)
    b1::V3; b2::V3; ax::V3
    m1::Float64; m2::Float64; mAx::Float64
    bias1::Float64; bias2::Float64
    j1::Float64; j2::Float64; jMotor::Float64; jLimit::Float64; jFric::Float64
    limitBias::Float64
    limitState::Int
    dt::Float64
    function HingeJoint(a::Body, b::Union{Nothing,Body}, anchor::V3, axis::V3)
        j = new()
        init_joint!(j, a, b)
        j.ball = BallJoint(a, b, anchor)
        n = normalize3(axis)
        j.axisA = transpose3(a.rotMatrix) * n
        j.axisB = transpose3(jrot(b)) * n
        t, _ = basis(n)
        j.refA = transpose3(a.rotMatrix) * t
        j.refB = transpose3(jrot(b)) * t
        j.lowerLimit = nothing; j.upperLimit = nothing
        j.motorEnabled = false; j.motorSpeed = 0.0; j.maxMotorTorque = 100.0; j.friction = 0.0
        j.b1 = CERO; j.b2 = CERO; j.ax = n
        j.m1 = 0.0; j.m2 = 0.0; j.mAx = 0.0; j.bias1 = 0.0; j.bias2 = 0.0
        j.j1 = 0.0; j.j2 = 0.0; j.jMotor = 0.0; j.jLimit = 0.0; j.jFric = 0.0
        j.limitBias = 0.0; j.limitState = 0; j.dt = 1 / 120
        return j
    end
end
HingeJoint(a::Body, b::Union{Nothing,Body}; anchor::V3, axis::V3) = HingeJoint(a, b, anchor, axis)

"Ángulo actual de B respecto a A (radianes)."
function hinge_angle(j::HingeJoint)
    aw = j.bodyA.rotMatrix * j.axisA
    ra = j.bodyA.rotMatrix * j.refA
    rb = jrot(j.bodyB) * j.refB
    return atan(dot3(cross3(ra, rb), aw), dot3(ra, rb))
end

function prepare!(j::HingeJoint, s::Vector{SolverBody}, dt::Float64)
    prepare_base!(j)
    j.dt = dt
    prepare!(j.ball, s, dt)
    aw = j.bodyA.rotMatrix * j.axisA
    bw = jrot(j.bodyB) * j.axisB
    j.ax = aw
    j.b1, j.b2 = basis(aw)
    I = s[j.ia].iI + s[j.ib].iI
    k1 = dot3(j.b1, I * j.b1); k2 = dot3(j.b2, I * j.b2); kA = dot3(aw, I * aw)
    j.m1 = k1 > 0 ? 1 / k1 : 0.0
    j.m2 = k2 > 0 ? 1 / k2 : 0.0
    j.mAx = kA > 0 ? 1 / kA : 0.0
    err = cross3(aw, bw)
    j.bias1 = -0.2 / dt * dot3(err, j.b1)
    j.bias2 = -0.2 / dt * dot3(err, j.b2)
    j.j1 = 0.0; j.j2 = 0.0
    j.limitState = 0
    ang = hinge_angle(j)
    if j.lowerLimit !== nothing && ang <= j.lowerLimit
        j.limitState = -1; j.limitBias = (j.lowerLimit - ang) * 0.2 / dt
    end
    if j.upperLimit !== nothing && ang >= j.upperLimit
        j.limitState = 1; j.limitBias = (j.upperLimit - ang) * 0.2 / dt
    end
    j.limitState == 0 && (j.jLimit = 0.0)
    j.motorEnabled || (j.jMotor = 0.0)
end

function warm_start!(j::HingeJoint, s::Vector{SolverBody})
    warm_start!(j.ball, s)
    apply_angular!(s, j.ia, j.ib, j.ax * (j.jMotor + j.jLimit))
end

function solve!(j::HingeJoint, s::Vector{SolverBody})
    solve!(j.ball, s)
    # mantener ejes alineados
    rel = s[j.ib].w - s[j.ia].w
    l1 = (j.bias1 - dot3(rel, j.b1)) * j.m1
    l2 = (j.bias2 - dot3(rel, j.b2)) * j.m2
    j.j1 += l1; j.j2 += l2
    apply_angular!(s, j.ia, j.ib, j.b1 * l1 + j.b2 * l2)
    # motor
    if j.motorEnabled
        rel = s[j.ib].w - s[j.ia].w
        lm = (j.motorSpeed - dot3(rel, j.ax)) * j.mAx
        maxJ = j.maxMotorTorque * j.dt
        nj = clamp(j.jMotor + lm, -maxJ, maxJ)
        lm = nj - j.jMotor; j.jMotor = nj
        apply_angular!(s, j.ia, j.ib, j.ax * lm)
    elseif j.friction > 0
        rel = s[j.ib].w - s[j.ia].w
        lf = -dot3(rel, j.ax) * j.mAx
        maxJ = j.friction * j.dt
        nj = clamp(j.jFric + lf, -maxJ, maxJ)
        lf = nj - j.jFric; j.jFric = nj
        apply_angular!(s, j.ia, j.ib, j.ax * lf)
    end
    # límites
    if j.limitState != 0
        rel = s[j.ib].w - s[j.ia].w
        ll = (j.limitBias - dot3(rel, j.ax)) * j.mAx
        old = j.jLimit
        j.jLimit = j.limitState < 0 ? max(j.jLimit + ll, 0.0) : min(j.jLimit + ll, 0.0)
        ll = j.jLimit - old
        apply_angular!(s, j.ia, j.ib, j.ax * ll)
    end
    j.appliedImpulse = max(j.ball.appliedImpulse, sqrt(j.j1^2 + j.j2^2))
end

# ───────────────────────── Soldadura ─────────────────────────

mutable struct FixedJoint <: Joint
    bodyA::Body
    bodyB::Union{Nothing,Body}       # nothing = anclada al mundo
    collideConnected::Bool
    enabled::Bool
    breakForce::Float64
    isBroken::Bool
    onBreak::Any
    ia::Int
    ib::Int
    appliedImpulse::Float64
    ball::BallJoint
    relQ::Q
    M::M3
    bias::V3
    acc::V3
    function FixedJoint(a::Body, b::Union{Nothing,Body}, anchor::Union{Nothing,V3} = nothing)
        j = new()
        init_joint!(j, a, b)
        anc = anchor === nothing ? (a.position + (b === nothing ? a.position : b.position)) * 0.5 : anchor
        j.ball = BallJoint(a, b, anc)
        j.relQ = qconj(a.orientation) * jori(b)
        j.M = M3_ZERO; j.bias = CERO; j.acc = CERO
        return j
    end
end

function prepare!(j::FixedJoint, s::Vector{SolverBody}, dt::Float64)
    prepare_base!(j)
    prepare!(j.ball, s, dt)
    I = s[j.ia].iI + s[j.ib].iI
    j.M = abs(det3(I)) > 1e-12 ? inv3(I) : M3_ZERO
    qe = jori(j.bodyB) * qconj(j.bodyA.orientation * j.relQ)
    if qe.w < 0
        qe = Q(-qe.w, -qe.x, -qe.y, -qe.z)
    end
    j.bias = qimag(qe) * (-2 * 0.2 / dt)
end
function warm_start!(j::FixedJoint, s::Vector{SolverBody})
    warm_start!(j.ball, s)
    apply_angular!(s, j.ia, j.ib, j.acc)
end
function solve!(j::FixedJoint, s::Vector{SolverBody})
    solve!(j.ball, s)
    rel = s[j.ib].w - s[j.ia].w
    l = j.M * (j.bias - rel)
    j.acc += l
    apply_angular!(s, j.ia, j.ib, l)
    j.appliedImpulse = max(j.ball.appliedImpulse, len(j.acc))
end

# ───────────────────────── Distancia / cuerda / muelle ─────────────────────────

mutable struct DistanceJoint <: Joint
    bodyA::Body
    bodyB::Union{Nothing,Body}       # nothing = anclada al mundo
    collideConnected::Bool
    enabled::Bool
    breakForce::Float64
    isBroken::Bool
    onBreak::Any
    ia::Int
    ib::Int
    appliedImpulse::Float64
    localA::V3
    localB::V3
    restLength::Float64
    isRope::Bool              # cuerda: solo tira, no empuja
    frequency::Float64        # Hz (0 = rígido). 1-5 Hz = muelle / suspensión
    dampingRatio::Float64
    rA::V3; rB::V3; n::V3
    mass::Float64; bias::Float64; gamma::Float64; acc::Float64
    active::Bool
    function DistanceJoint(a::Body, b::Union{Nothing,Body}, anchorA::V3, anchorB::V3, length::Union{Nothing,Float64} = nothing)
        j = new()
        init_joint!(j, a, b)
        j.localA = transpose3(a.rotMatrix) * (anchorA - a.position)
        j.localB = transpose3(jrot(b)) * (anchorB - jpos(b))
        j.restLength = length === nothing ? len(anchorB - anchorA) : length
        j.isRope = false; j.frequency = 0.0; j.dampingRatio = 0.5
        j.rA = CERO; j.rB = CERO; j.n = ARRIBA
        j.mass = 0.0; j.bias = 0.0; j.gamma = 0.0; j.acc = 0.0; j.active = true
        return j
    end
end

function prepare!(j::DistanceJoint, s::Vector{SolverBody}, dt::Float64)
    prepare_base!(j)
    j.rA = j.bodyA.rotMatrix * j.localA
    j.rB = jrot(j.bodyB) * j.localB
    d = (jpos(j.bodyB) + j.rB) - (j.bodyA.position + j.rA)
    l = len(d)
    j.n = l > 1e-6 ? d / l : ARRIBA
    C = l - j.restLength
    j.active = !(j.isRope && C <= 0)
    if !j.active
        j.acc = 0.0
        return
    end
    A = s[j.ia]; B = s[j.ib]
    rnA = cross3(j.rA, j.n); rnB = cross3(j.rB, j.n)
    k = A.im + B.im + dot3(rnA, A.iI * rnA) + dot3(rnB, B.iI * rnB)
    if j.frequency > 0 && k > 0
        m = 1 / k
        omega = 2π * j.frequency
        dc = 2 * m * j.dampingRatio * omega
        kk = m * omega * omega
        g = dt * (dc + dt * kk)
        j.gamma = g > 0 ? 1 / g : 0.0
        j.bias = C * dt * kk * j.gamma
        k += j.gamma
    else
        j.gamma = 0.0
        j.bias = C * 0.2 / dt
    end
    j.mass = k > 0 ? 1 / k : 0.0
end
warm_start!(j::DistanceJoint, s::Vector{SolverBody}) =
    j.active && apply_linear!(s, j.ia, j.ib, j.rA, j.rB, j.n * j.acc)
function solve!(j::DistanceJoint, s::Vector{SolverBody})
    j.active || return
    A = s[j.ia]; B = s[j.ib]
    cdot = dot3(B.v + cross3(B.w, j.rB) - A.v - cross3(A.w, j.rA), j.n)
    l = -j.mass * (cdot + j.bias + j.gamma * j.acc)
    old = j.acc
    j.acc += l
    j.isRope && (j.acc = min(j.acc, 0.0))
    l = j.acc - old
    j.appliedImpulse = abs(j.acc)
    apply_linear!(s, j.ia, j.ib, j.rA, j.rB, j.n * l)
end
