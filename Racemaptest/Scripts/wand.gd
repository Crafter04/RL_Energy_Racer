extends Area3D

func _on_body_entered(body):
	if body is VehicleBody3D:
		var controller = body.get_parent()
		if controller.has_method("touched_side"):
			controller.touched_side()

func _on_body_exited(body):
	if body is VehicleBody3D:
		var controller = body.get_parent() 
		if controller.has_method("left_side"):
			controller.left_side()
