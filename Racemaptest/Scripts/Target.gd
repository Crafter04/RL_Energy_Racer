extends Node3D
@export var checkpoint_nr := 0

func _on_body_entered(body):
	if body is VehicleBody3D:
		var controller = body.get_parent()
		if controller.has_method("reached_checkpoint"):
			controller.reached_checkpoint(checkpoint_nr)
