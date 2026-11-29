# Cómo poner sus IAs y sus cuerpos (chimpancés)

El motor pone la física; ustedes ponen los cuerpos y las IAs. Hay tres puntos de enganche.

## 1. Cuerpos (en Julia)

Un chimpancé es un conjunto de cuerpos rígidos unidos con juntas, por ejemplo:

```julia
using MotorF
sim = crear_simulacion(semilla = 7)
w = sim.mundo
p0 = sim.infinito.foco + V3(0, altura_en(sim.terreno, sim.infinito.foco.x, sim.infinito.foco.z) + 1.2, 0)

torso = Body(CapsuleShape(0.18, 0.2); position = p0, name = "torso")
asignar_sustancia!(torso, :carne; combustible = 0.0)   # propiedades térmicas de un cuerpo vivo
set_mass!(torso, 25.0)
torso.tipo = "chimpance"          # Godot lo dibujará con su modelo (ver punto 3)
add!(w, torso)

brazo = Body(CapsuleShape(0.05, 0.25); position = p0 + V3(0.3, 0.1, 0))
asignar_sustancia!(brazo, :carne; combustible = 0.0); set_mass!(brazo, 3.0)
brazo.tipo = "chimpance_brazo"
add!(w, brazo)
hombro = HingeJoint(torso, brazo, p0 + V3(0.2, 0.15, 0), V3(0, 0, 1))
hombro.motorEnabled = true        # sus músculos: velocidad y par del motor
hombro.maxMotorTorque = 150.0
add!(w, hombro)
```

Juntas disponibles: `BallJoint` (hombro/cadera), `HingeJoint` (codo/rodilla, con límites y
motor), `FixedJoint`, `DistanceJoint` (cuerda/muelle). Todas pueden romperse (`breakForce`).

## 2. IAs (en Julia)

Una IA es cualquier objeto con `physics_update!(ia, dt, mundo)`: se ejecuta cada paso de física
(120 por segundo), antes de resolver los contactos.

```julia
mutable struct MiChimpance
    torso::Body
    hombro::HingeJoint
end

function MotorF.physics_update!(c::MiChimpance, dt::Float64, w::World)
    # SENTIDOS (todo lo que el motor sabe):
    p = c.torso.position
    suelo = raycast(w, p, V3(0, -1, 0); maxDistance = 2.0, ignore = c.torso)   # ¿qué hay debajo?
    arboles = arboles_cerca(sim.bosque, p, 15.0)                               # árboles, frutas
    agua, corriente = water_at(w, p)                                            # ¿río?
    viento = wind_at(w, p)
    luz = luz_en(sim.ambiente, p.x, p.z)                                        # sol/sombra
    temp = sim.terreno.temperatura[MotorF.indice(sim.terreno, p.x), MotorF.indice_z(sim.terreno, p.z)]
    lluvia = lluvia_en(sim.ambiente, p.x, p.z)
    # DECIDIR y ACTUAR (solo con fuerzas y motores: la física hace el resto)
    c.hombro.motorSpeed = 2.0
    apply_force!(c.torso, V3(0, 0, 50))
end

add!(w, MiChimpance(torso, hombro))
```

Acciones útiles del bosque: `sacudir!(bosque, arbol, fuerza)` (caen frutas),
`tomar_fruta!(bosque, arbol)`, `derribar!(bosque, arbol)`, `arbol_de(bosque, cuerpo)` (¿a qué
árbol pertenece la rama que toco?). El fuego: `encender!(ambiente, p)`. El agua:
`emitir!(sim.fluido, p, v, n)`.

Eventos que pasan en el mundo (rayos, salpicaduras, árboles que caen, frutas podridas):
`sim.ambiente.eventos` (lista de `(tipo, posición)`; el puente la vacía al mandarla a Godot,
así que léanla antes de `paso_puente!`).

## 3. Modelos 3D (en Godot)

En `godot/cliente.gd`:

```gdscript
var ESCENAS_CUERPO := {
	"chimpance": "res://modelos/chimpance.tscn",
	"chimpance_brazo": "res://modelos/brazo.tscn",
}
```

Cada cuerpo con ese `tipo` se dibuja con su escena (se mueve con la física). Si el script del
modelo tiene `func estado_fisico(datos: Dictionary)`, recibe cada cuadro
`mojado`, `temperatura`, `ardiendo`, `carbonizado`, `estado` (para pelo mojado, etc.).

## 4. Comandos desde Godot

```julia
registrar_comando!(puente, "orden", (sim, args) -> println("orden: ", args))
```

y en Godot: `enviar("orden ir_al_rio 3")`.
