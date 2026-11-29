# ambiente.jl — Motor de física F (11/12)
# Clima vivo que conecta TODO con TODO:
#
#   sol ─► temperatura ─► evaporación ─► vapor ─► (viento + montañas) ─► nubes ─► lluvia / nieve
#    ▲                                                                             │
#    └──── nubes tapan el sol                                                     ▼
#   agua en el suelo ─► charcos, ríos, lagos ─► erosión, sedimentos, deslaves ─► forma del terreno
#        │                    │                                                    │
#        ▼                    ▼                                                    ▼
#   humedad del suelo ─► barro (menos agarre, más hundimiento)            la física lo nota al instante
#   frío ─► hielo en lagos y charcos (puedes caminar encima), nieve que se acumula y se derrite
#   vegetación: crece con agua y sol, muere con sequía/inundación/helada, sujeta la tierra
#   cuerpos: se mojan con la lluvia (no bajo techo ni en cuevas), se secan con sol y viento,
#            pierden agarre mojados, flotan y la corriente los arrastra
#   cargas: coches y personas hunden el barro y la nieve (roderas, huellas), aplastan la hierba
#   viento: más fuerte en las cumbres, frenado cerca del suelo, nulo en cuevas, mueve las nubes
#   aire: su densidad cambia con la temperatura (arrastre y aerodinámica más realistas)

mutable struct Ambiente
    terreno::Terreno
    mundo::World
    # Tiempo
    hora::Float64              # 0..24
    dia::Int
    escalaTiempo::Float64      # s de clima por s de física (60 = cada segundo es un minuto)
    escalaAgua::Float64        # el agua corre como máximo así de rápido respecto al tiempo real
    intervalo::Float64         # s de física entre actualizaciones del clima
    acumulado::Float64
    tiempoClima::Float64
    # Parámetros
    tempMedia::Float64         # °C a nivel del mar
    amplitudDiaria::Float64    # °C entre día y noche
    vientoVel::Float64         # m/s
    vientoAngulo::Float64      # rad (de dónde sopla: dirección de avance)
    humedadMar::Float64        # agua precipitable que trae el aire del mar (m)
    lluviaForzada::Float64     # 0..1 tormenta manual
    erosion::Float64
    # Estado global
    sol::Float64
    tempAire::Float64
    viento::V3
    # Atmósfera (rejilla gruesa)
    f::Int
    m::Int
    vapor::Matrix{Float64}
    nube::Matrix{Float64}
    precip::Matrix{Float64}    # m/s de agua
    altGruesa::Matrix{Float64}
    evap::Matrix{Float64}
    tmpA::Matrix{Float64}
    tmpB::Matrix{Float64}
    ruido::Perlin
    friccionVista::Dict{Int,Float64}
    # Estadística
    lluviaTotal::Float64       # m caídos (media del mapa)
    pisadas::Int
    # Sol y sombras (ver sombras.jl)
    latitud::Float64
    diaAnio::Int
    solDir::V3                 # dirección hacia el sol (unitaria)
    luz::Matrix{Float64}       # luz directa del sol en cada celda 0..1 (pendiente, montañas, nubes)
    sombraTerreno::Matrix{Float64}
    solDirSombras::V3          # dirección del sol con la que se calcularon las sombras de montaña
    versionSombras::Int
    # Bosque, líquidos y química (ver bosque.jl, fluidos.jl, quimica.jl)
    bosque::Any
    fluido::Any
    eventos::Vector{Any}       # (:rayo, p), (:prende, p), (:salpica, p)... para el dibujo y para tus IAs
    fuentesCalor::Any
    # Reparto del trabajo entre cuadros (técnica AAA: amortización)
    acumAgua::Float64          # el agua va aparte, 30 veces por segundo, en pasos pequeños y parejos
    pasosAgua::Int
    filaSombras::Int           # las sombras de montaña se recalculan por franjas (0 = al día)
end

"""
    Ambiente(mundo, terreno; escalaTiempo=60.0, hora=9.0, ...)

Conecta terreno + clima al mundo físico: el terreno pasa a ser el suelo, el agua del terreno
es el agua del mundo (flotación, corrientes) y el viento es el del clima.
"""
function Ambiente(mundo::World, terreno::Terreno; escalaTiempo::Real = 60.0, hora::Real = 9.0,
                  tempMedia::Real = 15.0, amplitudDiaria::Real = 7.0, vientoVel::Real = 6.0,
                  vientoAngulo::Real = 0.3, humedadMar::Real = 0.018, erosion::Real = 1.0,
                  intervalo::Real = 0.1, escalaAgua::Real = 4.0, latitud::Real = 40.0, diaAnio::Integer = 172)
    n = terreno.n
    f = 4
    m = cld(n, f)
    z() = zeros(m, m)
    amb = Ambiente(terreno, mundo, Float64(hora), 1, Float64(escalaTiempo), Float64(escalaAgua), Float64(intervalo),
                   0.0, 0.0, Float64(tempMedia), Float64(amplitudDiaria), Float64(vientoVel), Float64(vientoAngulo),
                   Float64(humedadMar), 0.0, Float64(erosion),
                   0.5, Float64(tempMedia), CERO,
                   f, m, fill(Float64(humedadMar) * 0.7, m, m), z(), z(), z(), z(), z(), z(),
                   Perlin(4242), Dict{Int,Float64}(), 0.0, 0,
                   Float64(latitud), Int(diaAnio), ARRIBA, zeros(n, n), zeros(n, n), CERO, -1,
                   nothing, nothing, Any[], Any[], 0.0, 0, 0)
    mundo.terrain = terreno
    mundo.waterField = terreno
    mundo.windField = amb
    mundo.collectTerrainLoads = true
    add!(mundo, amb)
    calcular_alt_gruesa!(amb)
    actualizar_sol!(amb)
    amb.solDirSombras = amb.solDir
    amb.versionSombras = terreno.version
    calcular_sombras_terreno!(amb)
    calcular_luz!(amb)
    return amb
end

"Lanza una tormenta (0 = nada, 1 = diluvio). Si hace frío, nevará."
tormenta!(amb::Ambiente, intensidad::Real) = (amb.lluviaForzada = clamp(Float64(intensidad), 0.0, 1.0); amb)

@inline gruesa(amb::Ambiente, i::Int) = min((i - 1) ÷ amb.f + 1, amb.m)
@inline gruesa_x(amb::Ambiente, I::Int) = amb.terreno.x0 + ((I - 1) * amb.f + (amb.f - 1) / 2) * amb.terreno.dx

function calcular_alt_gruesa!(amb::Ambiente)
    t = amb.terreno
    fill!(amb.altGruesa, 0.0)
    cnt = zeros(Int, amb.m, amb.m)
    for k in 1:t.n, i in 1:t.n
        I = gruesa(amb, i); K = gruesa(amb, k)
        amb.altGruesa[I, K] += max(t.base[i, k], t.nivelMar)
        cnt[I, K] += 1
    end
    amb.altGruesa ./= max.(cnt, 1)
end

"Lluvia en (x, z) en mm/h."
function lluvia_en(amb::Ambiente, x::Real, z::Real)
    t = amb.terreno
    I = gruesa(amb, indice(t, Float64(x))); K = gruesa(amb, indice_z(t, Float64(z)))
    return amb.precip[I, K] * 3.6e6
end

"Cobertura de nubes 0..1 (rejilla gruesa m×m)."
nubes_cobertura(amb::Ambiente) = clamp.(amb.nube ./ 0.002, 0.0, 1.0)

"Viento local: más fuerte en las cumbres, frenado cerca del suelo, nulo en cuevas, con ráfagas."
function wind_field_at(amb::Ambiente, p::V3)
    t = amb.terreno
    h = altura_en(t, p.x, p.z)
    p.y < h - 0.2 && return CERO            # bajo tierra / en una cueva
    alt = max(p.y - t.nivelMar, 0.0)
    kAlt = 1 + clamp(alt / 150, 0.0, 1.2)
    zz = max(p.y - h, 0.05)
    capa = clamp(log(zz / 0.03) / log(10 / 0.03), 0.2, 1.0)   # perfil logarítmico del viento
    rafaga = 1 + 0.35 * noise2(amb.ruido, amb.mundo.time * 0.7 + p.x * 0.02, p.z * 0.02)
    # dentro del bosque, bajo las copas, el viento es mucho más débil
    L = t.n * t.dx
    if t.x0 <= p.x <= t.x0 + L && t.z0 <= p.z <= t.z0 + L && zz < 20
        rafaga *= 1 - 0.6 * t.dosel[indice(t, p.x), indice_z(t, p.z)]
    end
    return amb.viento * (kAlt * capa * rafaga)
end

physics_update!(amb::Ambiente, dt::Float64, world::World) = begin
    # agua: 30 pasos por segundo, cada uno pequeño (movimiento suave y sin tirones)
    amb.acumAgua += dt
    if amb.acumAgua >= 1 / 30
        r = amb.acumAgua
        amb.acumAgua = 0.0
        paso_agua!(amb.terreno, min(r * amb.escalaTiempo, r * amb.escalaAgua); erosion = amb.erosion, maxSub = 3)
        amb.pasosAgua += 1
    end
    amb.acumulado += dt
    if amb.acumulado >= amb.intervalo
        real = amb.acumulado
        amb.acumulado = 0.0
        paso_ambiente!(amb, real)
    end
    nothing
end

# ───────────────────────── Paso completo ─────────────────────────

"Avanza el clima `real` segundos de física (× escalaTiempo de clima)."
function paso_ambiente!(amb::Ambiente, real::Float64)
    t = amb.terreno
    dtc = real * amb.escalaTiempo
    paso_cielo!(amb, dtc)
    paso_superficie!(amb, dtc)
    paso_deslizamientos!(t, dtc)
    aplicar_cargas!(amb)
    relajar_huellas!(amb, dtc)
    paso_cuerpos!(amb, dtc)
    paso_quimica!(amb, real, dtc)
    amb.bosque === nothing || paso_bosque!(amb.bosque, amb, real, dtc)
    # la forma cambió → la física despierta lo que estaba encima
    i1, k1, i2, k2 = actualizar_altura!(t)
    if i2 > 0
        lo = V3(coord_x(t, i1) - t.dx, -1e5, coord_z(t, k1) - t.dx)
        hi = V3(coord_x(t, i2) + t.dx, 1e5, coord_z(t, k2) + t.dx)
        wake_all!(amb.mundo, AABB(lo, hi))
    end
    return amb
end

# ───────────────────────── Cielo: sol, temperatura, viento, vapor, nubes, lluvia ─────────────────────────

function paso_cielo!(amb::Ambiente, dtc::Float64)
    t = amb.terreno
    m = amb.m; f = amb.f
    amb.tiempoClima += dtc
    amb.hora += dtc / 3600
    while amb.hora >= 24
        amb.hora -= 24; amb.dia += 1
    end
    actualizar_sol!(amb)
    cobertura = sum(nubes_cobertura(amb)) / (m * m)
    amb.tempAire = amb.tempMedia + amb.amplitudDiaria * sin(2π * (amb.hora - 9) / 24) - 2.5 * cobertura * amb.sol +
                   1.0 * cobertura * (1 - amb.sol) - 3 * amb.lluviaForzada
    # el aire frío es más denso
    amb.mundo.airDensity = 101325 / (287.05 * (amb.tempAire + 273.15))
    # viento que cambia despacio, más fuerte en tormenta
    tc = amb.tiempoClima
    ang = amb.vientoAngulo + 0.8 * noise2(amb.ruido, tc / 7200, 3.3)
    vel = amb.vientoVel * (0.6 + 0.8 * (noise2(amb.ruido, tc / 1800, 7.7) * 0.5 + 0.5)) * (1 + 1.2 * amb.lluviaForzada)
    amb.viento = V3(cos(ang) * vel, 0.0, sin(ang) * vel)
    amb.mundo.wind = amb.viento

    D = t.dx * f
    calcular_alt_gruesa!(amb)
    # evaporación que subió desde la superficie
    amb.vapor .+= amb.evap
    fill!(amb.evap, 0.0)

    # advección semi-lagrangiana (lo que llega por el borde viene del "mar" con frentes que pasan)
    ox = amb.viento.x * dtc / D; oz = amb.viento.z * dtc / D
    capMar = capacidad(amb.tempAire)
    for K in 1:m, I in 1:m
        si = I - ox; sk = K - oz
        if si < 1 || sk < 1 || si > m || sk > m
            x = gruesa_x(amb, 1) + (si - 1) * D; z = gruesa_x(amb, 1) + (sk - 1) * D
            va = vapor_ambiente(amb, x, z)
            amb.tmpA[I, K] = va
            amb.tmpB[I, K] = max(va - capMar, 0.0) * 0.5
        else
            amb.tmpA[I, K] = muestra(amb.vapor, m, si, sk)
            amb.tmpB[I, K] = muestra(amb.nube, m, si, sk)
        end
    end
    copyto!(amb.vapor, amb.tmpA); copyto!(amb.nube, amb.tmpB)

    # condensación (enfriamiento por altura y por ascenso orográfico) y precipitación
    vx = amb.viento.x; vz = amb.viento.z
    for K in 1:m, I in 1:m
        Ia = max(I - 1, 1); Ib = min(I + 1, m); Ka = max(K - 1, 1); Kb = min(K + 1, m)
        gx = (amb.altGruesa[Ib, K] - amb.altGruesa[Ia, K]) / (max(Ib - Ia, 1) * D)
        gz = (amb.altGruesa[I, Kb] - amb.altGruesa[I, Ka]) / (max(Kb - Ka, 1) * D)
        ascenso = max(0.0, vx * gx + vz * gz)                     # m/s de aire que sube la ladera
        Tcol = amb.tempAire - 0.0065 * (amb.altGruesa[I, K] - t.nivelMar) - 9.8e-3 * ascenso * 300
        cap = capacidad(Tcol)
        v = amb.vapor[I, K]; c = amb.nube[I, K]
        if amb.lluviaForzada > 0
            v = max(v, cap * (1 + 0.8 * amb.lluviaForzada))
        end
        if v > cap
            dc = (v - cap) * min(1.0, dtc / 600)
            c += dc; v -= dc
        elseif c > 0
            de = min(c, (cap - v) * min(1.0, dtc / 1800))
            c -= de; v += de
        end
        umbral = 0.0015
        p = 0.0
        if c > umbral
            p = (c - umbral) * min(1.0, dtc / 900)
            c -= p
        end
        amb.vapor[I, K] = v; amb.nube[I, K] = c
        amb.precip[I, K] = dtc > 0 ? p / dtc : 0.0
    end
    amb.lluviaTotal += sum(amb.precip) / (m * m) * dtc
    # luz y sombras con el sol y las nubes de ahora
    calcular_luz!(amb)
end

"Agua precipitable máxima de una columna de aire a temperatura T (m)."
@inline capacidad(T::Float64) = 0.045 * exp(0.065 * (T - 25))

function vapor_ambiente(amb::Ambiente, x::Float64, z::Float64)
    tc = amb.tiempoClima
    frente = fbm2(amb.ruido, (x - amb.viento.x * tc) / 1500 + 11.0, (z - amb.viento.z * tc) / 1500 + 5.0, 3)
    return amb.humedadMar * (1.0 + 0.9 * frente)
end

# ───────────────────────── Superficie: lluvia, nieve, hielo, infiltración, evaporación, plantas ─────────────────────────

function paso_superficie!(amb::Ambiente, dtc::Float64)
    t = amb.terreno
    n = t.n; m = amb.m; f = amb.f
    sol = amb.sol
    vv = len(amb.viento)
    Ta = amb.tempAire
    Threads.@threads for k in 1:n
        for i in 1:n
            P = muestra(amb.precip, m, (i - 1) / f + 1, (k - 1) / f + 1) * dtc * (1 - 0.35 * t.dosel[i, k])
            sl = amb.luz[i, k]     # sol que llega de verdad aquí (sombra de montañas y nubes)
            # al sol el suelo está más caliente, a la sombra más frío
            T = Ta - 0.0065 * max(t.base[i, k] - t.nivelMar, 0.0) + 3.0 * sl - 1.5 * sol
            t.temperatura[i, k] = T
            esat = exp(0.06 * (T - 20))
            ew = 6e-8 * esat * (0.3 + sl) * (1 + 0.1 * vv)     # m/s: ≈ 5 mm/día de agua libre a 20 °C
            if t.oceano[i, k]
                t.tmp1[i, k] = ew * dtc
                t.humedad[i, k] = 1.0
                continue
            end
            agua = t.agua[i, k]; nieve = t.nieve[i, k]; hielo = t.hielo[i, k]
            hum = t.humedad[i, k]; veg = t.vegetacion[i, k]; su = t.suelo[i, k]
            # precipitación
            if P > 0
                T < 0.5 ? (nieve += P * 10) : (agua += P)
            end
            # deshielo de la nieve (grados-día, más rápido al sol)
            if nieve > 0 && T > 0
                melt = min(nieve, 4.6e-7 * T * dtc * (1 + 2 * sl))     # en la sombra la nieve dura más
                nieve -= melt
                agua += melt * 0.1
            end
            # hielo en charcos y lagos
            if T < -0.5 && agua > 0.002
                fr = min(agua * 0.5, 1.2e-7 * (-T) * dtc)
                agua -= fr; hielo += fr * 1.09
            elseif T > 0 && hielo > 0
                mt = min(hielo, 2.5e-7 * T * dtc * (1 + sl))
                hielo -= mt; agua += mt / 1.09
            end
            # infiltración (roca casi no traga; suelo helado tampoco; las raíces ayudan)
            cap = max(su, 0.05) * 0.35
            perm = su < 0.15 ? 0.1 : 1.0
            T < 0 && (perm *= 0.05)
            di = min(agua, 3e-6 * perm * (1 + veg) * (1 - hum) * dtc, (1 - hum) * cap)
            agua -= di; hum += di / cap
            # percolación profunda
            hum -= min(hum, hum^3 * 1.5e-6 * dtc)
            # evaporación (agua libre) y evapotranspiración (suelo + plantas)
            ea = (hielo > 0.02 || T < 0) ? 0.0 : min(agua, ew * dtc)
            agua -= ea
            es = min(hum * cap, (0.5 * ew * (1 - 0.5 * veg) + 0.5 * ew * veg) * hum * dtc)
            hum -= es / cap
            t.tmp1[i, k] = ea + es
            # vegetación
            bien = 0.15 < hum < 0.95 && 3 < T < 32 && agua < 0.15 && su > 0.15 && nieve < 0.05 && hielo < 0.01
            if bien
                veg += dtc / (86400 * 4) * (1 - veg) * (0.2 + sl)     # las plantas necesitan luz
            else
                estres = (hum < 0.08 ? 1.0 : 0.0) + (agua > 0.3 ? 2.0 : 0.0) + (T < -3 ? 0.5 : 0.0)
                veg -= dtc / (86400 * 6) * estres * veg
            end
            t.agua[i, k] = max(agua, 0.0); t.nieve[i, k] = max(nieve, 0.0); t.hielo[i, k] = max(hielo, 0.0)
            t.humedad[i, k] = clamp(hum, 0.0, 1.0); t.vegetacion[i, k] = clamp(veg, 0.0, 1.0)
        end
    end
    # el vapor sube a la atmósfera
    inv = 1 / (f * f)
    for k in 1:n, i in 1:n
        amb.evap[gruesa(amb, i), gruesa(amb, k)] += t.tmp1[i, k] * inv
    end
end

# ───────────────────────── Cargas → roderas, huellas, hierba aplastada ─────────────────────────

function aplicar_cargas!(amb::Ambiente)
    t = amb.terreno
    hu = t.huellas
    cargas = amb.mundo.terrainLoads
    isempty(cargas) && return
    cambio = false
    for L in cargas
        p = L.point
        i = indice(t, p.x); k = indice_z(t, p.z)
        t.oceano[i, k] && continue
        hum = t.humedad[i, k]; nv = t.nieve[i, k]; su = t.suelo[i, k]
        (su < 0.15 && nv < 0.01) && continue          # roca: no se deforma
        t.hielo[i, k] > 0.08 && continue              # hielo grueso aguanta
        P = L.force / max(L.area, 1e-3)               # Pa
        capS = 3e5 * (1 - hum)^2 + 8e3                # tierra seca aguanta, barro no
        cap = nv > 0.02 ? min(capS, 8e3) : capS     # nieve recién caída: muy blanda
        # la hierba reparte la carga
        cap *= 1 + 0.3 * t.vegetacion[i, k]
        prof = -huella_en(hu, p.x, p.z)               # cuánto está ya hundido
        capEf = cap * (1 + max(prof, 0.0) / 0.05)     # compactación: cuanto más hundido, más aguanta
        exceso = P / capEf - 1
        escarba = L.slip > 1 ? min(L.slip, 10.0) * 0.002 * L.dt * (hum > 0.4 || nv > 0.02 ? 1.0 : 0.15) : 0.0
        (exceso <= 0 && escarba <= 0) && continue
        dz = min(0.4 * max(exceso, 0.0) * L.dt + escarba, 0.01)
        maxProf = min(0.8 * (su + nv), 0.4)
        prof + dz > maxProf && (dz = max(maxProf - prof, 0.0))
        dz <= 0 && continue
        r = max(sqrt(L.area / π) * 1.2, 0.18)
        gi0 = floor(Int, p.x / HDX); gk0 = floor(Int, p.z / HDX)
        rc = ceil(Int, 2 * r / HDX)
        for a in -rc:rc, b in -rc:rc
            gi = gi0 + a; gk = gk0 + b
            dd = sqrt((gi * HDX - p.x)^2 + (gk * HDX - p.z)^2)
            dd > 2 * r && continue
            if dd <= r
                sumar_huella!(hu, gi, gk, -dz * exp(-(dd / r)^2))
            else
                sumar_huella!(hu, gi, gk, dz * 0.25 * exp(-((dd - r) / r)^2))   # bordes levantados
            end
        end
        cambio = true
        amb.pisadas += 1
        # aplastar la hierba y ensuciar/mojar lo que pisa el barro
        t.vegetacion[i, k] = max(t.vegetacion[i, k] - 2e-4 * L.dt * P / 2e4, 0.0)
        L.body.wetness = min(1.0, L.body.wetness + hum * L.dt * 0.3)
    end
    empty!(cargas)
    cambio && (hu.version += 1)
end

"La lluvia alisa las roderas con el tiempo y la nieve las rellena."
function relajar_huellas!(amb::Ambiente, dtc::Float64)
    t = amb.terreno
    hu = t.huellas
    isempty(hu.tiles) && return
    borrar = Tuple{Int,Int}[]
    for (key, tile) in hu.tiles
        cx = (key[1] + 0.5) * HT * HDX; cz = (key[2] + 0.5) * HT * HDX
        i = indice(t, cx); k = indice_z(t, cz)
        lluvia = amb.precip[gruesa(amb, i), gruesa(amb, k)]
        nevando = lluvia > 0 && t.temperatura[i, k] < 0.5
        fac = exp(-dtc * (1 / 259200 + (nevando ? 0.0 : lluvia * 50)))
        relleno = nevando ? lluvia * dtc * 10 : 0.0
        mx = 0.0
        for idx in eachindex(tile)
            v = tile[idx] * fac
            v < 0 && relleno > 0 && (v = min(v + relleno, 0.0))
            tile[idx] = v
            mx = max(mx, abs(v))
        end
        mx < 1e-4 && push!(borrar, key)
    end
    for key in borrar
        delete!(hu.tiles, key)
    end
    hu.version += 1
end

# ───────────────────────── Cuerpos: mojarse y secarse ─────────────────────────

function paso_cuerpos!(amb::Ambiente, dtc::Float64)
    t = amb.terreno
    w = amb.mundo
    vv = len(amb.viento)
    for b in w.bodies
        b.kind == DYNAMIC || continue
        p = b.position
        dentro_ventana(t, p.x, p.z) || continue
        i = indice(t, p.x); k = indice_z(t, p.z)
        T = t.temperatura[i, k]
        lluvia = amb.precip[gruesa(amb, i), gruesa(amb, k)]
        antes = b.wetness
        if lluvia > 1e-8 && T > 0.5
            techo = en_cueva(t, p) || raycast(w, p, ARRIBA; maxDistance = 80.0, ignore = b) !== nothing
            techo || (b.wetness = min(1.0, b.wetness + dtc * lluvia * 3e3))
        end
        # a la sombra (de una montaña, una nube, un techo u otro objeto) se seca más lento
        solCuerpo = al_sol(amb, p, b) ? amb.sol * (1 - 0.8 * nube_hacia_sol(amb, p)) : 0.0
        seca = dtc * 1.5e-4 * (1 + max(T, 0.0) / 10) * (1 + 0.2 * vv) * (0.3 + solCuerpo)
        b.wetness = max(0.0, b.wetness - seca)
        # si cambió el agarre (se mojó o el suelo se volvió barro/hielo), lo que dormía se re-evalúa
        if b.isSleeping
            fr = terrain_material(t, p).friction
            vista = get(amb.friccionVista, b.id, fr)
            if floor(Int, antes * 4) != floor(Int, b.wetness * 4) || abs(fr - vista) > 0.05
                wake!(b)
                amb.friccionVista[b.id] = fr
            end
        else
            amb.friccionVista[b.id] = terrain_material(t, p).friction
        end
    end
end

# ───────────────────────── Explosiones que dejan cráter ─────────────────────────

"Abre un cráter de radio `r` (m) en el terreno."
function crater!(t::Terreno, centro::V3, r::Real)
    n = t.n
    ci = indice(t, centro.x); ck = indice_z(t, centro.z)
    rr = ceil(Int, 1.6 * r / t.dx) + 1
    for a in -rr:rr, b in -rr:rr
        i = ci + a; k = ck + b
        (i < 1 || k < 1 || i > n || k > n) && continue
        d = sqrt((coord_x(t, i) - centro.x)^2 + (coord_z(t, k) - centro.z)^2)
        if d < r
            prof = (1 - (d / r)^2) * r * 0.35
            s1 = min(prof, t.suelo[i, k])
            t.suelo[i, k] -= s1
            t.roca[i, k] -= (prof - s1)
            t.vegetacion[i, k] = 0.0
            t.nieve[i, k] = 0.0
        elseif d < 1.6 * r
            t.suelo[i, k] += r * 0.08 * (1 - (d - r) / (0.6 * r))   # tierra lanzada al borde
            t.vegetacion[i, k] *= 0.3
        end
    end
    actualizar_base!(t)
end

"Explosión física + cráter + todo lo de alrededor despierta."
function explosion_con_crater!(amb::Ambiente, centro::V3, radio::Real, impulso::Real)
    explosion!(amb.mundo, centro, radio, impulso)
    h = altura_en(amb.terreno, centro.x, centro.z)
    if centro.y < h + radio * 0.5
        crater!(amb.terreno, centro, radio * 0.4)
        actualizar_altura!(amb.terreno)
        wake_all!(amb.mundo, AABB(centro - V3(radio * 2), centro + V3(radio * 2)))
    end
end

# ───────────────────────── Resumen ─────────────────────────

function resumen(amb::Ambiente)
    t = amb.terreno
    tierra = .!t.oceano
    nt = max(count(tierra), 1)
    aguaVol = sum(t.agua[tierra]) * t.dx^2
    return (hora = round(amb.hora, digits = 2), dia = amb.dia, temperatura = round(amb.tempAire, digits = 1),
            viento = round(len(amb.viento), digits = 1),
            lluvia_max_mm_h = round(maximum(amb.precip) * 3.6e6, digits = 2),
            nubes = round(sum(nubes_cobertura(amb)) / amb.m^2, digits = 2),
            agua_tierra_m3 = round(aguaVol, digits = 1),
            humedad_media = round(sum(t.humedad[tierra]) / nt, digits = 3),
            nieve_media_cm = round(sum(t.nieve[tierra]) / nt * 100, digits = 2),
            celdas_hielo = count(>(0.02), t.hielo),
            vegetacion_media = round(sum(t.vegetacion[tierra]) / nt, digits = 3),
            lluvia_total_mm = round(amb.lluviaTotal * 1000, digits = 2),
            baldosas_huellas = length(t.huellas.tiles), pisadas = amb.pisadas,
            sol_grados = round(rad2deg(asin(clamp(amb.solDir.y, -1.0, 1.0))), digits = 1),
            tierra_en_sombra = round(count(i -> tierra[i] && amb.luz[i] < 0.05, eachindex(amb.luz)) / nt, digits = 2))
end
