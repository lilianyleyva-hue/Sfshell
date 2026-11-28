# demo.jl — Prueba sin gráficos: genera el mundo, mete un coche, una persona, cajas y pelotas,
# y simula sol → tormenta → helada mostrando cómo cambia todo.
#
#   cd MotorF
#   julia -t auto --project=. ejemplos/demo.jl

using MotorF

"Busca un sitio llano y seco cerca del centro."
function buscar_llano(t::Terreno)
    n = t.n
    mejor = (Inf, 1, 1)
    c = n ÷ 2
    for k in (c - n ÷ 4):(c + n ÷ 4), i in (c - n ÷ 4):(c + n ÷ 4)
        alt = t.base[i, k] - t.nivelMar
        (alt < 3 || t.agua[i, k] > 0.01 || t.oceano[i, k]) && continue
        pend = abs(t.base[i + 1, k] - t.base[i - 1, k]) + abs(t.base[i, k + 1] - t.base[i, k - 1])
        pend < mejor[1] && (mejor = (pend, i, k))
    end
    return coord_x(t, mejor[2]), coord_z(t, mejor[3])
end

println("== Generando terreno ==")
@time t = generar_terreno(n = 192, dx = 2.5, semilla = 7, pasosErosion = 200, numCuevas = 16)

w = World()
amb = Ambiente(w, t; escalaTiempo = 120.0, hora = 10.0)

x, z = buscar_llano(t)
h = altura_en(t, x, z)
coche = make_car(w, V3(x, h + 0.6, z))
persona = Character(w, V3(x + 6, altura_en(t, x + 6, z) + 0.05, z))
for j in 1:4
    add!(w, Body(BoxShape(V3(0.4, 0.4, 0.4)); position = V3(x - 6, altura_en(t, x - 6, z + j) + 0.5 + 0.0, z + j * 1.2),
                 material = MAT.wood))
end
for j in 1:3
    add!(w, Body(SphereShape(0.3); position = V3(x + j * 2.0, h + 4.0, z - 6), material = MAT.rubber))
end

function simular!(segundos; acelerar = 0.0, girar = 0.0)
    pasos = round(Int, segundos * 60)
    for s in 1:pasos
        coche.throttle = acelerar
        coche.steer = girar
        persona.moveInput = V3(1.0, 0.0, 0.0)
        update!(w, 1 / 60)
    end
end

function informe(titulo)
    r = resumen(amb)
    pc = coche.chassis.position
    mat = terrain_material_at(w, pc - V3(0.0, 0.5, 0.0))
    println("\n── ", titulo, " ──")
    println("  hora $(r.hora)  día $(r.dia)  T=$(r.temperatura) °C  viento=$(r.viento) m/s  nubes=$(r.nubes)")
    println("  lluvia máx=$(r.lluvia_max_mm_h) mm/h  total=$(r.lluvia_total_mm) mm  agua en tierra=$(r.agua_tierra_m3) m³")
    println("  humedad suelo=$(r.humedad_media)  nieve=$(r.nieve_media_cm) cm  hielo=$(r.celdas_hielo) celdas  vegetación=$(r.vegetacion_media)")
    println("  coche: $(round(speed_kmh(coche), digits = 1)) km/h  agarre del suelo=$(round(mat.friction, digits = 2))  mojado=$(round(coche.chassis.wetness, digits = 2))")
    println("  roderas/huellas: $(r.baldosas_huellas) baldosas, $(r.pisadas) pisadas que hundieron el suelo")
end

informe("Inicio (día soleado)")
simular!(10; acelerar = 0.5, girar = 0.25)
informe("10 s conduciendo en seco")

tormenta!(amb, 1.0)
simular!(30; acelerar = 0.5, girar = 0.25)
informe("Tormenta fuerte (30 s = 1 h de clima)")

tormenta!(amb, 0.0)
amb.tempMedia = -10.0
simular!(30; acelerar = 0.3, girar = -0.2)
informe("Ola de frío: charcos que se congelan, nieve en vez de lluvia")

amb.tempMedia = 18.0
simular!(30)
informe("Vuelve el calor: deshielo, el suelo se seca")

explosion_con_crater!(amb, V3(x + 15, h, z + 15), 6.0, 4000.0)
simular!(2)
println("\nExplosión: cráter abierto en ($(x + 15), $(z + 15)), altura ahora = ",
        round(altura_en(t, x + 15, z + 15), digits = 2), " m")
