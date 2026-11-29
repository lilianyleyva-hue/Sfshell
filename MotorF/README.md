# MotorF (Julia) — motor de física + terreno generado + clima vivo

Traducción a **Julia** del motor de física F (Swift) más un generador de terreno con
**montañas, valles, ríos, lagos, cuevas, nubes, lluvia y nieve**, donde **todo afecta a todo**:
si llueve mucho se moja todo, el suelo se vuelve barro, los coches patinan y dejan roderas, los
ríos crecen y arrastran cosas, las laderas empapadas se deslizan, con frío los charcos se
congelan… y la física lo nota al instante porque el terreno **es** el suelo físico.

## Instalar en Debian

```bash
# 1. Julia (Debian ya no trae un paquete actual; usa el instalador oficial "juliaup")
curl -fsSL https://install.julialang.org | sh
source ~/.bashrc            # o abre otra terminal
julia --version             # 1.9 o más nuevo

# 2. Para el visor 3D (OpenGL). En la mayoría de equipos ya está:
sudo apt install libgl1 libglu1-mesa mesa-utils
```

## Modo completo: mundo infinito + Godot (recomendado)

Julia simula todo (física, química, líquidos, clima, bosque infinito) y **Godot 4** lo dibuja
con técnicas de juegos AAA (sombras por GPU con penumbra real, iluminación global, reflejos,
niebla volumétrica, miles de árboles instanciados, partículas). Se comunican por red local.

```bash
# 1) Instala Godot 4.2 o más nuevo (https://godotengine.org, versión "Standard", funciona en Debian)
# 2) Terminal 1: la simulación
cd MotorF
julia -t auto --project=. ejemplos/servidor.jl
# 3) Abre Godot → Importar → MotorF/godot/project.godot → F5
#    (o desde terminal: godot --path godot)
```

En Godot: clic derecho + ratón para mirar, WASD/QE para moverse (Shift rápido), **R** tormenta,
**T** tiempo x20, **H** +1 hora, **F** prender fuego donde miras, **G** echar agua, **B** caja,
**P** piedra, **X** talar árbol, **Y** sacudir árbol (caen frutas).

- `docs/EXTENDER.md`: cómo poner **sus IAs y sus cuerpos** (chimpancés).
- `docs/TECNICAS_AAA.md`: qué técnicas de juegos AAA se usan y dónde.

## Ejecutar (modo solo Julia)

```bash
cd MotorF

# Pruebas
julia --project=. -e 'using Pkg; Pkg.test()'

# Demo sin gráficos: sol → tormenta → helada → calor → explosión, con informes
julia -t auto --project=. ejemplos/demo.jl

# Visor 3D (la primera vez instala GLMakie, tarda unos minutos)
julia --project=. -e 'using Pkg; Pkg.add("GLMakie")'
julia -t auto --project=. ejemplos/visor.jl
```

`-t auto` usa todos los núcleos (el agua y el clima corren en paralelo).

Teclas del visor: **W/S** acelerar/frenar · **A/D** girar · **ESPACIO** freno de mano ·
**R** tormenta · **F** frío/calor · **E** explosión con cráter · **B** soltar pelota ·
**C** cámara libre/seguir · **T** clima x10 · **H** adelantar una hora.

## Usarlo en tu código

```julia
using MotorF

t   = generar_terreno(n = 256, dx = 2.5, semilla = 42)   # montañas, ríos, lagos, cuevas
w   = World()
amb = Ambiente(w, t; escalaTiempo = 60.0, hora = 8.0)     # 1 s real = 1 min de clima

coche   = make_car(w, V3(0.0, altura_en(t, 0, 0) + 0.6, 0.0))
persona = Character(w, V3(5.0, altura_en(t, 5, 0), 0.0))
caja    = add!(w, Body(BoxShape(V3(0.5, 0.5, 0.5)); position = V3(0, 30, 0), material = MAT.wood))

tormenta!(amb, 1.0)              # diluvio (nieva si hace frío)
amb.tempMedia = -8.0             # ola de frío

while true
    coche.throttle = 0.7
    update!(w, 1 / 60)           # física + clima + agua + terreno, todo junto
    r = resumen(amb)             # hora, T, lluvia, humedad, nieve, hielo, huellas...
end
```

El API del motor es el mismo que en Swift, en estilo Julia:
`FWorld → World`, `world.add(b) → add!(w, b)`, `world.update(deltaTime:) → update!(w, dt)`,
`world.raycast(from:direction:) → raycast(w, o, dir; maxDistance, ignore)`,
`FBody(.box(half:)...) → Body(BoxShape(half); ...)`, `FVehicle.makeCar → make_car`,
`FHingeJoint → HingeJoint`, etc. También puedes seguir usando un terreno por función:
`w.terrain = HeightTerrain((x, z) -> 0.1sin(x))`.

## El motor de física no se tocó

Se tradujo línea por línea: paso fijo de 1/120 s con interpolación, broadphase SAP + rejilla
estática, CCD especulativo, caché de contactos con *warm starting*, solver de impulsos
secuenciales (8 iteraciones), fricción de Coulomb con fricción antes que normal, fricción de
rodadura, restitución con umbral, sueño, triggers, juntas (rótula, bisagra con límites/motor/
fricción, soldadura, distancia/cuerda/muelle) que se rompen, flotación de Arquímedes por
collider, arrastre cuadrático del aire, vehículo por rayos con Pacejka, elipse de fricción, ABS,
control de tracción, Ackermann, estabilizadoras y aerodinámica, y el personaje.
Las partes que no venían en los archivos (vectores/cuaterniones, formas, cuerpos, colisiones y
rayos) se escribieron completas: esfera, cápsula, caja (SAT + recorte de caras, hasta 4
contactos) y plano.

Lo único que se **añadió** (todo hace la simulación más realista, nada la simplifica):

| Añadido | Efecto físico |
|---|---|
| Terreno como campo de distancia (SDF) | admite cuevas, salientes y roderas que cambian en vivo |
| Material del suelo por punto | roca, tierra, hierba, arena, barro, nieve, hielo, charco |
| `wetness` en cada cuerpo + `wetFriction` en cada material | lo mojado agarra menos (asfalto 0.9 → 0.6) |
| Agua y viento como campos locales | flotas en lagos/ríos, la corriente te arrastra, ráfagas en las cumbres |
| Densidad del aire según la temperatura | el aire frío frena más |
| Resistencia a la rodadura del suelo en el coche | el barro y la arena cuestan |
| Aquaplaning | lámina de agua + velocidad = menos agarre |
| Cargas sobre el suelo | coches y personas hunden barro y nieve (roderas, huellas) |

## Cómo se afecta todo

```
sol ─► temperatura ─► evaporación (mar, lagos, suelo húmedo, plantas) ─► vapor
vapor + viento + montañas (el aire sube, se enfría) ─► nubes ─► lluvia o nieve
lluvia ─► charcos ─► arroyos ─► ríos ─► lagos ─► mar   (y por las bocas de las cuevas)
agua que corre ─► arrastra tierra (erosión) y la deja al frenar ─► el terreno cambia de forma
lluvia ─► el suelo se empapa ─► barro: menos agarre, se hunde más, laderas que se deslizan
frío ─► charcos y lagos se congelan (puedes andar encima), nieve se acumula; calor ─► deshielo
vegetación ─► crece con agua y sol, muere con sequía/inundación/helada, sujeta la tierra
cuerpos ─► se mojan bajo la lluvia (no bajo techo ni en cuevas), se secan con sol y viento
coches/personas ─► roderas y huellas en barro y nieve, aplastan la hierba; la lluvia las borra
explosiones ─► cráter en el terreno + empuje físico
sol (hora, día, latitud) ─► sombras de montañas, nubes y objetos ─► suelo más frío a la sombra,
    menos evaporación, la nieve y el hielo duran más en umbría, las plantas crecen menos,
    lo mojado tarda más en secarse
```

### Sombras

`src/sombras.jl` calcula el sol real (`direccion_sol(hora, diaAnio, latitud)`) y la luz de cada
punto: pendiente × sombra de las montañas (con penumbra suave) × sombra de las nubes (cae
desplazada según dónde está el sol). `al_sol(amb, p)` dice si algo tapa el sol a un punto
(montaña, techo, otro objeto, cueva) y `sombra_de_cuerpo(amb, b)` da la sombra de cada objeto
sobre el suelo. Configura `Ambiente(...; latitud = 40.0, diaAnio = 172)`.

Iluminación realista: cada punto recibe luz del **cielo** (difusa y azulada, menor en valles y
grietas por la oclusión ambiental) y luz del **sol** (blanca a mediodía, anaranjada al
amanecer/atardecer). Una sombra es "solo luz del cielo": azulada, nunca negra, y casi
invisible cuando está nublado. Las sombras de los objetos tienen su **forma real**
(`sombra_poligono`): la silueta se proyecta por el rayo de sol sobre el terreno, con umbra nítida
y penumbra que se ensancha con la distancia (el sol mide 0.53°).
Los objetos se iluminan vértice a vértice: a cada punto le da el sol solo si nada se interpone
(montaña, nube, otro objeto u otra parte de sí mismo; la carrocería da sombra a las ruedas),
reciben luz del cielo según hacia dónde miran y un poco de luz rebotada del suelo. Debajo de lo
que está apoyado hay sombra de contacto, que se ve incluso nublado.

## Archivos

| Archivo | Contenido |
|---|---|
| `src/matematicas.jl` | V3, M3, cuaterniones |
| `src/formas.jl` | materiales, formas, colliders, cuerpos |
| `src/colision.jl` | contactos, terreno SDF, rayos |
| `src/juntas.jl` | rótula, bisagra, soldadura, distancia |
| `src/mundo.jl` | mundo, broadphase, solver, flotación, aire, consultas |
| `src/vehiculo.jl` | coche realista |
| `src/personaje.jl` | personaje |
| `src/ruido.jl` | Perlin, fBm, crestas |
| `src/terreno.jl` | generador: relieve, suelo, cuevas, huellas, materiales |
| `src/hidrologia.jl` | agua que corre, erosión, deslizamientos |
| `src/ambiente.jl` | clima y acoplamiento con la física |
| `src/sombras.jl` | sol, luz y sombras (montañas, nubes, objetos) |
| `src/quimica.jl` | sustancias con propiedades reales, calor, fuego, rayos, pudrición |
| `src/infinito.jl` | mundo infinito (ventana deslizante, deltas, cuerpos congelados) |
| `src/bosque.jl` | bosque: árboles con física, frutas, fuego, sombra y lluvia bajo las copas |
| `src/fluidos.jl` | agua como líquido (partículas PBF) acoplada a ríos y objetos |
| `src/puente.jl` | simulación completa + protocolo con Godot |
| `godot/` | proyecto de Godot 4 que dibuja el mundo |
