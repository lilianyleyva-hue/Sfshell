# Técnicas de juegos AAA usadas (y dónde)

La idea de los juegos grandes es siempre la misma: **simular y dibujar con todo detalle solo
lo que importa ahora** (lo cercano, lo que se mueve, lo que se ve) y usar versiones baratas
pero creíbles de todo lo demás, sin que se note. Esto es lo que usa este proyecto:

## Mundo

| Técnica | Qué hace | Dónde |
|---|---|---|
| Generación procedural determinista | El mundo sale de una semilla y funciones de ruido: no se guarda, se calcula donde hace falta. Misma semilla = mismo mundo | `infinito.jl` (`relieve_global`) |
| Streaming por ventana deslizante | Solo existe con detalle una ventana alrededor del foco; al moverte se genera lo que entra (en paralelo) | `infinito.jl` (`seguir!`, `desplazar!`) |
| Persistencia por deltas | Lo que cambió (cráteres, árboles quemados, charcos) se recuerda al salir de la ventana; lo que no cambió no ocupa memoria | `MundoInfinito.memoria`, `Bosque.memoria` |
| Congelar entidades lejanas | Cuerpos fuera de la ventana se guardan quietos y vuelven igual | `gestionar_cuerpos_lejanos!` |
| Origen flotante | Godot usa float32: todo se manda relativo a un origen que se mueve con la acción, así no tiembla a kilómetros | `origen_render`, `MSG_ORIGEN` |
| Erosión "falsa" por ruido + erosión real local | Ruido con derivadas (estilo Íñigo Quílez) da valles y crestas creíbles al instante; el agua real termina el trabajo | `fbm_erosionado`, `hidrologia.jl` |

## Física

| Técnica | Dónde |
|---|---|
| Paso fijo (1/120 s) + interpolación para el dibujo | `mundo.jl` `update!` |
| Broadphase sweep-and-prune + rejilla para estáticos | `mundo.jl` |
| Islas de sueño (los cuerpos quietos no se calculan) | `mundo.jl` |
| CCD especulativo (nada atraviesa nada a alta velocidad) | `mundo.jl` |
| Warm starting y caché de contactos | `mundo.jl` |
| Proxies de física solo cerca (árboles: tronco + ramas como cápsulas a menos de 60 m) | `bosque.jl` |
| LOD de simulación (las frutas lejanas no se simulan al caer) | `soltar_fruta!` |

## Líquidos

| Técnica | Dónde |
|---|---|
| Aguas someras por rejilla para ríos, lagos y mar (barato, kilómetros) | `hidrologia.jl` |
| Partículas PBF solo donde el agua salpica, cae o se derrama | `fluidos.jl` |
| Conversión entre los dos (las partículas que se calman vuelven al río: se conserva el agua) | `absorber!` |
| Olas que siguen la corriente real en el shader | `godot/agua.gdshader` |

## Química y materiales

| Técnica | Dónde |
|---|---|
| Propiedades macroscópicas reales (densidad, calor específico, ignición, calor de combustión) en vez de átomos | `quimica.jl` `SUSTANCIAS` |
| Autómata celular de fuego con viento, pendiente y humedad (modelo tipo Rothermel simplificado) | `paso_fuego_suelo!` |
| Fuentes de calor agrupadas (radiación aproximada) | `FuenteCalor` |

## Dibujo (Godot 4)

| Técnica | Dónde |
|---|---|
| Terreno por textura de alturas desplazada en GPU (actualizar = subir una textura) | `godot/terreno.gdshader` |
| Sombras en cascada (4 cortes) con penumbra del tamaño real del sol (PCSS) | `cliente.gd` (`light_angular_distance = 0.53`) |
| Iluminación global en tiempo real (SDFGI), SSAO, SSIL, reflejos SSR | `cliente.gd` `crear_entorno` |
| Niebla volumétrica (neblina del amanecer, lluvia) | `cliente.gd` |
| Instancing (MultiMesh): miles de árboles en una llamada de dibujo | `cliente.gd` `crear_bosque` |
| Viento y translucidez de hojas en shader | `godot/copa.gdshader` |
| Partículas por GPU con colisión contra un mapa de alturas (no llueve bajo los árboles) | `cliente.gd` `crear_particulas` |
| Solo se manda lo que cambia: la forma de un cuerpo una vez, luego solo su posición | `puente.jl` |
| Tonemapping ACES + glow (fuego HDR) | `cliente.gd` |

## Siguientes pasos para aún más calidad (si hace falta)

- **Árboles reales**: reemplazar las mallas de tronco/copa por modelos .glb con LOD e
  impostores (billboards) a distancia.
- **Terreno más fino**: clipmaps (varias ventanas anidadas a distinta resolución) para ver
  montañas lejanas con detalle bajo.
- **Nubes volumétricas**: shader de cielo con ray-marching usando la cobertura que ya calcula
  Julia.
- **Hilos dedicados**: correr el clima en un hilo aparte del paso de física (`Threads.@spawn`).
