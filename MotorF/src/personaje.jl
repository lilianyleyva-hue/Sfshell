# personaje.jl — Motor de física F (7/12)
# Personaje que camina: cápsula física que empuja cosas, sube rampas, salta, no se vuelca
# y se queda sobre plataformas que se mueven. En barro/nieve deja huellas (las pone el clima),
# en hielo resbala y en el agua flota y la corriente lo arrastra.

mutable struct Character
    body::Body
    radius::Float64
    height::Float64
    # Control
    moveInput::V3        # dirección deseada (x, z) en mundo, longitud 0..1
    wantsJump::Bool
    isRunning::Bool
    # Parámetros
    walkSpeed::Float64
    runSpeed::Float64
    groundAcceleration::Float64
    airAcceleration::Float64
    jumpSpeed::Float64
    maxSlope::Float64    # cos del ángulo máximo (≈ 45°)
    coyoteTime::Float64
    # Estado
    isGrounded::Bool
    groundNormal::V3
    groundFriction::Float64   # agarre del suelo que pisa (1 = normal, hielo ≈ 0.1)
    airTime::Float64
    jumpCooldown::Float64
end

"`position` = pies del personaje."
function Character(world::World, position::V3; radius::Real = 0.35, height::Real = 1.8, mass::Real = 75.0)
    half = max(height * 0.5 - radius, 0.01)
    mat = Material(0.0, 0.0, 985.0, 0.0; wet = 0.0)
    body = Body(CapsuleShape(radius, half); position = position + V3(0.0, height * 0.5, 0.0),
                material = mat, mass = mass, name = "personaje")
    body.lockRotation = true
    body.linearDamping = 0.0
    body.canSleep = false
    update_world_inertia!(body)
    add!(world, body)
    ch = Character(body, radius, height, CERO, false, false, 4.0, 7.5, 45.0, 8.0, 5.5, 0.7, 0.12,
                   false, ARRIBA, 1.0, 0.0, 0.0)
    add!(world, ch)
    return ch
end

feet_position(c::Character) = c.body.position - V3(0.0, c.height * 0.5, 0.0)

function physics_update!(c::Character, dt::Float64, world::World)
    b = c.body
    c.jumpCooldown = max(0.0, c.jumpCooldown - dt)
    # ¿suelo? (rayo corto desde el centro)
    groundVel = CERO
    c.isGrounded = false
    probe = c.height * 0.5 + 0.12
    hit = raycast(world, b.position, V3(0.0, -1.0, 0.0); maxDistance = probe, ignore = b)
    if hit !== nothing && hit.normal.y >= c.maxSlope
        c.isGrounded = true
        c.groundNormal = hit.normal
        hit.body.kind != STATIC && (groundVel = velocity_at(hit.body, hit.point))
        # el agarre de los pies depende del suelo real (hielo, barro, roca mojada...)
        mu = hit.collider !== nothing ? friction_of(hit.collider.material, hit.body.wetness) :
             terrain_material_at(world, hit.point).friction
        c.groundFriction = clamp(mu / 0.6, 0.08, 1.0)
    elseif b.groundContactNormal !== nothing && b.groundContactNormal.y >= c.maxSlope
        c.isGrounded = true
        c.groundNormal = b.groundContactNormal
    end
    c.airTime = c.isGrounded ? 0.0 : c.airTime + dt

    # Movimiento horizontal (sobre el plano del suelo)
    dir = V3(c.moveInput.x, 0.0, c.moveInput.z)
    l = len(dir)
    l > 1 && (dir = dir / l)
    target = dir * (c.isRunning ? c.runSpeed : c.walkSpeed)
    v = b.velocity - groundVel
    horiz = V3(v.x, 0.0, v.z)
    # en suelo resbaloso los pies no pueden acelerar ni frenar tan rápido (física de fricción)
    accel = c.isGrounded ? c.groundAcceleration * c.groundFriction : c.airAcceleration
    dv = target - horiz
    maxDv = accel * dt
    dl = len(dv)
    dl > maxDv && (dv = dv * (maxDv / dl))
    v += dv
    # en rampas: proyectar para no "despegar" al bajar
    if c.isGrounded && c.jumpCooldown <= 0
        n = c.groundNormal
        vn = dot3(v, n)
        vn > 0 && (v -= n * vn)
    end
    # salto
    if c.wantsJump && c.airTime <= c.coyoteTime && c.jumpCooldown <= 0
        v = V3(v.x, c.jumpSpeed, v.z)
        c.jumpCooldown = 0.25
        c.airTime = c.coyoteTime + 1
    end
    c.wantsJump = false
    b.velocity = v + groundVel
    # antideslizamiento en cuestas cuando está quieto (solo si el suelo agarra)
    if c.isGrounded && l < 0.01 && c.jumpCooldown <= 0
        gAlong = world.gravity - c.groundNormal * dot3(world.gravity, c.groundNormal)
        b.force -= gAlong * (b.mass * min(1.0, c.groundFriction * 1.5))
    end
end
