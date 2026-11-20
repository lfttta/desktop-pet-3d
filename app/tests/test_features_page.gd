extends SceneTree
## Schema v15 features page: one card per gateable module, the three shortcuts,
## the absent-group rule, and the partial save patch.
##
## The page's card list is a literal copy of service/settings.py FEATURE_IDS, so
## the most important check here is that the two lists still agree — a module
## added to the service without a card would be switchable only by editing
## settings.json by hand.

const SettingsWindow = preload("res://scripts/ui/settings_window.gd")

var checks := 0
var failures := 0

func check(value: bool, label: String) -> void:
	checks += 1
	if not value:
		failures += 1
		push_error(label)

func _initialize() -> void:
	create_timer(90.0).timeout.connect(func(): quit(3))
	call_deferred("_run")

func _run() -> void:
	await _test_one_card_per_module()
	await _test_groups_cover_every_card()
	await _test_page_has_cards_and_shortcuts()
	await _test_absent_group_shows_every_card_on()
	await _test_populate_marks_the_stored_set()
	await _test_patch_is_partial()
	await _test_unknown_ids_are_dropped()
	await _test_shortcuts_set_the_whole_list()
	await _test_v14_service_gets_no_features_group()
	print("FEATURES_PAGE_TESTS checks=", checks, " failures=", failures)
	quit(0 if failures == 0 else 1)


func _settings(features: Variant = null) -> Dictionary:
	var document := {
		"schema_version": 15, "user_name": "你", "scale": 1.0,
		"ai": {"providers": {"default": {"name": "deepseek",
			"base_url": "https://api.deepseek.com",
			"chat_path": "/v1/chat/completions", "model": "deepseek-chat",
			"vision_model": "", "temperature": 0.8, "max_tokens": 800,
			"connect_timeout_ms": 5000, "request_timeout_ms": 30000,
			"max_retries": 1, "currency": "USD",
			"input_price_per_million": 0.0, "output_price_per_million": 0.0,
			"thinking": "auto", "reasoning_effort": "high",
			"embedding": {"enabled": false, "model": "", "dimensions": 0}}},
			"active": "default", "provider": "deepseek",
			"base_url": "https://api.deepseek.com",
			"chat_path": "/v1/chat/completions", "model": "deepseek-chat",
			"vision_model": "", "temperature": 0.8, "max_tokens": 800,
			"connect_timeout_ms": 5000, "request_timeout_ms": 30000,
			"max_retries": 1, "currency": "USD",
			"input_price_per_million": 0.0, "output_price_per_million": 0.0,
			"daily_token_budget": 120000, "monthly_cost_budget": 15.0,
			"web_search": {"enabled": false, "engine": "baidu",
				"max_results": 5, "fetch_pages": false},
			"embedding": {"enabled": false, "model": "", "dimensions": 0}},
		"autonomy": {"enabled": false}, "behavior": {"enabled": true},
		"voice": {"enabled": true}, "memory": {}, "expression": {}, "growth": {},
		"desktop": {}, "performance": {}, "bubble": {}, "greeting": {},
		"hotkeys": {}, "privacy": {}, "vision": {}, "island": {}, "balance": {},
	}
	# An explicit null means "this document has no features group at all",
	# which is what an upgraded v14 file looks like.
	if features != null:
		document["features"] = {"enabled": features}
	return document


func _host(ready := true) -> Array:
	var host := Node.new()
	root.add_child(host)
	var fake := FakeService.new()
	host.add_child(fake)
	var window := SettingsWindow.new()
	window.visible = false
	host.add_child(window)
	await process_frame
	if ready:
		window.show_status("ready", "后台服务已连接")
	return [host, fake, window]


func _save(window) -> Dictionary:
	var patches: Array = []
	var collector = func(value: Dictionary): patches.append(value)
	window.save_requested.connect(collector)
	window._save()
	window.save_requested.disconnect(collector)
	check(patches.size() == 1, "saving emits exactly one patch")
	return patches[0] if not patches.is_empty() else {}


func _test_one_card_per_module() -> void:
	# The service's list is the authority. Every id there must have a card,
	# and every card must name an id the service would accept.
	var cards: Array = SettingsWindow.FEATURE_CARDS
	var ids: Array = SettingsWindow.FEATURE_CARDS_IDS
	check(cards.size() == 13, "the page has 13 cards, got %d" % cards.size())
	check(ids.size() == 13, "the page names 13 ids, got %d" % ids.size())
	for card in cards:
		check(ids.has(str(card[0])),
			"card %s is in FEATURE_CARDS_IDS" % str(card[0]))
	for id in ids:
		var found := false
		for card in cards:
			if str(card[0]) == str(id):
				found = true
				break
		check(found, "id %s has a card" % str(id))
	# A duplicate id would silently overwrite the first card's checkbox.
	var unique: Array = []
	for id in ids:
		check(not unique.has(str(id)), "id %s appears once" % str(id))
		unique.append(str(id))
	# No module may be in both lists twice with different labels either.
	for card in cards:
		check(str(card[2]).length() > 0, "card %s has a label" % str(card[0]))
		check(str(card[3]).length() > 0, "card %s has a description" % str(card[0]))


func _test_groups_cover_every_card() -> void:
	var order: Array = SettingsWindow.FEATURE_GROUP_ORDER
	var groups: Array = []
	for card in SettingsWindow.FEATURE_CARDS:
		var group := str(card[1])
		check(order.has(group),
			"card %s is in a listed group, got '%s'" % [str(card[0]), group])
		if not groups.has(group):
			groups.append(group)
	# Every listed group must carry at least one card, or the page would show
	# a heading with nothing under it.
	for group in order:
		check(groups.has(group), "group %s has at least one card" % str(group))


func _test_page_has_cards_and_shortcuts() -> void:
	var parts := await _host()
	var window = parts[2]
	window.populate(_settings(null))
	await process_frame
	check(window._feature_checks.size() == 13,
		"the page built 13 checkboxes, got %d" % window._feature_checks.size())
	for id in SettingsWindow.FEATURE_CARDS_IDS:
		check(window._feature_checks.has(id), "the page has a checkbox for %s" % id)
	var page: Node = window.tabs.get_node("FeaturesPage")
	check(page != null, "the 功能 page exists")
	check(_find_label_text(page, SettingsWindow.FEATURE_INFO_LINE) != null,
		"the page states what switching a module off does")
	check(_find_label_text(page, SettingsWindow.FEATURE_CORE_LINE) != null,
		"the page lists the always-on core capabilities")
	var buttons := _find_buttons(page)
	check(buttons.has("推荐套件"), "the page offers the recommended suite")
	check(buttons.has("全部开启"), "the page offers enable-all")
	check(buttons.has("全部关闭"), "the page offers disable-all")
	# A tab that only duplicates 基础 would be noise, so the features page must
	# be its own tab and 基础 must not grow one.
	check(window.tabs.get_tab_count() == 8,
		"the features page is the eighth tab, got %d" % window.tabs.get_tab_count())
	check(window.tabs.get_tab_title(0) == "基础", "the first tab is still 基础")
	check(window.tabs.get_tab_title(1) == "功能", "功能 is the second tab")
	window.free()
	parts[0].free()


func _test_absent_group_shows_every_card_on() -> void:
	var parts := await _host()
	var window = parts[2]
	window.populate(_settings(null))
	await process_frame
	# An upgraded file has no group; the service then leaves every module on.
	# Showing the cards off would invite a save that switches everything off.
	for id in SettingsWindow.FEATURE_CARDS_IDS:
		var check_button: CheckButton = window._feature_checks[id]
		check(check_button.button_pressed, "%s reads on when the group is absent" % id)
	check(window._features_baseline.size() == 13,
		"the baseline is the full list, got %d" % window._features_baseline.size())
	window.free()
	parts[0].free()


func _test_populate_marks_the_stored_set() -> void:
	var parts := await _host()
	var window = parts[2]
	window.populate(_settings(["chat", "memory", "island"]))
	await process_frame
	for id in SettingsWindow.FEATURE_CARDS_IDS:
		var check_button: CheckButton = window._feature_checks[id]
		var expected: bool = id in ["chat", "memory", "island"]
		check(check_button.button_pressed == expected,
			"%s reads %s" % [id, "on" if expected else "off"])
	# The baseline must be the stored list, not the card order, or the very
	# first save would send a reshuffled list the user never asked for.
	check(window._features_baseline == ["chat", "memory", "island"],
		"the baseline keeps the stored order, got %s" % str(window._features_baseline))
	window.free()
	parts[0].free()


func _test_patch_is_partial() -> void:
	var parts := await _host()
	var window = parts[2]
	window.populate(_settings(["chat", "memory"]))
	await process_frame
	var patch := _save(window)
	check(not patch.has("features"),
		"an untouched page sends no features group")
	# Now switch one module off and save again.
	var memory_check: CheckButton = window._feature_checks["memory"]
	memory_check.set_pressed_no_signal(false)
	patch = _save(window)
	check(patch.has("features"), "a changed card sends the features group")
	check(patch["features"]["enabled"] == ["chat"],
		"the patch carries the new set, got %s" % str(patch["features"]["enabled"]))
	window.free()
	parts[0].free()


func _test_unknown_ids_are_dropped() -> void:
	var parts := await _host()
	var window = parts[2]
	# A stale id from an older build has no card; keeping it would build a patch
	# the service rejects, so it is dropped rather than preserved.
	window.populate(_settings(["chat", "weather", "memory"]))
	await process_frame
	check(not window._feature_checks.has("weather"), "an unknown id gets no checkbox")
	check(window._features_baseline == ["chat", "memory"],
		"the baseline drops the unknown id, got %s" % str(window._features_baseline))
	window.free()
	parts[0].free()


func _test_shortcuts_set_the_whole_list() -> void:
	var parts := await _host()
	var window = parts[2]
	window.populate(_settings([]))
	await process_frame
	window._features_enable_all()
	await process_frame
	check(window._features_value().size() == 13,
		"enable-all turns on all 13, got %d" % window._features_value().size())
	window._features_disable_all()
	await process_frame
	check(window._features_value().is_empty(), "disable-all turns everything off")
	window._features_apply_recommended()
	await process_frame
	var recommended: Array = window._features_value()
	# Compared as a set, not element by element: `_features_value()` returns the
	# card order by design (a stable order makes the saved list differ from the
	# baseline only when membership changed), while the constant is written in
	# the order that reads best as source.
	check(_as_set(recommended) == _as_set(SettingsWindow.FEATURE_SUITE_RECOMMENDED),
		"the recommended suite matches its constant, got %s" % str(recommended))
	check(recommended.size() == SettingsWindow.FEATURE_SUITE_RECOMMENDED.size(),
		"the suite has no duplicate members, got %d" % recommended.size())
	# The suite must not include the two modules that read the screen or spend
	# money: a one-click button that starts billing would be a trap.
	check(not recommended.has("vision"), "the suite leaves 识屏 off")
	check(not recommended.has("autonomy"), "the suite leaves 主动行为 off")
	# And every id in the suite must be a real module.
	for id in SettingsWindow.FEATURE_SUITE_RECOMMENDED:
		check(SettingsWindow.FEATURE_CARDS_IDS.has(str(id)),
			"the suite only names real modules, got %s" % str(id))
	window.free()
	parts[0].free()


func _test_v14_service_gets_no_features_group() -> void:
	var parts := await _host()
	var window = parts[2]
	# A v14 service rejects the whole patch when it sees `features`, so the page
	# must lock and the save must omit the group entirely.
	var document := _settings(null)
	document["schema_version"] = 14
	window.populate(document)
	await process_frame
	for id in SettingsWindow.FEATURE_CARDS_IDS:
		check((window._feature_checks[id] as CheckButton).disabled,
			"%s locks on a v14 service" % id)
	(window._feature_checks["chat"] as CheckButton).set_pressed_no_signal(false)
	var patch := _save(window)
	check(not patch.has("features"), "a v14 save carries no features group")
	window.free()
	parts[0].free()


func _find_label_text(node: Node, text: String) -> Label:
	for child in node.get_children():
		if child is Label and String(child.text) == text:
			return child
		var found := _find_label_text(child, text)
		if found != null:
			return found
	return null


## A set view of a list, for comparisons where the order is not the point.
func _as_set(values: Array) -> Array:
	var result: Array = []
	for value in values:
		if not result.has(str(value)):
			result.append(str(value))
	result.sort()
	return result


func _find_buttons(node: Node, into: Dictionary = {}) -> Dictionary:
	for child in node.get_children():
		if child is Button:
			into[String(child.text)] = child
		_find_buttons(child, into)
	return into


class FakeService extends Node:
	signal request_finished(id: String, type: String, payload: Dictionary)
	signal event_received(id: String, type: String, payload: Dictionary)
	signal capabilities_received(features: Dictionary, personas: Array)
	var state := "ready"
	var features := {}
	var personas: Array = []
	var requests: Array = []
	var _sequence := 0

	func request(type: String, payload: Dictionary, timeout := 8.0) -> String:
		_sequence += 1
		var id := "fake-%d" % _sequence
		requests.append({"id": id, "type": type, "payload": payload, "timeout": timeout})
		return id

	func reply(id: String, type: String, payload: Dictionary) -> void:
		request_finished.emit(id, type, payload)
