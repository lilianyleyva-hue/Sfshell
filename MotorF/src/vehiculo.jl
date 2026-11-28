# vehiculo.jl — Motor de física F (6/12)
# Vehículo realista por rayos: suspensión muelle-amortiguador, neumáticos Pacejka con elipse
# de fricción, motor con curva de par, caja automática, frenos con ABS, control de tracción,
# dirección Ackermann, barras estabilizadoras, aerodinámica y freno de mano.
#
# Integración con el entorno (todo realista, nada se simplifica):
#   • el agarre sale del material REAL del suelo en el punto de contacto (barro, nieve, hielo...),
#   • rodar sobre suelo blando cuesta más (resistencia a la rodadura del material),
#   • aquaplaning cuando hay lámina de agua y vas rápido,
#   • cada rueda deja su carga en el terreno → roderas en el barro y en la nieve.

@enum Drivetrain REAR_WHEEL FRONT_WHEEL ALL_WHEEL

mutable struct Wheel
    # Configuración
    anchor::V3                 # punto superior de la suspensión (relativo al ORIGEN del chasis)
    radius::Float64
    width::Float64
    suspensionRest::Float64    # recorrido (m)
    stiffness::Float64         # N/m
    compressionDamping::Float64
    reboundDamping::Float64
    mass::Float64
    steerable::Bool
    driven::Bool
    handbrake::Bool
    brakeBias::Float64
    grip::Float64
    # Estado
    steerAngle::Float64
    spin::Float64              # rad/s
    rotation::Float64
    length::Float64
    compression::Float64
    grounded::Bool
    contactPoint::V3
    contactNormal::V3
    groundBody::Union{Nothing,Body}
    load::Float64              # N
    slipRatio::Float64
    slipAngle::Float64
    surfaceGrip::Float64
    surfaceRoll::Float64       # resistencia extra a la rodadura del suelo (barro, arena, nieve)
    waterDepth::Float64        # lámina de agua bajo la rueda (m)
end

function Wheel(anchor::V3; radius::Real = 0.34, steerable::Bool = false, driven::Bool = false, handbrake::Bool = false)
    return Wheel(anchor, radius, 0.22, 0.30, 42000.0, 3200.0, 4200.0, 18.0, steerable, driven, handbrake, 1.0, 1.0,
                 0.0, 0.0, 0.0, 0.30, 0.0, false, CERO, ARRIBA, nothing, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0)
end

is_skidding(w::Wheel) = abs(w.slipRatio) > 0.3 || abs(w.slipAngle) > 0.25
wheel_inertia(w::Wheel) = 0.5 * w.mass * w.radius^2

mutable struct Vehicle
    chassis::Body
    wheels::Vector{Wheel}
    # Controles
    throttle::Float64    # >0 acelera, <0 frena y luego marcha atrás
    brake::Float64       # 0..1
    steer::Float64       # -1 izquierda, 1 derecha
    handbrakeOn::Bool
    # Motor
    drivetrain::Drivetrain
    maxTorque::Float64
    peakRPM::Float64
    maxRPM::Float64
    idleRPM::Float64
    engineBrake::Float64
    gearRatios::Vector{Float64}
    reverseRatio::Float64
    finalDrive::Float64
    efficiency::Float64
    automatic::Bool
    shiftUpRPM::Float64
    shiftDownRPM::Float64
    shiftTime::Float64
    # Frenos y ayudas
    maxBrakeTorque::Float64
    handbrakeTorque::Float64
    absEnabled::Bool
    tractionControl::Bool
    # Dirección
    maxSteerAngle::Float64
    steerSpeed::Float64
    steerSpeedFalloff::Float64
    # Neumáticos (Pacejka)
    tireGrip::Float64
    longB::Float64; longC::Float64; longE::Float64
    latB::Float64; latC::Float64; latE::Float64
    rollingResistance::Float64
    # Carrocería
    antiRollStiffness::Float64
    tireForceHeight::Float64
    dragCoefficient::Float64
    frontalArea::Float64
    downforce::Float64
    # Telemetría
    gear::Int
    rpm::Float64
    speed::Float64
    currentSteer::Float64
    shiftTimer::Float64
    wheelBase::Float64
    trackWidth::Float64
    axles::Vector{Tuple{Int,Int}}
end

function Vehicle(chassis::Body)
    chassis.dragCoefficient = 0.0   # la aerodinámica la calcula el vehículo
    chassis.canSleep = true
    return Vehicle(chassis, Wheel[], 0.0, 0.0, 0.0, false,
                   REAR_WHEEL, 330.0, 4400.0, 6800.0, 850.0, 0.12, [3.6, 2.19, 1.5, 1.16, 0.94, 0.78],
                   3.4, 3.7, 0.85, true, 6200.0, 2600.0, 0.25,
                   2800.0, 4000.0, true, true,
                   0.6, 3.0, 0.02,
                   1.05, 10.0, 1.65, 0.1, 9.0, 1.35, -0.2, 0.013,
                   7000.0, 0.35, 0.32, 2.2, 0.25,
                   1, 850.0, 0.0, 0.0, 0.0, 2.6, 1.6, Tuple{Int,Int}[])
end

speed_kmh(v::Vehicle) = v.speed * 3.6

function add_wheel!(v::Vehicle, w::Wheel)
    push!(v.wheels, w)
    recompute_geometry!(v)
    return w
end

function recompute_geometry!(v::Vehicle)
    zMin = 1e9; zMax = -1e9; xMax = 0.0
    for w in v.wheels
        zMin = min(zMin, w.anchor.z); zMax = max(zMax, w.anchor.z); xMax = max(xMax, abs(w.anchor.x))
    end
    v.wheelBase = max(zMax - zMin, 0.5)
    v.trackWidth = max(xMax * 2, 0.5)
    empty!(v.axles)
    n = length(v.wheels)
    for i in 1:n, j in (i + 1):n
        a = v.wheels[i].anchor; b = v.wheels[j].anchor
        if abs(a.z - b.z) < 0.05 && a.x * b.x < 0
            push!(v.axles, a.x < 0 ? (i, j) : (j, i))
        end
    end
end

@inline function pacejka(x::Float64, B::Float64, C::Float64, E::Float64)
    bx = B * x
    return sin(C * atan(bx - E * (bx - atan(bx))))
end

function torque_curve(v::Vehicle, r::Float64)
    r >= v.maxRPM && return 0.0   # limitador
    if r < v.peakRPM
        t = clamp((r - v.idleRPM) / max(v.peakRPM - v.idleRPM, 1.0), 0.0, 1.0)
        return v.maxTorque * (0.55 + 0.45 * t * (2 - t))
    end
    t = (r - v.peakRPM) / max(v.maxRPM - v.peakRPM, 1.0)
    return v.maxTorque * (1 - 0.3 * t * t)
end

function physics_update!(v::Vehicle, dt::Float64, world::World)
    b = v.chassis
    if b.isSleeping
        if abs(v.throttle) > 0.01 || abs(v.steer) > 0.01
            wake!(b)
        else
            return
        end
    end
    R = b.rotMatrix
    up = R.c2; fwd = -R.c3; right = R.c1
    g = max(len(world.gravity), 0.1)
    v.speed = dot3(b.velocity, fwd)

    # Dirección con límite según velocidad + Ackermann
    limit = v.maxSteerAngle / (1 + abs(v.speed) * v.steerSpeedFalloff)
    target = clamp(v.steer, -1.0, 1.0) * limit
    maxDelta = v.steerSpeed * dt
    v.currentSteer += clamp(target - v.currentSteer, -maxDelta, maxDelta)
    absSteer = abs(v.currentSteer)
    for w in v.wheels
        w.steerable || continue
        if absSteer < 1e-4
            w.steerAngle = 0.0
            continue
        end
        turnR = v.wheelBase / tan(absSteer)
        turningRight = v.currentSteer > 0
        inner = (w.anchor.x > 0) == turningRight
        half = v.trackWidth * 0.5
        a = atan(v.wheelBase / max(turnR + (inner ? -half : half), 0.1))
        w.steerAngle = a * sgn(v.currentSteer)
    end

    # Cambio de sentido / marchas
    driveInput = 0.0
    brakeInput = clamp(v.brake, 0.0, 1.0)
    if v.throttle > 0.01
        if v.gear < 0
            if v.speed > -0.8
                v.gear = 1
            else
                brakeInput = max(brakeInput, v.throttle)
            end
        end
        v.gear > 0 && (driveInput = v.throttle)
    elseif v.throttle < -0.01
        if v.gear > 0 && v.speed > 0.8
            brakeInput = max(brakeInput, -v.throttle)
        else
            v.gear = -1
            driveInput = -v.throttle
        end
    end
    v.gear == 0 && (v.gear = 1)

    nDriven = 0
    spinSum = 0.0
    for w in v.wheels
        isDriven = v.drivetrain == REAR_WHEEL ? w.anchor.z > 0 :
                   v.drivetrain == FRONT_WHEEL ? w.anchor.z <= 0 : true
        w.driven = isDriven
        if isDriven
            nDriven += 1; spinSum += w.spin
        end
    end
    avgSpin = nDriven > 0 ? spinSum / nDriven : 0.0
    ratio = v.gear > 0 ? v.gearRatios[min(v.gear, length(v.gearRatios))] : (v.gear < 0 ? -v.reverseRatio : 0.0)
    toRPM = 60 / (2π)
    wheelRPM = abs(avgSpin * ratio * v.finalDrive) * toRPM
    engineRPM = max(v.idleRPM, wheelRPM)
    # embrague patinando al arrancar
    if wheelRPM < v.idleRPM * 1.6 && driveInput > 0
        engineRPM = max(engineRPM, v.idleRPM + driveInput * (v.peakRPM - v.idleRPM) * 0.5)
    end
    v.rpm += (engineRPM - v.rpm) * min(1.0, dt * 15)

    v.shiftTimer = max(0.0, v.shiftTimer - dt)
    if v.automatic && v.gear > 0 && v.shiftTimer <= 0
        if v.rpm > v.shiftUpRPM && v.gear < length(v.gearRatios) && driveInput > 0.1
            v.gear += 1; v.shiftTimer = v.shiftTime
        elseif v.rpm < v.shiftDownRPM && v.gear > 1
            v.gear -= 1; v.shiftTimer = v.shiftTime
        end
    end

    engineT = v.shiftTimer <= 0 ? torque_curve(v, v.rpm) * driveInput : 0.0
    wheelDriveT = engineT * ratio * v.finalDrive * v.efficiency
    if driveInput < 0.01 && v.gear != 0 && abs(avgSpin) > 0.5
        # freno motor
        eb = v.engineBrake * v.maxTorque * (v.rpm / v.maxRPM) * abs(ratio * v.finalDrive)
        wheelDriveT = -sgn(avgSpin) * eb
    end
    perWheelT = nDriven > 0 ? wheelDriveT / nDriven : 0.0

    # 1) Suspensión (rayos)
    for w in v.wheels
        anchorW = b.position + R * (w.anchor - b.centerOfMassOffset)
        maxLen = w.suspensionRest + w.radius
        hit = raycast(world, anchorW, -up; maxDistance = maxLen, ignore = b)
        if hit !== nothing
            w.grounded = true
            w.length = hit.distance - w.radius
            w.compression = w.suspensionRest - w.length
            w.contactPoint = hit.point
            w.contactNormal = hit.normal
            w.groundBody = hit.body
            gv = hit.body.kind != STATIC ? velocity_at(hit.body, hit.point) : CERO
            pv = velocity_at(b, hit.point) - gv
            suspVel = -dot3(pv, up)
            damp = suspVel > 0 ? w.compressionDamping : w.reboundDamping
            F = w.stiffness * w.compression + damp * suspVel
            w.length < 0 && (F += w.stiffness * 8 * (-w.length))   # tope de suspensión
            F = max(F, 0.0)
            w.load = F * max(dot3(up, hit.normal), 0.1)
            f = up * F
            b.force += f
            b.torque += cross3(anchorW - b.position, f)
            hit.body.kind == DYNAMIC && apply_force!(hit.body, -f, hit.point)
            # superficie: material real del suelo (y lo mojado del objeto que pisas)
            if hit.collider !== nothing
                mat = hit.collider.material
                surf = friction_of(mat, hit.body.wetness)
            else
                mat = terrain_material_at(world, hit.point)
                surf = mat.friction
            end
            w.surfaceGrip = clamp(surf / 0.9, 0.05, 1.4)
            w.surfaceRoll = mat.rollingFriction
            wl, _ = water_at(world, hit.point)
            w.waterDepth = max(wl - hit.point.y, 0.0)
        else
            w.grounded = false
            w.length += (w.suspensionRest - w.length) * min(1.0, dt * 20)
            w.compression = 0.0
            w.load = 0.0
            w.groundBody = nothing
            w.waterDepth = 0.0
        end
    end

    # 2) Barras estabilizadoras
    for (l, r) in v.axles
        wl = v.wheels[l]; wr = v.wheels[r]
        (wl.grounded || wr.grounded) || continue
        F = (wl.compression - wr.compression) * v.antiRollStiffness
        pl = b.position + R * (wl.anchor - b.centerOfMassOffset)
        pr = b.position + R * (wr.anchor - b.centerOfMassOffset)
        if wl.grounded
            b.force += up * F; b.torque += cross3(pl - b.position, up * F)
        end
        if wr.grounded
            b.force -= up * F; b.torque -= cross3(pr - b.position, up * F)
        end
    end

    # 3) Neumáticos + ruedas
    for w in v.wheels
        driveT = w.driven ? perWheelT : 0.0
        brakeT = brakeInput * v.maxBrakeTorque * w.brakeBias
        (v.handbrakeOn && w.handbrake) && (brakeT += v.handbrakeTorque)
        I = wheel_inertia(w)

        if w.grounded && w.load > 0
            n = w.contactNormal
            ca = cos(w.steerAngle); sa = sin(w.steerAngle)
            wf = fwd * ca + right * sa
            wf = normalize3(wf - n * dot3(wf, n))
            ws = cross3(wf, n)
            gv = (w.groundBody !== nothing && w.groundBody.kind != STATIC) ? velocity_at(w.groundBody, w.contactPoint) : CERO
            vc = velocity_at(b, w.contactPoint) - gv
            vLong = dot3(vc, wf)
            vLat = dot3(vc, ws)
            denom = max(abs(vLong), 1.0)
            w.slipRatio = (w.spin * w.radius - vLong) / denom
            w.slipAngle = atan(vLat, denom)

            # ayudas
            if v.tractionControl && w.driven && w.slipRatio > 0.2 && driveT * sgn(w.spin) > 0
                driveT *= 0.4
            end
            if v.absEnabled && w.slipRatio < -0.18 && brakeT > 0 && !(v.handbrakeOn && w.handbrake)
                brakeT *= 0.25
            end

            # aquaplaning: la lámina de agua levanta el neumático a alta velocidad
            aqua = 1.0
            if w.waterDepth > 0.002
                aqua = clamp(1 / (1 + (w.waterDepth / 0.003) * (vLong / 25)^2), 0.1, 1.0)
            end
            mu = v.tireGrip * w.grip * w.surfaceGrip * aqua
            Fz = w.load
            Fx = mu * Fz * pacejka(w.slipRatio, v.longB, v.longC, v.longE)
            Fy = -mu * Fz * pacejka(w.slipAngle, v.latB, v.latC, v.latE)
            (v.handbrakeOn && w.handbrake) && (Fy *= 0.5)
            # resistencia a la rodadura (neumático + suelo blando)
            if abs(vLong) > 0.1
                Fx -= (v.rollingResistance + w.surfaceRoll) * Fz * sgn(vLong)
            end
            # baja velocidad: agarre "estático" (no resbala en cuestas ni se arrastra de lado)
            massShare0 = Fz / g
            lowSpeed = clamp(1 - abs(vLong) / 3, 0.0, 1.0)
            if lowSpeed > 0
                stickLat = clamp(-vLat * massShare0 / dt * 0.5, -mu * Fz, mu * Fz)
                Fy = Fy + (stickLat - Fy) * lowSpeed
            end
            if brakeT > 0 && w.spin == 0 && abs(vLong) < 0.5
                Fx = clamp(-vLong * massShare0 / dt * 0.5, -mu * Fz, mu * Fz)
            end
            # elipse de fricción (agarre combinado)
            maxF = mu * Fz
            mag = sqrt(Fx * Fx + Fy * Fy)
            if mag > maxF && mag > 0
                k = maxF / mag; Fx *= k; Fy *= k
            end
            # límites anti-oscilación a baja velocidad
            massShare = Fz / g
            maxLat = abs(vLat) * massShare / dt
            Fy = clamp(Fy, -maxLat, maxLat)
            slipVel = w.spin * w.radius - vLong
            kLong = dt * (w.radius^2 / I + 1 / max(massShare, 1.0))
            maxLong = abs(slipVel) / kLong + abs(driveT) / w.radius
            Fx = clamp(Fx, -maxLong, maxLong)

            F = wf * Fx + ws * Fy
            h = dot3(b.position - w.contactPoint, up)
            at = w.contactPoint + up * (h * (1 - v.tireForceHeight))
            b.force += F
            b.torque += cross3(at - b.position, F)
            (w.groundBody !== nothing && w.groundBody.kind == DYNAMIC) && apply_force!(w.groundBody, -F, w.contactPoint)

            # la rueda carga el terreno (roderas) y lo escarba si patina
            if world.collectTerrainLoads && w.groundBody === world.terrainBody
                push!(world.terrainLoads, TerrainLoad(w.contactPoint, Fz, w.width * w.radius * 0.45, dt, b, abs(slipVel)))
            end

            # giro de la rueda
            w.spin += (driveT - Fx * w.radius) / I * dt
        else
            w.slipRatio = 0.0; w.slipAngle = 0.0
            w.spin += driveT / I * dt
            w.spin *= 1 / (1 + dt * 0.3)
        end
        # frenos (no invierten el giro)
        dec = brakeT / I * dt
        if abs(w.spin) <= dec
            w.spin = 0.0
        else
            w.spin -= sgn(w.spin) * dec
        end
        w.rotation += w.spin * dt
        if w.rotation > 2π
            w.rotation -= 2π
        elseif w.rotation < -2π
            w.rotation += 2π
        end
    end

    # 4) Aerodinámica (con el viento local)
    va = b.velocity - wind_at(world, b.position)
    v2 = len2(va)
    if v2 > 0.25
        q = 0.5 * world.airDensity * v2
        b.force -= normalize3(va) * (q * v.dragCoefficient * v.frontalArea)
        vf = dot3(va, fwd)
        b.force -= up * (0.5 * world.airDensity * vf * vf * v.downforce)
    end
end

"Posición y orientación de la rueda i para dibujarla (interpolado, suave)."
function wheel_transform(v::Vehicle, i::Int)
    w = v.wheels[i]
    q = v.chassis.renderOrientation
    R = rotmat(q)
    anchorW = v.chassis.renderPosition + R * (w.anchor - v.chassis.centerOfMassOffset)
    pos = anchorW - R.c2 * max(w.length, -w.radius * 0.5)
    steerQ = qaxis(-w.steerAngle, V3(0.0, 1.0, 0.0))
    spinQ = qaxis(-w.rotation, V3(1.0, 0.0, 0.0))
    return pos, q * steerQ * spinQ
end

"Crea un coche turismo (~1300 kg) listo para usar. `position` = origen a nivel del suelo."
function make_car(world::World, position::V3; mass::Real = 1300.0, orientation::Q = Q_ID)
    body = Body(name = "coche", kind = DYNAMIC, position = position, orientation = orientation)
    steel = Material(0.5, 0.1, 300.0, 0.0; wet = 0.35)
    add_collider!(body, Collider(BoxShape(V3(0.85, 0.3, 2.15)); position = V3(0.0, 0.6, 0.0), material = steel))
    add_collider!(body, Collider(BoxShape(V3(0.75, 0.28, 1.1)); position = V3(0.0, 1.15, 0.2), material = steel))
    set_mass!(body, mass)
    set_center_of_mass!(body, V3(0.0, 0.45, -0.05))   # bajo = estable
    body.angularDamping = 0.1
    add!(world, body)
    car = Vehicle(body)
    y = 0.56
    add_wheel!(car, Wheel(V3(-0.8, y, -1.35); steerable = true))
    add_wheel!(car, Wheel(V3(0.8, y, -1.35); steerable = true))
    add_wheel!(car, Wheel(V3(-0.8, y, 1.3); handbrake = true))
    add_wheel!(car, Wheel(V3(0.8, y, 1.3); handbrake = true))
    for w in car.wheels
        w.brakeBias = w.steerable ? 1.0 : 0.6
    end
    add!(world, car)
    return car
end
