local M = {}

local ns = vim.api.nvim_create_namespace 'tla_sany'
local group = vim.api.nvim_create_augroup('tla_nvim', { clear = true })

local defaults = {
  backend = 'auto', -- 'auto' | 'path' | 'java' | 'nix'
  jar = nil, -- defaults to $TLA2TOOLS_JAR
  nix_pkg = 'nixpkgs#tlaplus18',
  parse_on_save = true,
  tlc_args = { '-difftrace', '-workers', 'auto' },
}

local cfg = vim.deepcopy(defaults)
local state = {
  tlc_proc = nil,
  out_buf = nil,
  out_win = nil,
  src_win = nil,
  spec_dir = nil,
  sany_seq = {},
  no_spec_te = {},
}

local function notify(msg, level)
  vim.notify('[tla] ' .. msg, level or vim.log.levels.INFO)
end

local function jar_path()
  local p = cfg.jar or vim.env.TLA2TOOLS_JAR
  if p and p ~= '' and vim.fn.filereadable(p) == 1 then
    return p
  end
end

local function resolve_cmd(tool, args)
  local bin = tool == 'sany' and 'tlasany' or 'tlc'
  local class = tool == 'sany' and 'tla2sany.SANY' or 'tlc2.TLC'
  local order = cfg.backend == 'auto' and { 'path', 'java', 'nix' } or { cfg.backend }

  for _, kind in ipairs(order) do
    if kind == 'path' and vim.fn.executable(bin) == 1 then
      return vim.list_extend({ bin }, args), 'path:' .. bin
    elseif kind == 'java' then
      local jar = jar_path()
      if jar and vim.fn.executable 'java' == 1 then
        return vim.list_extend({ 'java', '-XX:+UseParallelGC', '-cp', jar, class }, args), 'java:' .. jar
      end
    elseif kind == 'nix' and vim.fn.executable 'nix' == 1 then
      return vim.list_extend({ 'nix', 'shell', cfg.nix_pkg, '-c', bin }, args), 'nix:' .. cfg.nix_pkg
    end
  end

  return nil, ('no TLA+ backend found (backend=%s; need tlc on PATH, $TLA2TOOLS_JAR + java, or nix)'):format(cfg.backend)
end

local function parse_sany_diagnostics(output, module_name)
  local diags = {}
  local lines = vim.split(output, '\n', { plain = true })
  local i = 1
  while i <= #lines do
    local line = lines[i]
    local lnum, col = line:match 'Encountered .- at line (%d+), column (%d+)'
    if lnum then
      local prev = i > 1 and lines[i - 1]:match '^Was expecting .+' or nil
      local msg = prev and (prev .. '; ' .. vim.trim(line)) or vim.trim(line)
      diags[#diags + 1] = {
        lnum = tonumber(lnum) - 1,
        col = math.max(tonumber(col) - 1, 0),
        severity = vim.diagnostic.severity.ERROR,
        source = 'sany',
        message = msg,
      }
      i = i + 1
    else
      local l1, c1, l2, c2, mod = line:match '^line (%d+), col (%d+) to line (%d+), col (%d+) of module ([%w_]+)'
      if l1 then
        i = i + 1
        while i <= #lines and vim.trim(lines[i]) == '' do
          i = i + 1
        end
        local msg_lines = {}
        while i <= #lines and vim.trim(lines[i]) ~= '' and not lines[i]:match '^line %d+, col %d+' do
          msg_lines[#msg_lines + 1] = vim.trim(lines[i])
          i = i + 1
        end
        if not module_name or mod == module_name then
          diags[#diags + 1] = {
            lnum = tonumber(l1) - 1,
            end_lnum = tonumber(l2) - 1,
            col = math.max(tonumber(c1) - 1, 0),
            end_col = tonumber(c2),
            severity = vim.diagnostic.severity.ERROR,
            source = 'sany',
            message = table.concat(msg_lines, ' '),
          }
        end
      else
        i = i + 1
      end
    end
  end
  return diags
end

function M.parse(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  local file = vim.api.nvim_buf_get_name(buf)
  if file == '' or not file:match '%.tla$' then
    notify('current buffer is not a .tla file', vim.log.levels.WARN)
    return
  end

  local cmd, err = resolve_cmd('sany', { vim.fs.basename(file) })
  if not cmd then
    notify(err, vim.log.levels.ERROR)
    return
  end

  local seq = (state.sany_seq[buf] or 0) + 1
  state.sany_seq[buf] = seq
  local mod = vim.fn.fnamemodify(file, ':t:r')

  vim.system(cmd, { cwd = vim.fs.dirname(file), text = true }, function(res)
    vim.schedule(function()
      if state.sany_seq[buf] ~= seq or not vim.api.nvim_buf_is_valid(buf) then
        return
      end
      local out = (res.stdout or '') .. '\n' .. (res.stderr or '')
      local diags = parse_sany_diagnostics(out, mod)
      if res.code ~= 0 and #diags == 0 then
        diags = { { lnum = 0, col = 0, severity = vim.diagnostic.severity.ERROR, source = 'sany', message = vim.trim(out) } }
      end
      vim.diagnostic.set(ns, buf, diags)
    end)
  end)
end

local function jump_to_state_location()
  local buf = state.out_buf
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local lines = vim.api.nvim_buf_get_lines(buf, 0, row, false)
  for idx = #lines, 1, -1 do
    local lnum, col, mod = lines[idx]:match 'line (%d+), col (%d+) to line %d+, col %d+ of module ([%w_]+)'
    if lnum and state.spec_dir then
      local target = vim.fs.joinpath(state.spec_dir, mod .. '.tla')
      if vim.fn.filereadable(target) == 0 then
        notify('module not found: ' .. target, vim.log.levels.WARN)
        return
      end
      if state.src_win and vim.api.nvim_win_is_valid(state.src_win) then
        vim.api.nvim_set_current_win(state.src_win)
      else
        vim.cmd 'wincmd p'
      end
      vim.cmd.edit(vim.fn.fnameescape(target))
      vim.api.nvim_win_set_cursor(0, { tonumber(lnum), math.max(tonumber(col) - 1, 0) })
      vim.cmd 'normal! zz'
      return
    elseif lines[idx]:match '^State %d+:' then
      notify('no source location on ' .. lines[idx])
      return
    end
  end
  notify 'cursor is not inside a trace state'
end

local function jump_state(dir)
  local flag = dir > 0 and 'W' or 'bW'
  vim.fn.search('^State \\d\\+:', flag)
end

local function open_output(title, lines)
  if not state.out_buf or not vim.api.nvim_buf_is_valid(state.out_buf) then
    state.out_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[state.out_buf].bufhidden = 'hide'
    vim.bo[state.out_buf].filetype = 'tla_output'
    vim.api.nvim_buf_set_name(state.out_buf, 'tla://output')
    vim.keymap.set('n', 'q', '<cmd>close<cr>', { buffer = state.out_buf, silent = true, desc = 'Close TLA output' })
    vim.keymap.set('n', '<CR>', jump_to_state_location, { buffer = state.out_buf, silent = true, desc = 'Jump to trace action' })
    vim.keymap.set('n', ']s', function() jump_state(1) end, { buffer = state.out_buf, silent = true, desc = 'Next trace state' })
    vim.keymap.set('n', '[s', function() jump_state(-1) end, { buffer = state.out_buf, silent = true, desc = 'Previous trace state' })
  end

  if not state.out_win or not vim.api.nvim_win_is_valid(state.out_win) then
    state.src_win = vim.api.nvim_get_current_win()
    vim.cmd 'botright 16split'
    state.out_win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(state.out_win, state.out_buf)
    vim.wo[state.out_win].wrap = false
    vim.wo[state.out_win].number = false
    vim.fn.matchadd('ErrorMsg', '^Error:.*')
    vim.fn.matchadd('DiagnosticOk', '^Model checking completed\\. No error.*')
    vim.fn.matchadd('Title', '^State \\d\\+:.*')
    vim.fn.matchadd('Statement', '^/\\\\ \\S\\+')
    vim.api.nvim_set_current_win(state.src_win)
  end

  vim.bo[state.out_buf].modifiable = true
  vim.api.nvim_buf_set_lines(state.out_buf, 0, -1, false, vim.list_extend({ '# ' .. title, '' }, lines))
  vim.bo[state.out_buf].modifiable = false
end

local function find_spec_and_cfg(explicit_cfg, force_pick, cb)
  local file = vim.api.nvim_buf_get_name(0)
  if file == '' then
    notify('save buffer first', vim.log.levels.WARN)
    return
  end
  local dir = vim.fs.dirname(file)
  local base = vim.fn.fnamemodify(file, ':t:r')

  if file:match '%.cfg$' then
    local spec = vim.fs.joinpath(dir, base .. '.tla')
    if vim.fn.filereadable(spec) == 1 then
      return cb(spec, file)
    end
    local stripped = base:gsub('^MC', '')
    spec = vim.fs.joinpath(dir, stripped .. '.tla')
    if vim.fn.filereadable(spec) == 1 then
      return cb(spec, file)
    end
    local tlas = vim.fn.globpath(dir, '*.tla', false, true)
    if #tlas == 1 then
      return cb(tlas[1], file)
    end
    vim.ui.select(tlas, { prompt = 'Select TLA+ spec:', format_item = vim.fs.basename }, function(choice)
      if choice then cb(choice, file) end
    end)
    return
  end

  if not file:match '%.tla$' then
    notify('open a .tla or .cfg file first', vim.log.levels.WARN)
    return
  end

  local function finish(cfg_file)
    local cfg_base = vim.fn.fnamemodify(cfg_file, ':t:r')
    local matching_spec = vim.fs.joinpath(dir, cfg_base .. '.tla')
    cb(vim.fn.filereadable(matching_spec) == 1 and matching_spec or file, cfg_file)
  end

  if explicit_cfg and explicit_cfg ~= '' then
    local path = vim.fs.abspath(explicit_cfg)
    if vim.fn.filereadable(path) == 0 then
      path = vim.fs.joinpath(dir, explicit_cfg)
    end
    if vim.fn.filereadable(path) == 0 then
      notify('cfg not found: ' .. explicit_cfg, vim.log.levels.ERROR)
      return
    end
    return finish(path)
  end

  local default_cfg = vim.fs.joinpath(dir, base .. '.cfg')
  if not force_pick and vim.fn.filereadable(default_cfg) == 1 then
    return finish(default_cfg)
  end

  local cfgs = vim.fn.globpath(dir, '*.cfg', false, true)
  if #cfgs == 0 then
    notify('no .cfg file found in ' .. dir .. ' (run :TlaCfg to create one)', vim.log.levels.WARN)
    return
  elseif #cfgs == 1 then
    return finish(cfgs[1])
  end

  vim.ui.select(cfgs, { prompt = 'Select TLC config:', format_item = vim.fs.basename }, function(choice)
    if choice then finish(choice) end
  end)
end

local function with_no_spec_te_flag(cb)
  local probe_cmd, key = resolve_cmd('tlc', { '-h' })
  if not probe_cmd then
    notify(key, vim.log.levels.ERROR)
    return
  end
  if state.no_spec_te[key] ~= nil then
    return cb(state.no_spec_te[key] and { '-noGenerateSpecTE' } or {})
  end
  vim.system(probe_cmd, { text = true }, function(res)
    local out = (res.stdout or '') .. (res.stderr or '')
    state.no_spec_te[key] = out:find('noGenerateSpecTE', 1, true) ~= nil
    vim.schedule(function()
      cb(state.no_spec_te[key] and { '-noGenerateSpecTE' } or {})
    end)
  end)
end

function M.stop()
  if state.tlc_proc then
    state.tlc_proc:kill(15)
    state.tlc_proc = nil
    notify 'stopped TLC'
  end
end

local function split_check_args(fargs)
  local explicit_cfg, extra = nil, {}
  for _, a in ipairs(fargs or {}) do
    if not explicit_cfg and a:match '%.cfg$' then
      explicit_cfg = a
    else
      extra[#extra + 1] = a
    end
  end
  return explicit_cfg, extra
end

function M.check(explicit_cfg, force_pick, user_args)
  M.stop()
  find_spec_and_cfg(explicit_cfg, force_pick, function(spec, cfg_file)
    with_no_spec_te_flag(function(extra)
      local tmp = vim.fn.tempname()
      vim.fn.mkdir(tmp, 'p')
      local args = vim.list_extend(vim.deepcopy(cfg.tlc_args), extra)
      vim.list_extend(args, user_args or {})
      vim.list_extend(args, { '-cleanup', '-metadir', tmp, '-config', vim.fs.basename(cfg_file), vim.fs.basename(spec) })

      local cmd, err = resolve_cmd('tlc', args)
      if not cmd then
        vim.fn.delete(tmp, 'rf')
        notify(err, vim.log.levels.ERROR)
        return
      end

      local title = ('TLC %s (%s)'):format(vim.fs.basename(spec), vim.fs.basename(cfg_file))
      state.spec_dir = vim.fs.dirname(spec)
      open_output(title, { 'Running...', '', 'Keys: <CR> jump to action | ]s/[s next/prev state | q close' })

      state.tlc_proc = vim.system(cmd, { cwd = state.spec_dir, text = true }, function(res)
        vim.schedule(function()
          vim.fn.delete(tmp, 'rf')
          state.tlc_proc = nil
          local raw = vim.trim((res.stdout or '') .. '\n' .. (res.stderr or ''))
          local lines = vim.split(raw, '\n', { plain = true })
          local status = res.code == 0 and 'PASS' or ('FAIL (exit ' .. tostring(res.code) .. ')')
          open_output(title .. ' - ' .. status, lines)
        end)
      end)
    end)
  end)
end

function M.graph(explicit_cfg, user_args)
  if vim.fn.executable 'dot' == 0 then
    notify('graphviz `dot` is not installed', vim.log.levels.ERROR)
    return
  end
  M.stop()
  find_spec_and_cfg(explicit_cfg, false, function(spec, cfg_file)
    with_no_spec_te_flag(function(extra)
      local tmp = vim.fn.tempname()
      vim.fn.mkdir(tmp, 'p')
      local dot_base = vim.fs.joinpath(tmp, 'states')
      local args = vim.list_extend(vim.deepcopy(cfg.tlc_args), extra)
      vim.list_extend(args, user_args or {})
      vim.list_extend(args, {
        '-cleanup',
        '-metadir', tmp,
        '-dump', 'dot,actionlabels,colorize', dot_base,
        '-config', vim.fs.basename(cfg_file),
        vim.fs.basename(spec),
      })

      local cmd, err = resolve_cmd('tlc', args)
      if not cmd then
        vim.fn.delete(tmp, 'rf')
        notify(err, vim.log.levels.ERROR)
        return
      end

      notify('rendering state graph for ' .. vim.fs.basename(spec) .. '...')
      state.tlc_proc = vim.system(cmd, { cwd = vim.fs.dirname(spec), text = true }, function()
        vim.schedule(function()
          local dot_file = dot_base .. '.dot'
          if vim.fn.filereadable(dot_file) == 0 then
            vim.fn.delete(tmp, 'rf')
            state.tlc_proc = nil
            notify('TLC did not produce a .dot graph', vim.log.levels.ERROR)
            return
          end
          local svg_file = vim.fs.joinpath(tmp, vim.fn.fnamemodify(spec, ':t:r') .. '.svg')
          vim.system({ 'dot', '-Tsvg', dot_file, '-o', svg_file }, {}, function(dres)
            vim.schedule(function()
              state.tlc_proc = nil
              if dres.code ~= 0 then
                notify('dot failed: ' .. (dres.stderr or ''), vim.log.levels.ERROR)
                return
              end
              vim.ui.open(svg_file)
              notify('opened ' .. svg_file)
            end)
          end)
        end)
      end)
    end)
  end)
end

function M.open_cfg()
  local file = vim.api.nvim_buf_get_name(0)
  if not file:match '%.tla$' then
    notify('open a .tla file first', vim.log.levels.WARN)
    return
  end
  local target = file:gsub('%.tla$', '.cfg')
  local is_new = vim.fn.filereadable(target) == 0
  vim.cmd('vsplit ' .. vim.fn.fnameescape(target))
  if is_new then
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'INIT Init', 'NEXT Next', 'INVARIANT TypeOK' })
  end
end

local function is_tla_cfg(file)
  if not file:match '%.cfg$' then
    return false
  end
  return #vim.fn.globpath(vim.fs.dirname(file), '*.tla', false, true) > 0
end

local function attach(buf)
  if vim.b[buf].tla_attached then
    return
  end
  local file = vim.api.nvim_buf_get_name(buf)
  local ft = vim.bo[buf].filetype
  if ft ~= 'tla' and not is_tla_cfg(file) then
    return
  end
  vim.b[buf].tla_attached = true
  if ft == 'tla' then
    vim.bo[buf].commentstring = '\\* %s'
  end

  local function map(lhs, rhs, desc)
    vim.keymap.set('n', lhs, rhs, { buffer = buf, silent = true, desc = 'TLA+: ' .. desc })
  end
  map('<leader>mp', function() M.parse(buf) end, 'Parse (SANY)')
  map('<leader>mc', function() M.check() end, 'Check (TLC)')
  map('<leader>mC', function() M.check(nil, true) end, 'Check (pick .cfg)')
  map('<leader>mg', function() M.graph() end, 'State graph (SVG)')
  map('<leader>mf', M.open_cfg, 'Open/create .cfg')
  map('<leader>mx', M.stop, 'Stop TLC')
end

function M.setup(opts)
  cfg = vim.tbl_deep_extend('force', defaults, opts or {})

  vim.api.nvim_create_user_command('TlaParse', function() M.parse() end, { desc = 'Parse current TLA+ spec with SANY' })
  vim.api.nvim_create_user_command('TlaCheck', function(o)
    local c, extra = split_check_args(o.fargs)
    M.check(c, o.bang, extra)
  end, {
    bang = true,
    nargs = '*',
    complete = 'file',
    desc = 'Model check TLA+ spec with TLC ([cfg] [tlc flags...])',
  })
  vim.api.nvim_create_user_command('TlaGraph', function(o)
    local c, extra = split_check_args(o.fargs)
    M.graph(c, extra)
  end, {
    nargs = '*',
    complete = 'file',
    desc = 'Render TLC state graph as SVG ([cfg] [tlc flags...])',
  })
  vim.api.nvim_create_user_command('TlaCfg', M.open_cfg, { desc = 'Open or create matching .cfg file' })
  vim.api.nvim_create_user_command('TlaStop', M.stop, { desc = 'Stop running TLC process' })

  vim.api.nvim_clear_autocmds { group = group }
  vim.api.nvim_create_autocmd('FileType', {
    group = group,
    pattern = { 'tla', 'cfg' },
    callback = function(ev) attach(ev.buf) end,
  })
  if cfg.parse_on_save then
    vim.api.nvim_create_autocmd('BufWritePost', {
      group = group,
      pattern = '*.tla',
      callback = function(ev) M.parse(ev.buf) end,
    })
  end

  local ok, wk = pcall(require, 'which-key')
  if ok and type(wk.add) == 'function' then
    wk.add { { '<leader>m', group = '[M]odel (TLA+)' } }
  end

  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then
      attach(buf)
    end
  end
end

M._parse_sany_diagnostics = parse_sany_diagnostics
return M
