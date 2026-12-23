extends Node

var _received := []


func run() -> bool:
	var keeper := ScoreKeeper.new()
	add_child(keeper)
	keeper.score = 3
	keeper.label = "typed"
	keeper.score_changed.connect(func(score: int, label: String) -> void: _received = [score, label])
	return keeper.add(2, 40) == 42 and keeper.add_points(2) == 5 and _received == [5, "typed"]
