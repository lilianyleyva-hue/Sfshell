# MotorF.jl — Motor de física F + generador de terreno + clima vivo (12/12)
#
# Traducción a Julia del motor de física F (Swift) sin quitarle nada: mismo solver de impulsos
# secuenciales con warm starting, fricción de Coulomb + rodadura, CCD especulativo, juntas que se
# rompen, vehículo Pacejka, personaje, flotación y aire. Encima, un terreno generado (montañas,
# valles, ríos, lagos, cuevas) que ES el suelo físico, y un clima donde todo afecta a todo.

module MotorF

using Random

include("matematicas.jl")
include("formas.jl")
include("colision.jl")
include("juntas.jl")
include("mundo.jl")
include("vehiculo.jl")
include("personaje.jl")
include("ruido.jl")
include("terreno.jl")
include("hidrologia.jl")
include("ambiente.jl")
include("sombras.jl")
include("quimica.jl")
include("infinito.jl")
include("bosque.jl")
include("fluidos.jl")
include("puente.jl")

# Matemáticas
export V3, Q, M3, CERO, ARRIBA, Q_ID, M3_ID, M3_ZERO, dot3, cross3, len, len2, normalize3,
       qaxis, qslerp, qconj, rotmat, qrotate, basis, lerp, smoothstep
# Materiales, formas y cuerpos
export Material, MAT, friction_of, mixmat, Shape, SphereShape, BoxShape, CapsuleShape, PlaneShape,
       SPHERE, BOX, CAPSULE, PLANE, Collider, Body, BodyType, DYNAMIC, STATIC, KINEMATIC,
       add_collider!, set_mass!, set_center_of_mass!, origin_position, render_origin, velocity_at,
       apply_force!, apply_impulse!, apply_torque!, wake!, AABB
# Mundo
export World, add!, remove!, update!, step!, refresh!, static_changed!, wake_all!, raycast,
       query_bodies, explosion!, HeightTerrain, ContactInfo, RayHit, TerrainLoad, water_at, wind_at,
       terrain_material_at, terrain_sdf, terrain_normal, terrain_material, physics_update!
# Juntas
export Joint, BallJoint, HingeJoint, FixedJoint, DistanceJoint, hinge_angle
# Vehículo y personaje
export Vehicle, Wheel, Drivetrain, REAR_WHEEL, FRONT_WHEEL, ALL_WHEEL, make_car, add_wheel!,
       wheel_transform, speed_kmh, is_skidding, Character, feet_position
# Terreno y clima
export Perlin, noise2, noise3, fbm2, ridged2, Terreno, generar_terreno, altura_en, en_cueva,
       color_celda, coord_x, coord_z, huella_en, paso_agua!, paso_deslizamientos!,
       Ambiente, tormenta!, resumen, crater!, explosion_con_crater!, lluvia_en, nubes_cobertura,
       paso_ambiente!, HDX, HT
# Sol y sombras
export direccion_sol, luz_en, al_sol, sombra_de_cuerpo, calcular_luz!, iluminacion, oclusion_ambiental,
       color_iluminado, puntos_silueta, puntos_ruedas, sombra_poligono, sombra_contacto,
       Malla, malla_cuerpo, malla_rueda, visibilidad_sol, iluminar_vertices!
# Química, calor y fuego
export Sustancia, SUSTANCIAS, sustancia, asignar_sustancia!, encender!, paso_quimica!, FuenteCalor
# Mundo infinito
export GenMundo, MundoInfinito, crear_mundo_infinito, seguir!, desplazar!, relieve_global, origen_render,
       dentro_ventana
# Bosque
export Especie, ESPECIES, Arbol, Bosque, arboles_cerca, arbol_de, sacudir!, tomar_fruta!, soltar_fruta!, derribar!
# Líquidos
export Fluido, emitir!, verter!, num_particulas
# Simulación completa y Godot
export Simulacion, crear_simulacion, avanzar!, Puente, registrar_comando!, paso_puente!

end # module
