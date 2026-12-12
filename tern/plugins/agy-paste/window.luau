local function contains_ci(haystack: string?, needle: string): boolean
	if not haystack or haystack == "" then
		return false
	end
	return string.find(string.lower(haystack), string.lower(needle), 1, true) ~= nil
end

local function is_agy_tern(pane): boolean
	if not pane then
		return false
	end
	if contains_ci(pane.title, "agy-tern") then
		return true
	end
	if contains_ci(pane.program, "agy-tern") then
		return true
	end
	if pane.running and contains_ci(pane.running.line, "agy-tern") then
		return true
	end
	return false
end

local function is_codex_cli(pane): boolean
	if not pane then
		return false
	end
	if pane.kind ~= nil and pane.kind ~= "terminal" then
		return false
	end
	if pane.running and contains_ci(pane.running.line, "tern acp") then
		return false
	end
	if contains_ci(pane.program, "codex") then
		return true
	end
	if pane.running and contains_ci(pane.running.line, "codex") then
		return true
	end
	if contains_ci(pane.title, "codex") then
		return true
	end
	return false
end

local function image_paste_seq(pane): string?
	if is_agy_tern(pane) then
		return string.char(27) .. "v"
	end
	if is_codex_cli(pane) then
		return string.char(22)
	end
	return nil
end

local function parse_mimes(stdout: string): (boolean, boolean)
	local has_image = false
	local has_text = false
	for line in string.gmatch(stdout, "[^\r\n]+") do
		local mime = string.lower(string.gsub(line, "^%s*(.-)%s*$", "%1"))
		if mime == "image/png" or mime == "image/jpeg" or mime == "image/webp" then
			has_image = true
		elseif
			mime == "text/plain"
			or mime == "text/plain;charset=utf-8"
			or mime == "utf8_string"
			or mime == "text/uri-list"
		then
			has_text = true
		end
	end
	return has_image, has_text
end

local function handle_probe_result(stdout: string, target_id: number, image_seq: string, cb_cx)
	local has_image, has_text = parse_mimes(stdout)
	if has_image and not has_text then
		local focused_id = cb_cx.session:focused()
		if focused_id == target_id then
			cb_cx:run(target_id, image_seq)
			return
		end
	end
	cb_cx:command("paste")
end

tern.override("paste", function(cx): boolean?
	local pane_id = cx.session:focused()
	if not pane_id then
		return false
	end
	local pane = cx.session:pane(pane_id)
	local image_seq = image_paste_seq(pane)
	if not image_seq then
		return false
	end

	local wayland = tern.getenv("WAYLAND_DISPLAY")
	local primary_cmd = if wayland and wayland ~= ""
		then { "wl-paste", "--list-types" }
		else { "xclip", "-selection", "clipboard", "-t", "TARGETS", "-o" }

	tern.process.run(primary_cmd, { timeout_ms = 1000 }, function(res, cb_cx)
		if not cb_cx then
			return
		end
		if res.status == 0 then
			handle_probe_result(res.stdout, pane_id, image_seq, cb_cx)
			return
		end
		if wayland and wayland ~= "" then
			tern.process.run(
				{ "xclip", "-selection", "clipboard", "-t", "TARGETS", "-o" },
				{ timeout_ms = 1000 },
				function(xres, x_cx)
					if not x_cx then
						return
					end
					if xres.status == 0 then
						handle_probe_result(xres.stdout, pane_id, image_seq, x_cx)
					else
						x_cx:command("paste")
					end
				end
			)
		else
			cb_cx:command("paste")
		end
	end)

	return true
end)

local function action_available(cx, id: string): boolean
	local ok, info = pcall(function()
		return cx.actions:describe(id)
	end)
	return ok and info ~= nil and info.available == true
end

local function run_select_all(cx)
	local ok = pcall(function()
		cx:action("edit.select_all")
	end)
	if not ok then
		pcall(function()
			cx:action("select_all")
		end)
	end
end

local function has_surface_overlay(cx, pane_id: number): boolean
	local ok_surf, surf = pcall(function()
		return cx.session:surface(pane_id, { depth = 2 })
	end)
	if not ok_surf or type(surf) ~= "table" then
		return false
	end
	local layer = surf.layer
	if type(layer) ~= "table" then
		return false
	end
	if type(layer.c) == "table" and #layer.c > 0 then
		return true
	end
	if type(layer.more) == "number" and layer.more > 0 then
		return true
	end
	return false
end

tern.command({
	id = "ctrl-a",
	title = "Smart Select All (agy-tern)",
	run = function(cx)
		if action_available(cx, "find_newer") or action_available(cx, "find_older") then
			run_select_all(cx)
			return
		end

		local pane_id = cx.session:focused()
		if not pane_id then
			run_select_all(cx)
			return
		end

		local pane = cx.session:pane(pane_id)
		if is_agy_tern(pane) then
			if has_surface_overlay(cx, pane_id) then
				run_select_all(cx)
				return
			end
			cx:run(pane_id, string.char(27) .. "[97;9u")
			return
		end

		if pane and (pane.kind == "terminal" or pane.kind == "agent" or pane.kind == "plugin") then
			if (pane.kind == "agent" or pane.kind == "plugin") and has_surface_overlay(cx, pane_id) then
				run_select_all(cx)
				return
			end
			pcall(function()
				cx:run(pane_id, string.char(1))
			end)
			return
		end

		run_select_all(cx)
	end,
})

local function is_shell_program(program: string?): boolean
	if not program or program == "" then
		return false
	end
	local base = string.lower(string.match(program, "([^/\\]+)$") or program)
	base = string.gsub(base, "^%-", "")
	return base == "bash"
		or base == "zsh"
		or base == "fish"
		or base == "sh"
		or base == "dash"
		or base == "nu"
end

local function is_terminal_app_running(pane): boolean
	if not pane or pane.kind ~= "terminal" then
		return false
	end
	if pane.running ~= nil then
		return true
	end
	if pane.at_prompt == false then
		return true
	end
	if pane.at_prompt == true then
		return false
	end
	return not is_shell_program(pane.program)
end

local function register_smart_ctrl_scroll(id: string, title: string, scroll_action: string, seq: string)
	tern.command({
		id = id,
		title = title,
		run = function(cx)
			local pane_id = cx.session:focused()
			if not pane_id then
				pcall(function()
					cx:action(scroll_action)
				end)
				return
			end
			local pane = cx.session:pane(pane_id)
			if is_agy_tern(pane) then
				if has_surface_overlay(cx, pane_id) then
					pcall(function()
						cx:action(scroll_action)
					end)
					return
				end
				cx:run(pane_id, seq)
				return
			end
			if is_terminal_app_running(pane) then
				cx:run(pane_id, seq)
				return
			end
			pcall(function()
				cx:action(scroll_action)
			end)
		end,
	})
end

register_smart_ctrl_scroll("ctrl-home", "Smart Ctrl+Home (nano/TUI + agy-tern + scrollback)", "scroll_top", string.char(27) .. "[1;5H")
register_smart_ctrl_scroll("ctrl-end", "Smart Ctrl+End (nano/TUI + agy-tern + scrollback)", "scroll_bottom", string.char(27) .. "[1;5F")

local function override_agy_scroll(action: string, seq: string)
	tern.override(action, function(cx): boolean?
		local pane_id = cx.session:focused()
		if not pane_id then
			return false
		end
		local pane = cx.session:pane(pane_id)
		if not is_agy_tern(pane) or has_surface_overlay(cx, pane_id) then
			return false
		end
		cx:run(pane_id, seq)
		return true
	end)
end

override_agy_scroll("scroll_top", string.char(27) .. "[1;5H")
override_agy_scroll("scroll_bottom", string.char(27) .. "[1;5F")
