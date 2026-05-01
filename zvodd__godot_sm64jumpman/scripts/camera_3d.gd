extends Camera3D

@onready var attachment : Node3D = get_tree().get_first_node_in_group("PlayerCameraPivot")


@onready var offset = self.position

func _ready() -> void:
	top_level = true

func _process(delta: float) -> void:
	var attachpos = attachment.global_position
	
	#position = attachpos + (Quaternion(attachment.global_transform.basis) * offset )
	position = attachpos + offset
	
	look_at(attachpos)
