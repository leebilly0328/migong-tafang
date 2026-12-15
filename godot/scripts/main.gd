extends Node2D
## 《迷宫塔防》迷宫塔防骨架（Godot 4）
## 核心玩法：塔就是墙。放塔会改变敌人路线（AStarGrid2D 重新寻路），
## 但不能把路完全堵死。靠拉长路线 + 冰塔减速 + 集火守住终点。
## 灵感来自经典迷宫塔防玩法；名称与美术为原创占位图形，后续替换素材即可。

const COLS := 12
const ROWS := 12
const CELL := 46
const ORIGIN := Vector2(150, 84) # 内圈棋盘左上角（带框地图边框60px）
const SPAWN := Vector2i(-1, 4) # 出生格：左边框大门（底层扩展格）
const GOAL := Vector2i(COLS, 9) # 终点格：右边框大门（底层扩展格）

const TOWER_TYPES := {
	# targets: "both" 地面+空中 / "ground" 只打地面 / "air" 只打空中
	"sniper": {"name": "Sniper 狙击塔", "cost": 50, "range": 3.0, "damage": 5.5, "rate": 2.5, "color": Color(0.55, 0.85, 0.45), "slow": 0.0, "splash": 0.0, "targets": "both", "poison": 0.0, "aoe_all": false},
	"rocket": {"name": "Rocket 火箭塔", "cost": 120, "range": 3.4, "damage": 24.0, "rate": 0.5, "color": Color(0.9, 0.45, 0.2), "slow": 0.0, "splash": 1.2, "targets": "ground", "poison": 0.0, "aoe_all": false},
	"cannon": {"name": "Canon 加农炮", "cost": 95, "range": 2.0, "damage": 15.0, "rate": 0.6, "color": Color(0.35, 0.35, 0.4), "slow": 0.0, "splash": 0.0, "targets": "ground", "poison": 11.0, "aoe_all": false},
	"shock": {"name": "Shock 电击塔", "cost": 75, "range": 1.8, "damage": 1.6, "rate": 4.0, "color": Color(0.95, 0.85, 0.25), "slow": 0.5, "splash": 0.0, "targets": "both", "poison": 0.0, "aoe_all": false},
	"air": {"name": "Air 防空塔", "cost": 85, "range": 3.2, "damage": 28.0, "rate": 1.0, "color": Color(0.45, 0.8, 1.0), "slow": 0.0, "splash": 0.0, "targets": "air", "poison": 0.0, "aoe_all": false},
	"quake": {"name": "Earthquake 地震塔", "cost": 130, "range": 2.2, "damage": 16.0, "rate": 0.4, "color": Color(0.6, 0.4, 0.25), "slow": 0.0, "splash": 0.0, "targets": "ground", "poison": 0.0, "aoe_all": true},
}

const ENEMY_KINDS := {
	# hp/speed/points 倍率，unlock = 出现时间（秒），weight = 刷出权重
	"runner": {"name": "疾行虫", "hp": 0.7, "speed": 1.5, "points": 1.2, "unlock": 0.0, "weight": 3.0},
	"swarmer": {"name": "虫群", "hp": 0.5, "speed": 1.2, "points": 0.8, "unlock": 20.0, "weight": 3.0},
	"armored": {"name": "装甲坦克", "hp": 2.2, "speed": 0.7, "points": 1.8, "unlock": 40.0, "weight": 2.0},
	"artillery": {"name": "等离子炮车", "hp": 1.4, "speed": 0.85, "points": 1.6, "unlock": 75.0, "weight": 1.5},
	"stealth": {"name": "隐形渗透者", "hp": 0.9, "speed": 1.35, "points": 1.8, "unlock": 100.0, "weight": 1.5},
	"shield": {"name": "护盾支援", "hp": 1.9, "speed": 0.8, "points": 2.0, "unlock": 130.0, "weight": 1.2},
	"ufo": {"name": "UFO", "hp": 0.8, "speed": 1.15, "points": 1.5, "unlock": 45.0, "weight": 0.0},
	"boss": {"name": "万象巨兽·霸主", "hp": 7.0, "speed": 0.55, "points": 10.0, "unlock": 45.0, "weight": 0.0},
}

var astar := AStarGrid2D.new()
var towers: Dictionary = {} # Vector2i -> Dictionary
var enemies: Array = [] # {pos, hp, max_hp, speed, path, path_i, slow_until, slow_factor, reward}
var projectiles: Array = [] # {pos, target, speed, damage, slow, splash, poison, color}
var effects: Array = []
var sfx_players: Array = [] # 音效播放器池
var sfx_streams := {}
var sfx_last := {} # 开火音限流：同种音效最小间隔
var muted := false
var bgm_player: AudioStreamPlayer
var music_on := true # 攻击/伤害特效 {type,pos,until,color,text,from}
var poison_zones: Array = [] # {pos, radius, dps, until} 加农炮的毒区域（持续很短）
var selected_tower := "sniper"
var selected_cell := Vector2i(-1, -1) # 已放置、被选中的塔（用于升级）
const MAX_LEVEL := 4
# 每级倍率：伤害 / 射程 / 射速，升级费用为造价的倍数
const LEVEL_DAMAGE := [1.0, 1.7, 2.7, 4.2]
const LEVEL_RANGE := [1.0, 1.15, 1.3, 1.45]
const LEVEL_RATE := [1.0, 1.15, 1.3, 1.45]
const UPGRADE_COST_MULT := [0.0, 0.8, 1.4, 2.2] # 升到 2 级 / 3 级 / 4 级（按当前等级索引）
var gold := 220
var lives := 5
var running := false # 无限模式是否已开始
var elapsed := 0.0 # 存活时间（秒），怪物强度随时间成长
var score := 0 # 杀怪得分
var kills := 0
var best_score := 0
var spawn_timer := 0.0
var boss_count := 0 # 已刷出的 Boss 数，每分钟一只且越来越强
var next_boss_at := 60.0
var game_speed := 1.0
var game_over := false
var map_texture: Texture2D
var spawn_texture: Texture2D
var goal_texture: Texture2D
var tower_textures := {}
var enemy_textures := {} # "runner_1" -> Texture2D（8 类怪物 × 5 阶素材） # "sniper_1" -> Texture2D（素材图按塔种+等级）
var message := "选一种塔，点击空地放置，把敌人的路线拉长！摆好后点「开始防守」。"
var hover_cell := Vector2i(-1, -1)

var info_label: Label
var msg_label: Label
var upgrade_btn: Button
var selected_label: Label


func _ready() -> void:
	randomize()
	map_texture = load("res://assets/map-frame.png")
	spawn_texture = load("res://assets/spawn.png")
	goal_texture = load("res://assets/goal.png")
	for key in TOWER_TYPES:
		for lv in range(1, MAX_LEVEL + 1):
			tower_textures["%s_%d" % [key, lv]] = load("res://assets/towers/%s_lv%d.png" % [key, lv])
	for kind in ["runner", "armored", "boss", "ufo", "artillery", "swarmer", "stealth", "shield"]:
		for tier in range(1, 6):
			enemy_textures["%s_%d" % [kind, tier]] = load("res://assets/enemies/%s_t%d.png" % [kind, tier])
	for sfx_name in ["sniper", "rocket", "cannon", "shock", "air", "quake", "place", "upgrade", "kill", "leak", "gameover"]:
		sfx_streams[sfx_name] = load("res://assets/sfx/%s.wav" % sfx_name)
	for i in range(12):
		var player := AudioStreamPlayer.new()
		add_child(player)
		sfx_players.append(player)
	bgm_player = AudioStreamPlayer.new()
	var bgm_stream: AudioStreamWAV = load("res://assets/sfx/bgm.wav")
	bgm_stream.loop_mode = AudioStreamWAV.LOOP_FORWARD
	bgm_stream.loop_end = int(bgm_stream.get_length() * bgm_stream.mix_rate)
	bgm_player.stream = bgm_stream
	bgm_player.volume_db = -14.0
	add_child(bgm_player)
	astar.region = Rect2i(-1, 0, COLS + 2, ROWS)
	astar.cell_size = Vector2(CELL, CELL)
	astar.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_NEVER
	astar.update()
	for y in ROWS: # 边框扩展列只开放出生/终点格，其余封死
		if Vector2i(-1, y) != SPAWN:
			astar.set_point_solid(Vector2i(-1, y), true)
		if Vector2i(COLS, y) != GOAL:
			astar.set_point_solid(Vector2i(COLS, y), true)
	_build_ui()
	queue_redraw()


func _build_ui() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	info_label = Label.new()
	info_label.position = Vector2(32, 16)
	info_label.add_theme_font_size_override("font_size", 24)
	layer.add_child(info_label)
	msg_label = Label.new()
	msg_label.position = Vector2(32, 50)
	msg_label.add_theme_font_size_override("font_size", 16)
	layer.add_child(msg_label)

	var x := 820
	for key in TOWER_TYPES.keys():
		var t: Dictionary = TOWER_TYPES[key]
		var b := Button.new()
		b.text = "%s  $%d" % [t["name"], t["cost"]]
		b.position = Vector2(x, 96 + TOWER_TYPES.keys().find(key) * 46)
		b.size = Vector2(185, 40)
		b.pressed.connect(func() -> void: selected_tower = key; queue_redraw())
		layer.add_child(b)

	var start_btn := Button.new()
	start_btn.text = "开始防守（无限）"
	start_btn.position = Vector2(x, 380)
	start_btn.size = Vector2(170, 48)
	start_btn.pressed.connect(_start_defense)
	layer.add_child(start_btn)

	var speed_btn := Button.new()
	speed_btn.text = "速度 x1 / x2"
	speed_btn.position = Vector2(x, 436)
	speed_btn.size = Vector2(170, 44)
	speed_btn.pressed.connect(func() -> void: game_speed = 2.0 if game_speed == 1.0 else 1.0)
	layer.add_child(speed_btn)

	# 重开按钮放右下角，需双击确认（第一次点击变红提示，3 秒内再点才重开）
	var restart_btn := Button.new()
	restart_btn.text = "重开"
	restart_btn.position = Vector2(820, 660)
	restart_btn.size = Vector2(170, 44)
	var restart_armed := [0.0]
	restart_btn.pressed.connect(func() -> void:
		var now_s := Time.get_ticks_msec() / 1000.0
		if now_s - restart_armed[0] < 3.0:
			get_tree().reload_current_scene()
		else:
			restart_armed[0] = now_s
			restart_btn.text = "再点一次确认重开"
			get_tree().create_timer(3.0).timeout.connect(func() -> void: restart_btn.text = "重开")
	)
	layer.add_child(restart_btn)

	var mute_btn := Button.new()
	mute_btn.text = "静音"
	mute_btn.position = Vector2(820, 612)
	mute_btn.size = Vector2(170, 40)
	mute_btn.pressed.connect(func() -> void:
		muted = not muted
		mute_btn.text = "取消静音" if muted else "静音"
	)
	layer.add_child(mute_btn)

	var music_btn := Button.new()
	music_btn.text = "音乐：开"
	music_btn.position = Vector2(820, 566)
	music_btn.size = Vector2(170, 40)
	music_btn.pressed.connect(func() -> void:
		music_on = not music_on
		music_btn.text = "音乐：开" if music_on else "音乐：关"
		if music_on and running:
			bgm_player.play()
		elif not music_on:
			bgm_player.stop()
	)
	layer.add_child(music_btn)

	var sell_hint := Label.new()
	sell_hint.text = "点击已放的塔可选中升级\n右键点击塔：卖掉（返还 70%）\n空格：开始防守\n杀怪得分，活得越久怪越强"
	sell_hint.position = Vector2(x, 570)
	layer.add_child(sell_hint)

	selected_label = Label.new()
	selected_label.position = Vector2(x, 486)
	selected_label.add_theme_font_size_override("font_size", 16)
	layer.add_child(selected_label)

	upgrade_btn = Button.new()
	upgrade_btn.text = "升级"
	upgrade_btn.position = Vector2(x, 516)
	upgrade_btn.size = Vector2(170, 44)
	upgrade_btn.pressed.connect(upgrade_selected)
	layer.add_child(upgrade_btn)


func cell_center(c: Vector2i) -> Vector2:
	return ORIGIN + Vector2(c) * CELL + Vector2(CELL, CELL) * 0.5


func pos_to_cell(p: Vector2) -> Vector2i:
	var local := (p - ORIGIN) / CELL
	return Vector2i(floori(local.x), floori(local.y))


const KIND_CAUTION := {
	# 怪物 AI 谨慎度：越高越绕开防御塔火力覆盖区（隐形/飞行最谨慎，Boss 几乎横冲直撞）
	"runner": 0.5, "swarmer": 0.3, "armored": 0.1, "artillery": 0.6,
	"stealth": 1.2, "shield": 0.4, "ufo": 0.8, "boss": 0.05,
}


func find_path(from_cell: Vector2i, kind: String = "runner") -> Array:
	# 返回从 from_cell 到 GOAL 的格子路径（不含起点格）。
	# AI：按塔的火力覆盖给格子加权，怪物会权衡路程与危险，绕开高火力区；
	# 飞行单位同样被塔阻拦、同样走迷宫寻路（只是只有对空塔能打它）。
	var caution: float = KIND_CAUTION.get(kind, 0.5)
	if caution > 0.0 and not towers.is_empty():
		for y in ROWS:
			for x in COLS:
				var cell := Vector2i(x, y)
				var danger := 0.0
				for c in towers:
					var t := tower_stats(towers[c])
					var dist := Vector2(cell).distance_to(Vector2(c))
					if dist <= t["range"]:
						danger += t["damage"] * t["rate"] / 20.0
				astar.set_point_weight_scale(cell, 1.0 + danger * caution)
	var id_path := astar.get_id_path(from_cell, GOAL)
	for y in ROWS:
		for x in COLS:
			astar.set_point_weight_scale(Vector2i(x, y), 1.0)
	var result: Array = []
	for i in range(1, id_path.size()):
		result.append(id_path[i])
	return result


func can_place(c: Vector2i) -> bool:
	if c.x < 0 or c.y < 0 or c.x >= COLS or c.y >= ROWS:
		return false
	if c == SPAWN or c == GOAL or towers.has(c):
		return false
	for e in enemies:
		if pos_to_cell(e["pos"]) == c:
			return false
	# 试放：堵上这格后出生点到终点、以及每个敌人到终点都必须还有路
	astar.set_point_solid(c, true)
	var ok := not astar.get_id_path(SPAWN, GOAL).is_empty()
	if ok:
		for e in enemies:
			if astar.get_id_path(pos_to_cell(e["pos"]), GOAL).is_empty():
				ok = false
				break
	astar.set_point_solid(c, false)
	return ok


func place_tower(c: Vector2i) -> void:
	var t: Dictionary = TOWER_TYPES[selected_tower]
	if gold < t["cost"]:
		message = "金币不够了！"
		return
	if not can_place(c):
		message = "这里不能放：会把路完全堵死，或已有塔/敌人。"
		return
	gold -= t["cost"]
	towers[c] = {"type": selected_tower, "cooldown": 0.0, "level": 1, "invested": t["cost"]}
	play_sfx("place")
	selected_cell = c
	astar.set_point_solid(c, true)
	# 所有敌人按新迷宫重新寻路
	for e in enemies:
		e["path"] = find_path(pos_to_cell(e["pos"]), e["kind"])
		e["path_i"] = 0
	message = "放下了%s，敌人路线变长了！" % t["name"]
	queue_redraw()


func sell_tower(c: Vector2i) -> void:
	if not towers.has(c):
		return
	gold += int(towers[c]["invested"] * 0.7)
	towers.erase(c)
	if selected_cell == c:
		selected_cell = Vector2i(-1, -1)
	astar.set_point_solid(c, false)
	for e in enemies:
		e["path"] = find_path(pos_to_cell(e["pos"]), e["kind"])
		e["path_i"] = 0
	queue_redraw()


func upgrade_cost(tower: Dictionary) -> int:
	if tower["level"] >= MAX_LEVEL:
		return -1
	return int(TOWER_TYPES[tower["type"]]["cost"] * UPGRADE_COST_MULT[tower["level"]])


func upgrade_selected() -> void:
	if not towers.has(selected_cell):
		message = "先点击一座已放置的塔，再升级。"
		return
	var tower: Dictionary = towers[selected_cell]
	var cost := upgrade_cost(tower)
	if cost < 0:
		message = "这座塔已经满级了！"
		return
	if gold < cost:
		message = "金币不够升级，需要 $%d。" % cost
		return
	gold -= cost
	tower["invested"] += cost
	tower["level"] += 1
	play_sfx("upgrade")
	message = "%s 升到 %d 级！伤害、射程、射速都提升了。" % [TOWER_TYPES[tower["type"]]["name"], tower["level"]]
	queue_redraw()


func tower_stats(tower: Dictionary) -> Dictionary:
	# 按等级算出这座塔的实际数值
	var base: Dictionary = TOWER_TYPES[tower["type"]]
	var lv: int = tower["level"] - 1
	return {
		"range": base["range"] * LEVEL_RANGE[lv],
		"damage": base["damage"] * LEVEL_DAMAGE[lv],
		"rate": base["rate"] * LEVEL_RATE[lv],
		"slow": minf(base["slow"] + lv * 0.1, 0.8) if base["slow"] > 0.0 else 0.0,
		"splash": base["splash"] * (1.0 + lv * 0.25),
		"targets": base["targets"],
		"poison": base["poison"] * LEVEL_DAMAGE[lv],
		"aoe_all": base["aoe_all"],
		"color": base["color"],
	}


func play_sfx(sfx_name: String, min_interval: float = 0.0) -> void:
	if muted or not sfx_streams.has(sfx_name):
		return
	var now_s := Time.get_ticks_msec() / 1000.0
	if now_s - sfx_last.get(sfx_name, -9.0) < min_interval:
		return
	sfx_last[sfx_name] = now_s
	for player in sfx_players:
		if not player.playing:
			player.stream = sfx_streams[sfx_name]
			player.volume_db = -6.0
			player.play()
			return


func _start_defense() -> void:
	# 无限模式：开始后怪物持续刷出，时间越久越多越强
	if running or game_over:
		return
	running = true
	if music_on and not bgm_player.playing:
		bgm_player.play()
	spawn_timer = 0.0
	message = "防守开始！杀怪得分，活得越久怪物越多越强。"


func difficulty() -> float:
	# 难度系数随存活时间成长：每分钟约 +55%
	# 60 秒后难度加速：血量成长从每分钟 +70% 提升到约 +120%，压制满级塔
	var extra := maxf(0.0, elapsed - 60.0) / 60.0 * 0.5
	return 1.0 + elapsed / 60.0 * 0.7 + extra


func spawn_interval() -> float:
	# 刷怪间隔随时间缩短：1.1 秒 -> 最低 0.22 秒
	return maxf(0.22, 1.1 - elapsed / 60.0 * 0.14)


func enemy_tier() -> int:
	# 怪物阶位随时间提升：每 75 秒升一阶，最高 Tier 5，外观随之变化
	return clampi(1 + int(elapsed / 75.0), 1, 5)


func pick_ground_kind() -> String:
	var total := 0.0
	for kind in ENEMY_KINDS:
		if ENEMY_KINDS[kind]["weight"] > 0.0 and elapsed >= ENEMY_KINDS[kind]["unlock"]:
			total += ENEMY_KINDS[kind]["weight"]
	var roll := randf() * total
	for kind in ENEMY_KINDS:
		if ENEMY_KINDS[kind]["weight"] > 0.0 and elapsed >= ENEMY_KINDS[kind]["unlock"]:
			roll -= ENEMY_KINDS[kind]["weight"]
			if roll <= 0.0:
				return kind
	return "runner"


func spawn_boss() -> void:
	boss_count += 1
	var d := difficulty()
	# 每只 Boss 比上一只更强：血量额外 ×(1+0.35×只数)，奖励同步提升
	var hp := 36.0 * d * ENEMY_KINDS["boss"]["hp"] * (1.0 + 0.35 * boss_count)
	enemies.append({
		"pos": cell_center(SPAWN), "hp": hp, "max_hp": hp,
		"speed": (56.0 + minf(elapsed / 60.0 * 4.0, 40.0)) * ENEMY_KINDS["boss"]["speed"],
		"path": find_path(SPAWN, "boss"), "path_i": 0,
		"slow_until": 0.0, "slow_factor": 1.0,
		"reward": int((6.0 + d * 3.0) * 6 * (1.0 + 0.3 * boss_count)),
		"points": int(10.0 * d * ENEMY_KINDS["boss"]["points"] * (1.0 + 0.3 * boss_count)),
		"flying": false, "kind": "boss", "tier": enemy_tier(),
	})
	message = "第 %d 只万象巨兽·霸主来了！集火它！" % boss_count
	play_sfx("leak", 0.0)


func spawn_enemy() -> void:
	var d := difficulty()
	var hp := 36.0 * d
	var speed := 56.0 + minf(elapsed / 60.0 * 4.0, 40.0)
	var reward := int(6.0 + d * 3.0)
	var points := int(10.0 * d)
	var kind := pick_ground_kind()
	var flying := false
	# 45 秒后开始出现 UFO 飞行单位：同样被塔阻拦走迷宫，但只有对空塔能打它
	if elapsed > 45.0 and randf() < minf(0.12 + elapsed / 900.0, 0.3):
		kind = "ufo"
		flying = true
	var k: Dictionary = ENEMY_KINDS[kind]
	hp *= k["hp"] * (1.0 + 0.15 * (enemy_tier() - 1))
	speed *= k["speed"]
	points = int(points * k["points"])
	enemies.append({
		"pos": cell_center(SPAWN), "hp": hp, "max_hp": hp, "speed": speed,
		"path": find_path(SPAWN, kind), "path_i": 0,
		"slow_until": 0.0, "slow_factor": 1.0, "reward": reward, "points": points,
		"flying": flying, "kind": kind, "tier": enemy_tier(),
	})


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		hover_cell = pos_to_cell(event.position)
		queue_redraw()
	elif event is InputEventMouseButton and event.pressed:
		var c := pos_to_cell(event.position)
		if event.button_index == MOUSE_BUTTON_LEFT:
			if towers.has(c):
				selected_cell = c
				queue_redraw()
			else:
				place_tower(c)
		elif event.button_index == MOUSE_BUTTON_RIGHT:
			sell_tower(c)
	elif event is InputEventKey and event.pressed and event.keycode == KEY_SPACE:
		_start_defense()


func _process(delta: float) -> void:
	if game_over:
		return
	var dt := delta * game_speed
	var now := Time.get_ticks_msec() / 1000.0

	if running:
		elapsed += dt
		spawn_timer -= dt
		if spawn_timer <= 0.0:
			spawn_enemy()
			# 怪物数量随时间增加：90 秒后偶尔双刷，180 秒后三刷概率上升
			if elapsed > 90.0 and randf() < 0.35:
				spawn_enemy()
			if elapsed > 180.0 and randf() < 0.3:
				spawn_enemy()
			if elapsed > 300.0 and randf() < 0.3:
				spawn_enemy()
			spawn_timer = spawn_interval()
		# 每隔一分钟加入一只新的 Boss 级怪物，逐只变强
		if elapsed >= next_boss_at:
			next_boss_at += 60.0
			spawn_boss()

	# 敌人沿路径移动
	for e in enemies:
		# 物理质感：速度惯性——加速/转弯有过程，重的怪更笨重
		var factor: float = e["slow_factor"] if now < e["slow_until"] else 1.0
		var accel: float = {"boss": 90.0, "armored": 150.0, "shield": 170.0, "artillery": 190.0}.get(e["kind"], 320.0)
		var vel: Vector2 = e.get("vel", Vector2.ZERO)
		if e["path_i"] < e["path"].size():
			var target := cell_center(e["path"][e["path_i"]])
			var desired: Vector2 = (target - e["pos"]).normalized() * e["speed"] * factor
			vel = vel.move_toward(desired, accel * dt)
			e["pos"] += vel * dt
			if e["pos"].distance_to(target) < maxf(6.0, vel.length() * dt * 1.5):
				e["path_i"] += 1
		e["vel"] = vel
		if e["path_i"] >= e["path"].size():
			e["hp"] = -9999.0 # 标记漏怪
			lives -= 1
			play_sfx("leak", 0.3)
			message = "漏怪了！剩余生命 %d" % lives

	# 塔索敌开火：优先打走得最远的敌人
	for c in towers.keys():
		var tower: Dictionary = towers[c]
		var t := tower_stats(tower)
		tower["cooldown"] -= dt
		if tower["cooldown"] > 0.0:
			continue
		var center := cell_center(c)
		var best = null
		var best_progress := -1.0
		for e in enemies:
			if e["hp"] <= 0.0:
				continue
			if t["targets"] == "ground" and e["flying"]:
				continue
			if t["targets"] == "air" and not e["flying"]:
				continue
			if center.distance_to(e["pos"]) <= t["range"] * CELL:
				var progress: float = e["path_i"] - e["pos"].distance_to(cell_center(GOAL)) / 10000.0
				if progress > best_progress:
					best_progress = progress
					best = e
		if best != null:
			tower["cooldown"] = 1.0 / t["rate"]
			tower["aim"] = (best["pos"] - center).angle()
			tower["fire_at"] = now
			play_sfx(tower["type"], 0.09)
			# 炮口火光
			effects.append({"type": "muzzle", "pos": center + Vector2.RIGHT.rotated(tower["aim"]) * 20.0, "until": now + 0.08, "color": t["color"]})
			if tower["type"] == "shock":
				effects.append({"type": "lightning", "pos": best["pos"], "from": center, "until": now + 0.12, "color": Color(0.6, 0.9, 1.0)})
			if t["aoe_all"]:
				effects.append({"type": "ring", "pos": center, "radius": t["range"] * CELL, "until": now + 0.45, "color": Color(1.0, 0.55, 0.25)})
				effects.append({"type": "cracks", "pos": center, "radius": t["range"] * CELL, "until": now + 0.6, "color": Color(0.25, 0.18, 0.12), "seed": randf() * TAU})
				# 地震塔：范围内所有地面敌人同时受伤
				for e in enemies:
					if not e["flying"] and e["hp"] > 0.0 and center.distance_to(e["pos"]) <= t["range"] * CELL:
						e["hp"] -= t["damage"]
			else:
				projectiles.append({
					"pos": center, "target": best, "speed": 420.0,
					"damage": t["damage"], "slow": t["slow"], "splash": t["splash"],
					"poison": t["poison"], "color": t["color"],
				})

	# 子弹
	var kept_projectiles: Array = []
	for p in projectiles:
		var target = p["target"]
		if target == null or target["hp"] <= 0.0:
			continue
		var d: float = p["pos"].distance_to(target["pos"])
		if d <= p["speed"] * dt + 6.0:
			_apply_hit(p, target, now)
		else:
			p["vel"] = (target["pos"] - p["pos"]).normalized() * p["speed"]
			p["pos"] += p["vel"] * dt
			kept_projectiles.append(p)
	projectiles = kept_projectiles

	effects = effects.filter(func(f): return now < f["until"])

	# 毒区域：经过的地面敌人持续掉血，区域只持续 1.2 秒
	var kept_zones: Array = []
	for z in poison_zones:
		if now < z["until"]:
			kept_zones.append(z)
			for e in enemies:
				if not e["flying"] and e["hp"] > 0.0 and z["pos"].distance_to(e["pos"]) <= z["radius"]:
					e["hp"] -= z["dps"] * dt
	poison_zones = kept_zones

	# 结算死亡/漏怪
	var kept_enemies: Array = []
	for e in enemies:
		if e["hp"] > 0.0:
			kept_enemies.append(e)
		elif e["hp"] > -9000.0:
			gold += e["reward"]
			play_sfx("kill", 0.12)
			effects.append({"type": "boom", "pos": e["pos"], "until": now + 0.4, "color": Color(1.0, 0.6, 0.2)})
			effects.append({"type": "dmg", "pos": e["pos"] + Vector2(0, -26), "until": now + 0.8, "color": Color(0.5, 1.0, 0.6), "text": "+%d" % e["points"]})
			score += e["points"]
			kills += 1
	enemies = kept_enemies

	if lives <= 0:
		game_over = true
		play_sfx("gameover")
		bgm_player.stop()
		running = false
		best_score = maxi(best_score, score)
		message = "终点被攻破！存活 %d 秒，击杀 %d，得分 %d（最高 %d）。按 F5 再来一局。" % [int(elapsed), kills, score, best_score]

	info_label.text = "得分 %d    金币 $%d    生命 %d    存活 %d 秒    击杀 %d" % [score, gold, lives, int(elapsed), kills]
	msg_label.text = message
	if towers.has(selected_cell):
		var tw: Dictionary = towers[selected_cell]
		var cost := upgrade_cost(tw)
		selected_label.text = "已选：%s Lv.%d" % [TOWER_TYPES[tw["type"]]["name"], tw["level"]]
		upgrade_btn.text = "已满级" if cost < 0 else "升级到 Lv.%d  $%d" % [tw["level"] + 1, cost]
		upgrade_btn.disabled = cost < 0 or gold < cost
	else:
		selected_label.text = "已选：无（点塔选中）"
		upgrade_btn.text = "升级"
		upgrade_btn.disabled = true
	queue_redraw()


func _apply_hit(p: Dictionary, target: Dictionary, now: float) -> void:
	if p["poison"] > 0.0:
		poison_zones.append({"pos": target["pos"], "radius": CELL * 1.0, "dps": p["poison"], "until": now + 1.2})
	var victims := [target]
	if p["splash"] > 0.0:
		for e in enemies:
			if e != target and not e["flying"] and e["hp"] > 0.0 and target["pos"].distance_to(e["pos"]) <= p["splash"] * CELL:
				victims.append(e)
	for e in victims:
		e["hp"] -= p["damage"]
		if p["slow"] > 0.0:
			e["slow_factor"] = 1.0 - p["slow"]
			e["slow_until"] = now + 1.6


func _draw() -> void:
	# 地图立绘底图（无格子提示线）
	if map_texture:
		draw_texture_rect(map_texture, Rect2(ORIGIN - Vector2(60, 60), Vector2(672, 672)), false)
	else:
		draw_rect(Rect2(ORIGIN, Vector2(COLS, ROWS) * CELL), Color(0.16, 0.2, 0.22))
	# 出生/终点大门已烘焙在边框地图里，无额外视觉效果

	# 悬停格与射程圈
	if hover_cell.x >= 0 and hover_cell.y >= 0 and hover_cell.x < COLS and hover_cell.y < ROWS:
		var ok := can_place(hover_cell)
		draw_rect(Rect2(ORIGIN + Vector2(hover_cell) * CELL, Vector2(CELL, CELL)), Color(0, 1, 0, 0.25) if ok else Color(1, 0, 0, 0.25))
		draw_arc(cell_center(hover_cell), TOWER_TYPES[selected_tower]["range"] * CELL, 0, TAU, 48, Color(0, 0, 0, 0.25), 1.5)

	# 塔（占位图形：圆底 + 等级星点，后续换素材）
	for c in towers.keys():
		var tower: Dictionary = towers[c]
		var t: Dictionary = TOWER_TYPES[tower["type"]]
		var radius := 17.0 + tower["level"] * 2.0
		if c == selected_cell:
			draw_arc(cell_center(c), tower_stats(tower)["range"] * CELL, 0, TAU, 48, Color(1, 0.8, 0.1, 0.6), 2.0)
			draw_circle(cell_center(c), radius + 4, Color(1, 0.85, 0.2, 0.35))
		draw_circle(cell_center(c), radius, t["color"])
		draw_circle(cell_center(c), radius, Color(0, 0, 0, 0.15), false, 2.0)
		draw_circle(cell_center(c), 7, Color.WHITE)
		for i in range(tower["level"]):
			draw_circle(cell_center(c) + Vector2(-10 + i * 10, 15), 3.5, Color(1, 0.85, 0.2))

	# 毒区域
	for z in poison_zones:
		draw_circle(z["pos"], z["radius"], Color(0.4, 0.9, 0.3, 0.22))

	# 敌人素材 + 血条（按种类与阶位选图，Boss 更大）
	for e in enemies:
		var size := CELL * (0.72 + e["tier"] * 0.07)
		if e["kind"] == "boss":
			size = CELL * 2.07  # Boss 尺寸 1.8 倍
		var tex: Texture2D = enemy_textures.get("%s_%d" % [e["kind"], e["tier"]])
		# 立体感：地面椭圆投影 + 行走起伏 + 深色描边
		var bob := sin(Time.get_ticks_msec() / 90.0 + e["pos"].x * 0.05) * 1.6
		var draw_pos: Vector2 = e["pos"] + Vector2(0, bob - 2.0)
		draw_set_transform(e["pos"] + Vector2(2, size * 0.34), 0.0, Vector2(1.0, 0.38))
		draw_circle(Vector2.ZERO, size * 0.42, Color(0, 0, 0, 0.42))
		draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
		if tex:
			for off in [Vector2(-2, 0), Vector2(2, 0), Vector2(0, -2), Vector2(0, 2)]:
				draw_texture_rect(tex, Rect2(draw_pos + off - Vector2(size, size) * 0.5, Vector2(size, size)), false, Color(0.05, 0.05, 0.08, 0.85))
			draw_texture_rect(tex, Rect2(draw_pos - Vector2(size, size) * 0.5, Vector2(size, size)), false)
		else:
			draw_circle(e["pos"], 13, Color(0.35, 0.75, 0.3))
		var ratio: float = clampf(e["hp"] / e["max_hp"], 0.0, 1.0)
		draw_rect(Rect2(e["pos"] + Vector2(-14, -22), Vector2(28, 4)), Color(0, 0, 0, 0.6))
		draw_rect(Rect2(e["pos"] + Vector2(-14, -22), Vector2(28 * ratio, 4)), Color(0.4, 0.95, 0.4))
	# 子弹（带拖尾）
	for p in projectiles:
		draw_circle(p["pos"], 4, p["color"])
		draw_circle(p["pos"] - p.get("vel", Vector2.ZERO) * 0.02, 2.5, Color(p["color"], 0.5))

	# 攻击/伤害特效
	var now_s := Time.get_ticks_msec() / 1000.0
	for f in effects:
		var remain: float = clampf((f["until"] - now_s) / 0.4, 0.0, 1.0)
		match f["type"]:
			"muzzle":
				draw_circle(f["pos"], 9.0 * remain + 3.0, Color(1.0, 0.85, 0.4, remain))
			"spark":
				for i in range(6):
					var dir := Vector2.RIGHT.rotated(i * TAU / 6.0 + f["pos"].x)
					draw_line(f["pos"], f["pos"] + dir * 14.0 * remain, Color(f["color"], remain), 2.0)
			"boom":
				draw_arc(f["pos"], 26.0 * (1.0 - remain) + 6.0, 0, TAU, 24, Color(f["color"], remain), 3.0)
				draw_circle(f["pos"], 10.0 * remain, Color(1.0, 0.75, 0.3, remain * 0.8))
			"ring":
				draw_arc(f["pos"], f["radius"] * (1.0 - remain * 0.5), 0, TAU, 48, Color(f["color"], remain * 0.7), 4.0)
			"cracks":
				# 地面裂纹 + 扬尘
				for i in range(8):
					var ang: float = f["seed"] + i * TAU / 8.0
					var p1: Vector2 = f["pos"] + Vector2.RIGHT.rotated(ang) * f["radius"] * 0.25
					var p2: Vector2 = f["pos"] + Vector2.RIGHT.rotated(ang + 0.18) * f["radius"] * 0.6
					var p3: Vector2 = f["pos"] + Vector2.RIGHT.rotated(ang - 0.12) * f["radius"] * (1.0 - remain * 0.3)
					draw_polyline([p1, p2, p3], Color(f["color"], remain), 3.0)
					draw_circle(p3, 7.0 * remain, Color(0.75, 0.65, 0.5, remain * 0.45))
			"lightning":
				var mid: Vector2 = (f["from"] + f["pos"]) * 0.5 + Vector2(randf_range(-10, 10), randf_range(-10, 10))
				draw_polyline([f["from"], mid, f["pos"]], Color(f["color"], remain), 2.5)
			"dmg":
				draw_string(ThemeDB.fallback_font, f["pos"] + Vector2(0, -30.0 * (1.0 - remain)), f["text"], HORIZONTAL_ALIGNMENT_CENTER, -1, 15, Color(f["color"], remain))
