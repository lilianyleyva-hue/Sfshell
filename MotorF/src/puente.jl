# puente.jl — Simulación completa + puente de red con Godot
#
# Julia calcula TODO (física, química, líquidos, clima, mundo infinito). Godot solo dibuja.
# Se hablan por TCP en tu propia computadora (127.0.0.1:9050):
#   Julia → Godot : mensajes binarios (rápidos; little-endian) [u32 largo][u8 tipo][datos]
#   Godot → Julia : líneas de texto "comando arg1 arg2 ..."
# Técnicas AAA: solo se manda lo que cambia (los cuerpos nuevos llevan su forma una vez; luego
# solo posición/rotación), el terreno viaja como texturas (alturas, color, agua) que la GPU
# deforma, y todas las posiciones van relativas a un origen flotante.

using Sockets

# ───────────────────────── Simulación completa ─────────────────────────

mutable struct Simulacion
    mundo::World
    infinito::MundoInfinito
    terreno::Terreno
    ambiente::Ambiente
    bosque::Bosque
    fluido::Fluido
end

"""
    crear_simulacion(; semilla=1, n=256, dx=2.0, escalaTiempo=30.0, hora=8.0, latitud=2.0, ...)

Mundo infinito + clima tropical + bosque + líquidos + química, todo conectado.
(Latitud 2° y 25 °C de media: selva de chimpancés.)
"""
function crear_simulacion(; semilla::Integer = 1, n::Integer = 256, dx::Real = 2.0, escalaTiempo::Real = 30.0,
                          hora::Real = 8.0, latitud::Real = 2.0, diaAnio::Integer = 172, tempMedia::Real = 25.0,
                          humedadMar::Real = 0.034, verbose::Bool = true)
    mi = crear_mundo_infinito(; n = n, dx = dx, semilla = semilla, verbose = verbose)
    w = World()
    amb = Ambiente(w, mi.terreno; escalaTiempo = escalaTiempo, hora = hora, latitud = latitud, diaAnio = diaAnio,
                   tempMedia = tempMedia, humedadMar = humedadMar, amplitudDiaria = 6.0)
    mi.amb = amb
    verbose && println("· Plantando el bosque...")
    bo = Bosque(amb; semilla = semilla)
    mi.bosque = bo
    fl = Fluido(amb)
    mi.fluido = fl
    verbose && println("· Listo: $(length(bo.arboles)) árboles en la zona activa.")
    return Simulacion(w, mi, mi.terreno, amb, bo, fl)
end

"Avanza la simulación `dt` segundos reales. `foco` = dónde está la acción (la manada)."
function avanzar!(sim::Simulacion, dt::Real; foco::Union{Nothing,V3} = nothing)
    foco === nothing || seguir!(sim.infinito, foco)
    update!(sim.mundo, dt)
    return sim
end

# ───────────────────────── Puente ─────────────────────────

const MSG_TERRENO = 0x01
const MSG_ORIGEN = 0x02
const MSG_CUERPO_NUEVO = 0x03
const MSG_CUERPO_BORRADO = 0x04
const MSG_CUERPOS = 0x05
const MSG_ARBOLES = 0x06
const MSG_AMBIENTE = 0x07
const MSG_FUEGOS = 0x08
const MSG_FLUIDO = 0x09
const MSG_EVENTOS = 0x0a
const MSG_AGUA = 0x0b

mutable struct Puente
    sim::Simulacion
    servidor::Sockets.TCPServer
    clientes::Vector{TCPSocket}
    comandos::Channel{String}
    registrados::Dict{String,Function}
    enviados::Set{Int}
    versionTerreno::Int
    versionBosque::Int
    relojTerreno::Float64
    relojBosque::Float64
    relojFuegos::Float64
    climaEnviado::Float64
    origen::V3
    foco::V3
    forzar::Bool
end

"""
    Puente(sim; puerto=9050)

Abre el puerto y espera a Godot. Con `registrar_comando!` añades tus propios comandos
(por ejemplo para que tus IAs reciban órdenes desde Godot).
"""
function Puente(sim::Simulacion; puerto::Integer = 9050)
    srv = listen(IPv4(127, 0, 0, 1), Int(puerto))
    p = Puente(sim, srv, TCPSocket[], Channel{String}(4096), Dict{String,Function}(), Set{Int}(), -1, -1,
               0.0, 0.0, 0.0, -1.0, origen_render(sim.infinito), sim.infinito.foco, true)
    @async while true
        sock = try
            accept(srv)
        catch
            break
        end
        push!(p.clientes, sock)
        p.forzar = true
        empty!(p.enviados)
        println("· Godot conectado.")
        @async try
            while isopen(sock)
                linea = readline(sock)
                isempty(linea) && eof(sock) && break
                put!(p.comandos, linea)
            end
        catch
        end
    end
    registrar_basicos!(p)
    return p
end

"Registra un comando: `f(sim, args::Vector{String})`. Desde Godot: enviar(\"nombre a b c\")."
registrar_comando!(p::Puente, nombre::String, f::Function) = (p.registrados[nombre] = f; p)

num(s) = parse(Float64, s)

function registrar_basicos!(p::Puente)
    o() = p.origen
    rel(a, i) = V3(num(a[i]), num(a[i + 1]), num(a[i + 2])) + o()
    registrar_comando!(p, "foco", (sim, a) -> begin
        f = rel(a, 1)
        all(isfinite, (f.x, f.y, f.z)) && (p.foco = f)    # nunca aceptar una posición inválida
    end)
    registrar_comando!(p, "tormenta", (sim, a) -> tormenta!(sim.ambiente, num(a[1])))
    registrar_comando!(p, "hora", (sim, a) -> (sim.ambiente.hora = num(a[1]) % 24))
    registrar_comando!(p, "escala", (sim, a) -> (sim.ambiente.escalaTiempo = num(a[1])))
    registrar_comando!(p, "encender", (sim, a) -> encender!(sim.ambiente, rel(a, 1)))
    registrar_comando!(p, "verter", (sim, a) -> emitir!(sim.fluido, rel(a, 1),
                                                          V3(num(a[4]), num(a[5]), num(a[6])), round(Int, num(a[7]))))
    registrar_comando!(p, "caja", (sim, a) -> begin
        b = Body(BoxShape(V3(0.4, 0.4, 0.4)); position = rel(a, 1))
        asignar_sustancia!(b, :madera_seca); b.tipo = "caja"; add!(sim.mundo, b)
    end)
    registrar_comando!(p, "piedra", (sim, a) -> begin
        b = Body(SphereShape(0.25 + 0.3 * rand()); position = rel(a, 1))
        asignar_sustancia!(b, :roca); b.tipo = "piedra"; add!(sim.mundo, b)
    end)
    registrar_comando!(p, "fuerza", (sim, a) -> begin
        id = parse(Int, a[1])
        for b in sim.mundo.bodies
            b.id == id && apply_impulse!(b, V3(num(a[2]), num(a[3]), num(a[4])), b.position)
        end
    end)
    # rayo desde la cámara: "rayo ox oy oz dx dy dz accion"
    registrar_comando!(p, "rayo", (sim, a) -> begin
        hit = raycast(sim.mundo, rel(a, 1), V3(num(a[4]), num(a[5]), num(a[6])); maxDistance = 600.0)
        hit === nothing && return
        acc = a[7]
        q = hit.point
        if acc == "encender"
            encender!(sim.ambiente, q)
        elseif acc == "verter"
            emitir!(sim.fluido, q + V3(0.0, 3.0, 0.0), V3(0.0, -1.0, 0.0), 300; dispersion = 0.6)
        elseif acc == "caja" || acc == "piedra"
            p.registrados[acc](sim, string.([q.x - o().x, q.y + 3 - o().y, q.z - o().z]))
        elseif acc == "talar"
            for ar in arboles_cerca(sim.bosque, q, 3.0)
                derribar!(sim.bosque, ar; hacia = normalize3(V3(num(a[4]), 0.0, num(a[6]))))
            end
        elseif acc == "sacudir"
            for ar in arboles_cerca(sim.bosque, q, 4.0)
                sacudir!(sim.bosque, ar, 3000)
            end
        end
    end)
end

function ejecutar!(p::Puente, linea::String)
    partes = split(strip(linea))
    isempty(partes) && return
    f = get(p.registrados, String(partes[1]), nothing)
    if f === nothing
        println("Comando desconocido: ", partes[1])
        return
    end
    try
        f(p.sim, String.(partes[2:end]))
    catch e
        println("Error en el comando '", linea, "': ", e)
    end
end

# ───────────────────────── Envío ─────────────────────────

@inline wf(io, x::Real) = write(io, Float32(x))
function wstr(io, s::AbstractString)
    b = Vector{UInt8}(codeunits(s))
    write(io, UInt16(length(b))); write(io, b)
end

function enviar!(p::Puente, tipo::UInt8, cuerpo::Function)
    io = IOBuffer()
    write(io, tipo)
    cuerpo(io)
    data = take!(io)
    for s in copy(p.clientes)
        try
            write(s, UInt32(length(data)))
            write(s, data)
        catch
            try close(s) catch end
            filter!(x -> x !== s, p.clientes)
            println("· Godot se desconectó.")
        end
    end
end

u8c(x) = round(UInt8, clamp(x, 0.0, 1.0) * 255)

function enviar_terreno!(p::Puente)
    t = p.sim.terreno; n = t.n; o = p.origen
    enviar!(p, MSG_TERRENO, io -> begin
        write(io, Int32(n)); wf(io, t.dx); wf(io, t.x0 - o.x); wf(io, t.z0 - o.z)
        write(io, Float32.(vec(t.altura)))              # i (x) varía más rápido: fila de imagen
        col = Vector{UInt8}(undef, 4 * n * n)
        Threads.@threads for k in 1:n
          for i in 1:n
            j = 4 * ((k - 1) * n + (i - 1))
            c = color_celda(t, i, k)
            ce = t.ceniza[i, k]
            r = c[1] * (1 - ce) + 0.08 * ce; g = c[2] * (1 - ce) + 0.075 * ce; b = c[3] * (1 - ce) + 0.07 * ce
            mojado = max(clamp(t.humedad[i, k] - 0.3, 0.0, 1.0), t.agua[i, k] > 0.003 ? 1.0 : 0.0)
            t.hielo[i, k] > 0.02 && (mojado = 1.0)
            col[j + 1] = u8c(r); col[j + 2] = u8c(g); col[j + 3] = u8c(b); col[j + 4] = u8c(mojado)
          end
        end
        write(io, col)
    end)
end


"Agua de ríos y lagos (más a menudo que el terreno; Godot interpola entre dos estados).
La altura va como diferencia con el suelo, en Float16 (la mitad de datos)."
function enviar_agua!(p::Puente)
    t = p.sim.terreno; n = t.n; o = p.origen
    enviar!(p, MSG_AGUA, io -> begin
        write(io, Int32(n)); wf(io, t.x0 - o.x); wf(io, t.z0 - o.z)
        # Superficie del agua para el dibujo. Solo se dibuja agua de verdad (≥ 4 cm): la lámina fina
        # de después de la lluvia ya se ve como suelo mojado y brillante. Junto a la orilla, la
        # superficie sigue PLANA al nivel del agua vecina y se mete bajo el terreno, así el borde
        # lo corta el propio suelo (orilla limpia, sin paredes ni escalones).
        MIN = 0.04
        ag = Vector{Float16}(undef, 4 * n * n)
        Threads.@threads for k in 1:n
          for i in 1:n
            j = 4 * ((k - 1) * n + (i - 1))
            d = t.agua[i, k]
            if d > MIN
                ag[j + 1] = t.base[i, k] + d - t.altura[i, k]; ag[j + 2] = d
            else
                vecino = -Inf
                for a in -1:1, b in -1:1
                    ii = i + a; kk = k + b
                    (1 <= ii <= n && 1 <= kk <= n) || continue
                    t.agua[ii, kk] > MIN && (vecino = max(vecino, t.base[ii, kk] + t.agua[ii, kk]))
                end
                if vecino > -Inf
                    ag[j + 1] = vecino - t.altura[i, k]; ag[j + 2] = 0.01      # orilla: se dibuja, la tapa el terreno
                else
                    ag[j + 1] = -1.0; ag[j + 2] = 0.0
                end
            end
            ag[j + 3] = t.vx[i, k]; ag[j + 4] = t.vz[i, k]
          end
        end
        write(io, ag)
    end)
end

function enviar_cuerpos!(p::Puente)
    w = p.sim.mundo; o = p.origen
    vivos = Set{Int}()
    for b in w.bodies
        (b.tipo == "arbol" || isempty(b.colliders)) && continue
        all(c -> c.shape.kind == PLANE, b.colliders) && continue
        push!(vivos, b.id)
        if !(b.id in p.enviados)
            s = sustancia(b)
            enviar!(p, MSG_CUERPO_NUEVO, io -> begin
                write(io, Int32(b.id)); wstr(io, b.tipo); wstr(io, string(b.sustancia))
                wf(io, s.albedo[1]); wf(io, s.albedo[2]); wf(io, s.albedo[3]); wf(io, s.rugosidad); wf(io, s.metalico)
                cols = [c for c in b.colliders if c.shape.kind != PLANE && !c.isTrigger]
                write(io, UInt8(length(cols)))
                for c in cols
                    sh = c.shape
                    write(io, UInt8(Int(sh.kind)))
                    wf(io, sh.radius); wf(io, sh.halfHeight); wf(io, sh.half.x); wf(io, sh.half.y); wf(io, sh.half.z)
                    wf(io, c.localPos.x); wf(io, c.localPos.y); wf(io, c.localPos.z)
                    q = c.localRot
                    wf(io, q.x); wf(io, q.y); wf(io, q.z); wf(io, q.w)
                end
            end)
            push!(p.enviados, b.id)
        end
    end
    for id in collect(p.enviados)
        if !(id in vivos)
            enviar!(p, MSG_CUERPO_BORRADO, io -> write(io, Int32(id)))
            delete!(p.enviados, id)
        end
    end
    enviar!(p, MSG_CUERPOS, io -> begin
        lst = [b for b in w.bodies if b.id in vivos]
        write(io, UInt32(length(lst)))
        for b in lst
            r = render_origin(b) - o; q = b.renderOrientation
            write(io, Int32(b.id))
            wf(io, r.x); wf(io, r.y); wf(io, r.z)
            wf(io, q.x); wf(io, q.y); wf(io, q.z); wf(io, q.w)
            wf(io, b.wetness); wf(io, b.temperatura); write(io, UInt8(b.ardiendo)); wf(io, b.carbonizado); wf(io, b.estado)
        end
    end)
end

function enviar_arboles!(p::Puente)
    bo = p.sim.bosque; o = p.origen
    lst = [a for a in values(bo.arboles) if !a.caido]
    enviar!(p, MSG_ARBOLES, io -> begin
        write(io, UInt32(length(lst)))
        for a in lst
            es = ESPECIES[a.especie]
            write(io, UInt32(a.id & 0xffffffff)); write(io, UInt8(a.especie))
            wf(io, a.pos.x - o.x); wf(io, a.pos.y); wf(io, a.pos.z - o.z)
            wf(io, a.altura); wf(io, a.radio); wf(io, a.copa); wf(io, a.yaw)
            q = 1 - a.quemado
            wf(io, es.colorCopa[1] * q + 0.05 * a.quemado); wf(io, es.colorCopa[2] * q + 0.04 * a.quemado)
            wf(io, es.colorCopa[3] * q + 0.03 * a.quemado)
            wf(io, es.colorTronco[1] * (1 - 0.8 * a.quemado)); wf(io, es.colorTronco[2] * (1 - 0.8 * a.quemado))
            wf(io, es.colorTronco[3] * (1 - 0.8 * a.quemado))
            wf(io, a.quemado); write(io, UInt8(a.ardiendo)); write(io, UInt16(a.frutas))
        end
    end)
end

function enviar_ambiente!(p::Puente)
    amb = p.sim.ambiente; t = p.sim.terreno
    cc, cs = iluminacion(amb)
    f = p.foco
    dentro = dentro_ventana(t, f.x, f.z)
    mmh = dentro ? lluvia_en(amb, f.x, f.z) : 0.0
    T = dentro ? t.temperatura[indice(t, f.x), indice_z(t, f.z)] : amb.tempAire
    nubes = sum(nubes_cobertura(amb)) / amb.m^2
    hum = dentro ? t.humedad[indice(t, f.x), indice_z(t, f.z)] : 0.5
    niebla = clamp(0.002 + mmh * 0.0015 + (amb.sol < 0.15 ? hum * 0.006 : 0.0), 0.0, 0.05)  # neblina del amanecer
    enviar!(p, MSG_AMBIENTE, io -> begin
        wf(io, amb.hora); write(io, UInt32(amb.dia))
        wf(io, amb.solDir.x); wf(io, amb.solDir.y); wf(io, amb.solDir.z); wf(io, amb.sol)
        wf(io, cc[1]); wf(io, cc[2]); wf(io, cc[3]); wf(io, cs[1]); wf(io, cs[2]); wf(io, cs[3])
        wf(io, nubes); wf(io, mmh); write(io, UInt8(T < 0.5)); wf(io, T)
        wf(io, amb.viento.x); wf(io, amb.viento.y); wf(io, amb.viento.z); wf(io, niebla)
    end)
end

function enviar_fuegos!(p::Puente)
    t = p.sim.terreno; o = p.origen
    puntos = Tuple{V3,Float64}[]
    for k in 1:t.n, i in 1:t.n
        f = t.fuego[i, k]
        f > 0.05 && push!(puntos, (V3(coord_x(t, i), t.altura[i, k], coord_z(t, k)), f))
    end
    for a in values(p.sim.bosque.arboles)
        a.ardiendo && push!(puntos, (a.pos + V3(0.0, a.altura * 0.65, 0.0), 1.5 + a.copa / 4))
    end
    for b in p.sim.mundo.bodies
        b.ardiendo && push!(puntos, (b.position, 0.5))
    end
    # los más cercanos al foco primero (el dibujo tiene un número limitado de emisores)
    sort!(puntos, by = q -> len2(q[1] - p.foco))
    length(puntos) > 256 && resize!(puntos, 256)
    enviar!(p, MSG_FUEGOS, io -> begin
        write(io, UInt32(length(puntos)))
        for (q, f) in puntos
            wf(io, q.x - o.x); wf(io, q.y); wf(io, q.z - o.z); wf(io, f)
        end
    end)
end

function enviar_fluido!(p::Puente)
    f = p.sim.fluido; o = p.origen
    enviar!(p, MSG_FLUIDO, io -> begin
        write(io, UInt32(length(f.pos)))
        for q in f.pos
            wf(io, q.x - o.x); wf(io, q.y); wf(io, q.z - o.z)
        end
    end)
end

function enviar_eventos!(p::Puente)
    ev = p.sim.ambiente.eventos
    isempty(ev) && return
    o = p.origen
    enviar!(p, MSG_EVENTOS, io -> begin
        write(io, UInt32(length(ev)))
        for (tipo, q) in ev
            wstr(io, string(tipo)); wf(io, q.x - o.x); wf(io, q.y); wf(io, q.z - o.z)
        end
    end)
    empty!(ev)
end

"""
    paso_puente!(p, dt)

Atiende los comandos de Godot y le manda el estado. Llamar una vez por cuadro.
"""
function paso_puente!(p::Puente, dt::Real)
    while isready(p.comandos)
        ejecutar!(p, take!(p.comandos))
    end
    isempty(p.clientes) && return
    sim = p.sim
    o = origen_render(sim.infinito)
    if o != p.origen || p.forzar
        p.origen = o
        enviar!(p, MSG_ORIGEN, io -> (write(io, Float64(o.x)); write(io, Float64(o.z))))
        p.versionTerreno = -1; p.versionBosque = -1
        empty!(p.enviados)
        p.forzar = false
    end
    t = sim.terreno
    p.relojTerreno += dt; p.relojBosque += dt; p.relojFuegos += dt
    if p.versionTerreno < 0 || (t.version != p.versionTerreno && p.relojTerreno > 0.5) || p.relojTerreno > 2.0
        enviar_terreno!(p)
        enviar_agua!(p)
        p.climaEnviado = sim.ambiente.pasosAgua
        p.versionTerreno = t.version; p.relojTerreno = 0.0
    end
    if p.versionBosque < 0 || (sim.bosque.version != p.versionBosque && p.relojBosque > 0.5) || p.relojBosque > 5.0
        enviar_arboles!(p)
        p.versionBosque = sim.bosque.version; p.relojBosque = 0.0
    end
    enviar_cuerpos!(p)
    enviar_ambiente!(p)
    if p.relojFuegos > 0.2
        enviar_fuegos!(p)
        p.relojFuegos = 0.0
    end
    # el agua se recalcula 30 veces por segundo: se manda cada vez que cambia
    if sim.ambiente.pasosAgua != p.climaEnviado
        enviar_agua!(p)
        p.climaEnviado = sim.ambiente.pasosAgua
    end
    enviar_fluido!(p)
    enviar_eventos!(p)
end
