extends CharacterBody3D
## Jugador en primera persona con cámara corporal (found footage).

signal ruido_emitido(posicion: Vector3, nivel: float) # Para la IA enemiga

@export_group("Movimiento")
@export var velocidad_caminar: float = 2.6
@export var velocidad_correr: float = 4.8
@export var velocidad_agachado: float = 1.3
@export var aceleracion: float = 14.0

@export_group("Cuerpo")
@export var altura_pie: float = 1.8
@export var altura_agachado: float = 1.0
@export var ojos_pie: float = 1.65
@export var ojos_agachado: float = 0.9

@export_group("Cámara")
@export var sensibilidad: float = 0.0022
@export var balanceo_vertical: float = 0.045
@export var balanceo_lateral: float = 0.03
@export var balanceo_giro_grados: float = 0.9

@onready var colision: CollisionShape3D = $Colision
@onready var cabeza: Node3D = $Cabeza
@onready var balanceo: Node3D = $Cabeza/Balanceo
@onready var punto_rec: Label = $Interfaz/Raiz/PuntoREC
@onready var tiempo_label: Label = $Interfaz/Raiz/Tiempo
@onready var medidor: ProgressBar = $Interfaz/Raiz/MedidorRuido

var agachado: bool = false
var corriendo: bool = false
var nivel_ruido: float = 0.0

var _capsula: CapsuleShape3D
var _gravedad: float = 9.8
var _fase_paso: float = 0.0
var _ultimo_paso: int = -1
var _intensidad: float = 0.0
var _hundimiento: float = 0.0
var _inercia_giro: float = 0.0
var _tiempo_grabacion: float = 0.0
var _reloj: float = 0.0
var _en_suelo_antes: bool = true


func _ready() -> void:
	add_to_group("jugador")
	_gravedad = ProjectSettings.get_setting("physics/3d/default_gravity")

	# Copia propia de la cápsula para poder cambiar su altura
	_capsula = colision.shape.duplicate()
	colision.shape = _capsula
	_capsula.height = altura_pie
	colision.position.y = altura_pie * 0.5
	cabeza.position.y = ojos_pie

	_crear_controles()
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


# Registra las teclas si no existen en el Mapa de Entrada
func _crear_controles() -> void:
	var teclas := {
		"mover_adelante": KEY_W,
		"mover_atras": KEY_S,
		"mover_izquierda": KEY_A,
		"mover_derecha": KEY_D,
		"correr": KEY_SHIFT,
		"agacharse": KEY_CTRL,
	}
	for accion: String in teclas:
		if InputMap.has_action(accion):
			continue
		InputMap.add_action(accion)
		var evento := InputEventKey.new()
		evento.physical_keycode = teclas[accion]
		InputMap.action_add_event(accion, evento)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		rotate_y(-event.relative.x * sensibilidad)
		cabeza.rotation.x = clampf(
			cabeza.rotation.x - event.relative.y * sensibilidad,
			deg_to_rad(-80.0), deg_to_rad(80.0))
		# La cámara se ladea un poco al girar rápido
		_inercia_giro = clampf(_inercia_giro + event.relative.x * 0.0004, -0.05, 0.05)
	elif event.is_action_pressed("ui_cancel"):
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	elif event is InputEventMouseButton and event.pressed:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _physics_process(delta: float) -> void:
	_actualizar_agachado(delta)

	var entrada := Input.get_vector(
		"mover_izquierda", "mover_derecha", "mover_adelante", "mover_atras")
	var direccion := (transform.basis * Vector3(entrada.x, 0.0, entrada.y)).normalized()

	# Solo se puede correr hacia adelante y de pie
	corriendo = Input.is_action_pressed("correr") and entrada.y < -0.1 and not agachado

	var velocidad := velocidad_caminar
	if agachado:
		velocidad = velocidad_agachado
	elif corriendo:
		velocidad = velocidad_correr

	velocity.x = move_toward(velocity.x, direccion.x * velocidad, aceleracion * delta)
	velocity.z = move_toward(velocity.z, direccion.z * velocidad, aceleracion * delta)
	if not is_on_floor():
		velocity.y -= _gravedad * delta

	var velocidad_caida := -velocity.y
	move_and_slide()

	# Golpe al aterrizar
	if is_on_floor() and not _en_suelo_antes and velocidad_caida > 2.0:
		_hundimiento = clampf(velocidad_caida * 0.025, 0.0, 0.18)
		_hacer_ruido(clampf(velocidad_caida * 15.0, 0.0, 100.0))
	_en_suelo_antes = is_on_floor()


func _actualizar_agachado(delta: float) -> void:
	if Input.is_action_pressed("agacharse"):
		agachado = true
	elif agachado:
		# Solo se levanta si no hay techo encima
		var subida := Vector3.UP * (altura_pie - altura_agachado)
		agachado = test_move(global_transform, subida)

	_capsula.height = altura_agachado if agachado else altura_pie
	colision.position.y = _capsula.height * 0.5

	var ojos := ojos_agachado if agachado else ojos_pie
	cabeza.position.y = lerpf(cabeza.position.y, ojos, 1.0 - exp(-10.0 * delta))


# La cámara y la interfaz van en _process para que se vean fluidas
func _process(delta: float) -> void:
	_reloj += delta
	_tiempo_grabacion += delta
	_actualizar_balanceo(delta)
	_actualizar_ruido(delta)
	_actualizar_interfaz()


func _actualizar_balanceo(delta: float) -> void:
	var real := get_real_velocity() # Contra una pared no hay balanceo
	var rapidez := Vector2(real.x, real.z).length()
	var caminando := is_on_floor() and rapidez > 0.3

	var objetivo := 0.0
	if caminando:
		objetivo = 1.6 if corriendo else (0.6 if agachado else 1.0)
		_fase_paso += rapidez * delta * (2.0 if corriendo else 2.2)

		# Un paso ocurre en cada punto más bajo del balanceo
		var paso := floori((_fase_paso * 2.0 - 1.5 * PI) / TAU)
		if paso != _ultimo_paso:
			_ultimo_paso = paso
			_hacer_ruido(85.0 if corriendo else (12.0 if agachado else 40.0))

	_intensidad = lerpf(_intensidad, objetivo, 1.0 - exp(-8.0 * delta))
	_hundimiento = lerpf(_hundimiento, 0.0, 1.0 - exp(-6.0 * delta))
	_inercia_giro = lerpf(_inercia_giro, 0.0, 1.0 - exp(-7.0 * delta))

	var respiracion := sin(_reloj * 1.7) * 0.006
	var x := cos(_fase_paso) * balanceo_lateral * _intensidad
	var y := sin(_fase_paso * 2.0) * balanceo_vertical * _intensidad
	balanceo.position = Vector3(x, y + respiracion - _hundimiento, 0.0)

	# Ladeo al caminar de lado (velocidad en ejes locales)
	var lateral := (global_transform.basis.inverse() * real).x
	balanceo.rotation.z = cos(_fase_paso) * deg_to_rad(balanceo_giro_grados) * _intensidad \
		- lateral * 0.006 - _inercia_giro
	balanceo.rotation.x = sin(_fase_paso * 2.0) * 0.006 * _intensidad - _hundimiento * 0.4


func _hacer_ruido(nivel: float) -> void:
	nivel_ruido = maxf(nivel_ruido, nivel)
	ruido_emitido.emit(global_position, nivel)


func _actualizar_ruido(delta: float) -> void:
	# El ruido baja poco a poco después de cada paso o golpe
	nivel_ruido = move_toward(nivel_ruido, 0.0, 60.0 * delta)


func _actualizar_interfaz() -> void:
	punto_rec.modulate.a = 1.0 if fmod(_reloj, 1.0) < 0.5 else 0.0

	var total := int(_tiempo_grabacion)
	tiempo_label.text = "%02d:%02d:%02d" % [total / 3600, (total / 60) % 60, total % 60]

	medidor.value = lerpf(medidor.value, nivel_ruido, 0.25)
	if medidor.value > 65.0:
		medidor.modulate = Color(1.0, 0.25, 0.2)
	elif medidor.value > 30.0:
		medidor.modulate = Color(1.0, 0.85, 0.3)
	else:
		medidor.modulate = Color(0.8, 0.9, 0.8)
