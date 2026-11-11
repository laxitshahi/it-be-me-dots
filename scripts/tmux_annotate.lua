-- Review view for tmux_annotate.sh: the pane's scrollback with comments inline.
-- c comment (line/visual) · x delete · <Tab> show/hide · ]c/[c next/prev · <CR> send · q close
local store, script, pane = vim.env.ANNOTATE_STORE, vim.env.ANNOTATE_SCRIPT, vim.env.ANNOTATE_PANE
local buf = vim.api.nvim_get_current_buf()
local ns = vim.api.nvim_create_namespace("tmux_annotate")
local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
local comments, shown = {}, true

vim.bo.buftype, vim.bo.swapfile, vim.bo.modifiable = "nofile", false, false
vim.wo.number, vim.wo.relativenumber, vim.wo.signcolumn, vim.wo.wrap = false, false, "yes:1", true

local function rtrim(s) return (s:gsub("%s+$", "")) end

-- Store format, one block per comment (rows are 0-based tmux history lines):
-- @@ <start> <end> / "> quote" lines / blank / comment text / blank
local function load()
	if vim.fn.filereadable(store) == 0 then return end
	local cur
	for _, l in ipairs(vim.fn.readfile(store)) do
		local s, e = l:match("^@@ (%d+) (%d+)$")
		if s then
			cur = { s = tonumber(s), e = tonumber(e), quote = {}, text = {} }
			table.insert(comments, cur)
		elseif cur and #cur.text == 0 and l:match("^>") then
			table.insert(cur.quote, (l:gsub("^> ?", "")))
		elseif cur and (#cur.text > 0 or l ~= "") then
			table.insert(cur.text, l)
		end
	end
	for _, c in ipairs(comments) do
		while c.text[#c.text] == "" do table.remove(c.text) end
		c.text = table.concat(c.text, "\n")
	end
end

local function save()
	local out = {}
	for _, c in ipairs(comments) do
		table.insert(out, ("@@ %d %d"):format(c.s, c.e))
		for _, q in ipairs(c.quote) do table.insert(out, q == "" and ">" or "> " .. q) end
		table.insert(out, "")
		vim.list_extend(out, vim.split(c.text, "\n"))
		table.insert(out, "")
	end
	if #out == 0 then os.remove(store) else vim.fn.writefile(out, store) end
end

-- Rows drift when tmux drops history past history-limit: re-find the quote, nearest match wins.
local function locate(c)
	local want = c.quote[1] or ""
	local function at(i) return lines[i + 1] and rtrim(lines[i + 1]) == want end
	if at(c.s) then return end
	local best
	for i = 0, #lines - 1 do
		if at(i) and (not best or math.abs(i - c.s) < math.abs(best - c.s)) then best = i end
	end
	if best then c.s, c.e = best, best + (c.e - c.s) else c.lost = true end
end

local function wrap(text, width)
	local out = {}
	for _, para in ipairs(vim.split(text, "\n")) do
		local line = ""
		for word in para:gmatch("%S+") do
			if line ~= "" and vim.fn.strdisplaywidth(line .. " " .. word) > width then
				table.insert(out, line)
				line = word
			else
				line = line == "" and word or line .. " " .. word
			end
		end
		table.insert(out, line)
	end
	return out
end

local function render()
	vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
	local width = math.max(20, vim.api.nvim_win_get_width(0) - 8)
	for _, c in ipairs(comments) do
		local e = c.lost and #lines - 1 or math.min(c.e, #lines - 1)
		if not c.lost then
			for r = c.s, e do
				vim.api.nvim_buf_set_extmark(buf, ns, r, 0, { sign_text = "┃", sign_hl_group = "DiagnosticWarn" })
			end
		end
		if shown then
			local vl = {}
			if c.lost then table.insert(vl, { { "  ▍ line not found: " .. (c.quote[1] or ""), "DiagnosticVirtualTextError" } }) end
			for _, l in ipairs(wrap(c.text, width)) do
				table.insert(vl, { { "  ▍ ", "DiagnosticWarn" }, { l, "DiagnosticVirtualTextWarn" } })
			end
			vim.api.nvim_buf_set_extmark(buf, ns, e, 0, { virt_lines = vl })
		end
	end
end

local function reveal()
	if vim.fn.winline() > vim.fn.winheight(0) - 4 then vim.cmd("normal! zz") end
end

local function at_row(row)
	for i, c in ipairs(comments) do
		if not c.lost and row >= c.s and row <= c.e then return i, c end
	end
end

local function comment(s, e)
	local old
	for _, c in ipairs(comments) do
		if c.s == s and c.e == e then old = c end
	end
	local ref = e > s and ("L%d-%d"):format(s + 1, e + 1) or ("L%d"):format(s + 1)
	vim.ui.input({ prompt = "Comment " .. ref .. ": ", default = old and old.text or nil }, function(text)
		if not text or vim.trim(text) == "" then return end
		if old then
			old.text = text
		else
			local quote = {}
			for r = s, e do table.insert(quote, rtrim(lines[r + 1])) end
			table.insert(comments, { s = s, e = e, quote = quote, text = text })
			table.sort(comments, function(a, b) return a.s < b.s end)
		end
		shown = true
		save()
		render()
		reveal()
	end)
end

local function jump(dir)
	local row = vim.fn.line(".") - 1
	local rows = {}
	for _, c in ipairs(comments) do
		if not c.lost then table.insert(rows, c.s) end
	end
	if dir < 0 then rows = vim.fn.reverse(rows) end
	for _, r in ipairs(rows) do
		if (dir > 0 and r > row) or (dir < 0 and r < row) then return vim.api.nvim_win_set_cursor(0, { r + 1, 0 }) end
	end
end

local map = function(mode, lhs, fn, desc) vim.keymap.set(mode, lhs, fn, { buffer = buf, nowait = true, desc = desc }) end
map("n", "c", function()
	local row = vim.fn.line(".") - 1
	local _, c = at_row(row)
	if c then comment(c.s, c.e) else comment(row, row) end
end, "Comment line")
map("x", "c", function()
	local a, b = vim.fn.line("v") - 1, vim.fn.line(".") - 1
	vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "nx", false)
	comment(math.min(a, b), math.max(a, b))
end, "Comment selection")
map("n", "x", function()
	local i = at_row(vim.fn.line(".") - 1)
	if not i then return end
	table.remove(comments, i)
	save()
	render()
end, "Delete comment")
map("n", "<Tab>", function()
	shown = not shown
	render()
end, "Show/hide comments")
map("n", "]c", function() jump(1) end, "Next comment")
map("n", "[c", function() jump(-1) end, "Previous comment")
map("n", "q", function()
	save()
	vim.cmd("qa!")
end, "Close")
map("n", "<CR>", function()
	save()
	if #comments == 0 then return vim.notify("No comments yet. Press c to add one.", vim.log.levels.WARN) end
	vim.fn.system({ script, "send", pane })
	vim.cmd("qa!")
end, "Send comments")

load()
for _, c in ipairs(comments) do locate(c) end
render()
local top, cur = tonumber(vim.env.ANNOTATE_TOP) or 0, tonumber(vim.env.ANNOTATE_CURSOR) or 0
vim.fn.winrestview({ topline = top + 1, lnum = math.min(cur + 1, #lines), col = 0 })
reveal()
