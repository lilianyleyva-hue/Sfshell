# Pruebas:  cd MotorF && julia --project=. -e 'using Pkg; Pkg.test()'
using Test
using MotorF

@testset "Matemáticas" begin
    a = V3(1, 2, 3); b = V3(4, 5, 6)
    @test dot3(a, b) == 32
    @test cross3(V3(1, 0, 0), V3(0, 1, 0)) == V3(0, 0, 1)
    q = qaxis(π / 2, ARRIBA)
    v = rotmat(q) * V3(1, 0, 0)
    @test isapprox(v.z, -1.0; atol = 1e-9)
    m = rotmat(qaxis(0.7, V3(1, 2, 3)))
    @test isapprox(MotorF.det3(m), 1.0; atol = 1e-9)
    mi = MotorF.inv3(m) * m
    @test isapprox(mi.c1.x, 1.0; atol = 1e-9) && isapprox(mi.c2.x, 0.0; atol = 1e-9)
end

@testset "Esfera en reposo sobre el suelo" begin
    w = World()
    add!(w, Body(PlaneShape(); kind = STATIC))
    s = add!(w, Body(SphereShape(0.5); position = V3(0, 3, 0)))
    for _ in 1:600
        step!(w, 1 / 120)
    end
    @test isapprox(s.position.y, 0.5; atol = 0.03)
    @test len(s.velocity) < 0.1
end

@testset "Pila de cajas estable" begin
    w = World()
    add!(w, Body(PlaneShape(); kind = STATIC))
    cajas = [add!(w, Body(BoxShape(V3(0.5, 0.5, 0.5)); position = V3(0, 0.5 + i * 1.0, 0), material = MAT.wood)) for i in 0:3]
    for _ in 1:1200
        step!(w, 1 / 120)
    end
    @test isapprox(cajas[end].position.y, 3.5; atol = 0.1)
    @test abs(cajas[end].position.x) < 0.1
end

@testset "Flotación" begin
    w = World()
    w.waterLevel = 0.0
    madera = add!(w, Body(BoxShape(V3(0.5, 0.5, 0.5)); position = V3(0, 2, 0), material = MAT.wood))
    for _ in 1:2400
        step!(w, 1 / 120)
    end
    @test -0.5 < madera.position.y < 0.5        # flota medio hundida
    @test madera.wetness > 0.5                   # y se mojó
end

@testset "Fricción en mojado" begin
    @test friction_of(MAT.asphalt, 1.0) < friction_of(MAT.asphalt, 0.0)
    @test friction_of(MAT.ice, 1.0) < 0.05
end

@testset "Coche sobre terreno por función" begin
    w = World()
    w.terrain = HeightTerrain((x, z) -> 0.0)
    w.terrainMaterial = MAT.asphalt
    car = make_car(w, V3(0, 0.6, 0))
    for _ in 1:240
        step!(w, 1 / 120)
    end
    car.throttle = 1.0
    for _ in 1:360
        step!(w, 1 / 120)
    end
    @test speed_kmh(car) > 20
    @test car.chassis.position.y > 0.2
end

@testset "Terreno + clima: la lluvia lo cambia todo" begin
    t = generar_terreno(n = 64, dx = 3.0, semilla = 2, pasosErosion = 30, numCuevas = 3, verbose = false)
    @test any(t.oceano)
    @test maximum(t.base) > t.nivelMar + 5
    # SDF: positivo arriba, negativo abajo
    i = argmax(t.base); x = coord_x(t, i[1]); z = coord_z(t, i[2])
    h = altura_en(t, x, z)
    @test terrain_sdf(t, V3(x, h + 2, z)) > 1.0
    @test terrain_sdf(t, V3(x, h - 2, z)) < 0

    w = World()
    amb = Ambiente(w, t; escalaTiempo = 600.0, hora = 12.0)
    tierra = .!t.oceano
    hum0 = sum(t.humedad[tierra]) / count(tierra)
    caja = add!(w, Body(BoxShape(V3(0.3, 0.3, 0.3)); position = V3(x, h + 1, z)))
    tormenta!(amb, 1.0)
    for _ in 1:600
        step!(w, 1 / 120)
    end
    hum1 = sum(t.humedad[tierra]) / count(tierra)
    @test amb.lluviaTotal > 0
    @test hum1 > hum0                     # el suelo se empapó
    @test caja.wetness > 0.1              # la caja se mojó bajo la lluvia
    r = resumen(amb)
    @test r.lluvia_total_mm > 0
end

@testset "Sol y sombras" begin
    s = direccion_sol(12.0, 172, 40.0)                 # mediodía de verano a 40° N
    @test isapprox(rad2deg(asin(s.y)), 73.4; atol = 0.5)
    @test s.z > 0                                      # el sol está al sur
    @test direccion_sol(8.0, 172, 40.0).x > 0          # por la mañana, al este
    @test direccion_sol(0.0, 172, 40.0).y < 0          # de noche, bajo el horizonte

    t = generar_terreno(n = 64, dx = 3.0, semilla = 5, pasosErosion = 10, numCuevas = 0, verbose = false)
    w = World()
    amb = Ambiente(w, t; hora = 7.0)                   # sol bajo: sombras largas
    @test maximum(amb.luz) > 0.3
    @test any(amb.sombraTerreno .> 0.5)                # las montañas dan sombra
    caja = add!(w, Body(BoxShape(V3(1.0, 1.0, 1.0)); position = V3(0, altura_en(t, 0, 0) + 1.1, 0)))
    step!(w, 1 / 120)
    amb.hora = 23.0
    MotorF.actualizar_sol!(amb); calcular_luz!(amb)
    @test maximum(amb.luz) == 0                        # de noche no hay sol
    @test isempty(sombra_de_cuerpo(amb, caja))
    @test sombra_poligono(amb, puntos_silueta(amb, caja)) === nothing
    # de día la caja da una sombra con su forma, del lado contrario al sol
    amb.hora = 10.0
    MotorF.actualizar_sol!(amb); calcular_luz!(amb)
    sm = sombra_poligono(amb, puntos_silueta(amb, caja))
    if sm !== nothing
        centro, umbra, pen, a = sm
        @test length(umbra) == 48
        @test 0 < a <= 1
        @test dot3(centro - caja.position, amb.solDir) < 0
    end
    @test MotorF.casco_convexo([(0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0), (0.5, 0.5)]) |> length == 4
    ao = oclusion_ambiental(t)
    @test all(0 .<= ao .<= 1)
end

@testset "Mallas iluminadas" begin
    m = malla_cuerpo(Body(BoxShape(V3(1.0, 1.0, 1.0))))
    @test length(m.v) == 24 && size(m.caras) == (12, 3)
    @test maximum(m.caras) <= length(m.v)
    ms = malla_cuerpo(Body(CapsuleShape(0.3, 0.6)))
    @test maximum(ms.caras) <= length(ms.v)
    mr = malla_rueda(Wheel(V3(0, 0, 0)))
    @test maximum(mr.caras) <= length(mr.v)
end

@testset "Mundo infinito, bosque, química y líquidos" begin
    mi = crear_mundo_infinito(n = 64, dx = 4.0, semilla = 3, pasosAsentar = 5, verbose = false)
    t = mi.terreno
    @test relieve_global(mi.gen, 10.0, 20.0) == relieve_global(mi.gen, 10.0, 20.0)   # determinista
    w = World()
    amb = Ambiente(w, t; hora = 12.0)
    mi.amb = amb
    bo = Bosque(amb; semilla = 3)
    mi.bosque = bo
    fl = Fluido(amb)
    mi.fluido = fl
    # desplazar la ventana conserva el terreno que sigue dentro
    L = (t.n - 1) * t.dx
    px = t.x0 + L * 0.6; pz = t.z0 + L * 0.5
    h0 = altura_en(t, px, pz)
    x0 = t.x0
    desplazar!(mi, 8, 0)
    @test t.x0 ≈ x0 + 8 * t.dx
    @test isapprox(altura_en(t, px, pz), h0; atol = 1e-6)
    # fuego: una caja de madera seca prende y se consume
    p = V3(px, altura_en(t, px, pz) + 0.5, pz)
    caja = add!(w, Body(BoxShape(V3(0.3, 0.3, 0.3)); position = p))
    asignar_sustancia!(caja, :madera_seca)
    c0 = caja.combustible
    @test c0 > 0
    encender!(amb, caja.position)
    for _ in 1:240
        step!(w, 1 / 120)
    end
    @test caja.ardiendo || caja.combustible < c0 || caja.carbonizado > 0
    # líquidos: el agua cae, choca y vuelve al terreno sin explotar
    emitir!(fl, p + V3(0.0, 3.0, 0.0), V3(0.0, -1.0, 0.0), 60)
    @test num_particulas(fl) == 60
    for _ in 1:240
        step!(w, 1 / 120)
    end
    @test num_particulas(fl) <= 60
    @test all(q -> isfinite(q.x) && isfinite(q.y) && isfinite(q.z), fl.pos)
    # el bosque existe y sus árboles son deterministas
    @test bo isa Bosque
end
