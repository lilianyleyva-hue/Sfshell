# servidor.jl — Mundo infinito con bosque, química, líquidos y clima, dibujado por Godot.
#
#   1) Terminal 1:  cd MotorF && julia -t auto --project=. ejemplos/servidor.jl
#   2) Abre godot/project.godot con Godot 4 y pulsa F5 (o: godot --path godot)
#
# Aquí es donde ustedes conectan sus IAs y los cuerpos de los chimpancés: mira docs/EXTENDER.md.

using MotorF

sim = crear_simulacion(semilla = 7)
pu = Puente(sim; puerto = 9050)

# ── Ejemplo de comando propio: desde Godot, enviar("hola 3") ──
registrar_comando!(pu, "hola", (sim, args) -> println("Hola desde Godot: ", args))

println("Esperando a Godot en 127.0.0.1:9050 (abre godot/project.godot y pulsa F5)...")
let ultimo = time()
    while true
        ahora = time()
        dt = min(ahora - ultimo, 0.1)
        ultimo = ahora
        # ── aquí van sus IAs: leer sentidos, decidir y mover los cuerpos (antes de avanzar) ──
        avanzar!(sim, dt; foco = pu.foco)
        paso_puente!(pu, dt)
        sleep(max(0.001, 1 / 60 - (time() - ahora)))
    end
end
