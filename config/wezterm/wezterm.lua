-- WezTerm. On Windows it opens WSL and offers the same profiles as Windows Terminal.
--
-- install.sh COPIES this to %USERPROFILE%\.config\wezterm\wezterm.lua on the Windows side
-- (and links it into ~/.config on Linux/macOS, where the Windows parts are skipped).
--
-- Profiles and colour schemes are read from Windows Terminal's own settings.json at
-- startup, never copied here: there is one list to maintain, and this file reaches the
-- public repo while that one names private hosts. Without the file there is just no menu.

local wezterm = require 'wezterm'
local act = wezterm.action
local config = wezterm.config_builder()

local is_windows = wezterm.target_triple:find 'windows' ~= nil

local BASE_SCHEME = 'Dotfiles'

-- Must be a scheme, not config.colors: `colors` would override every profile's own scheme.
-- Same palette as config/alacritty/alacritty.windows.toml.
config.color_schemes = {
  [BASE_SCHEME] = {
    background = '#140B2F',
    foreground = '#E5E5E5',
    ansi = { '#01060E', '#FF7092', '#00FBAC', '#FFFA6A', '#00BFFF', '#DF95FF', '#86CBFE', '#FFFFFF' },
    brights = { '#686868', '#FF8AA4', '#21F6BC', '#FFF787', '#1BCCFD', '#E6AEFE', '#99D6FC', '#FFFFFF' },
  },
}
config.color_scheme = BASE_SCHEME
config.audible_bell = 'Disabled'
config.initial_cols = 100
config.initial_rows = 35

-- ---------------------------------------------------------------------------
-- Windows Terminal profiles
-- ---------------------------------------------------------------------------

local profiles = {} -- in menu order: { name, args, cwd, scheme }
local by_name = {}

local function expand_env(s)
  return (s:gsub('%%([^%%]+)%%', function(name)
    return os.getenv(name)
  end))
end

-- Split a Windows command line on spaces, keeping "quoted parts" whole.
local function split_command(line)
  local args, current, quoted = {}, nil, false
  for c in expand_env(line):gmatch '.' do
    if c == '"' then
      quoted = not quoted
      current = current or ''
    elseif c == ' ' and not quoted then
      if current then
        table.insert(args, current)
      end
      current = nil
    else
      current = (current or '') .. c
    end
  end
  if current then
    table.insert(args, current)
  end
  return args
end

local function convert_scheme(s)
  return {
    background = s.background,
    foreground = s.foreground,
    cursor_bg = s.cursorColor,
    cursor_border = s.cursorColor,
    selection_bg = s.selectionBackground,
    ansi = { s.black, s.red, s.green, s.yellow, s.blue, s.purple, s.cyan, s.white },
    brights = {
      s.brightBlack, s.brightRed, s.brightGreen, s.brightYellow,
      s.brightBlue, s.brightPurple, s.brightCyan, s.brightWhite,
    },
  }
end

local function load_profiles()
  local path = (os.getenv 'LOCALAPPDATA' or '')
    .. '\\Packages\\Microsoft.WindowsTerminal_8wekyb3d8bbwe\\LocalState\\settings.json'
  local file = io.open(path, 'r')
  if not file then
    return
  end
  local text = file:read '*a'
  file:close()
  wezterm.add_to_config_reload_watch_list(path)

  local ok, settings = pcall(wezterm.json_parse, text)
  if not ok then
    wezterm.log_warn('no profiles, cannot parse ' .. path .. ': ' .. tostring(settings))
    return
  end

  for _, s in ipairs(settings.schemes or {}) do
    config.color_schemes[s.name] = convert_scheme(s)
  end

  for _, p in ipairs((settings.profiles or {}).list or {}) do
    -- Profiles Windows Terminal generates itself (Visual Studio, WSL) carry no commandline.
    if p.commandline and not p.hidden then
      local profile = { name = p.name, args = split_command(p.commandline) }
      local dir = p.startingDirectory
      if profile.args[1]:lower():find 'wsl%.exe$' then
        -- A Linux path means nothing as a Windows cwd; hand it to wsl.exe, as WT does.
        if dir and dir:find '^[~/]' then
          table.insert(profile.args, 2, '--cd')
          table.insert(profile.args, 3, dir)
        end
      elseif dir then
        profile.cwd = expand_env(dir)
      end
      -- The default profile keeps the base palette, so it matches a plain new tab.
      if p.guid ~= settings.defaultProfile and config.color_schemes[p.colorScheme or ''] then
        profile.scheme = p.colorScheme
      end
      table.insert(profiles, profile)
      by_name[p.name] = profile
    end
  end
end

-- Which profile a pane was opened from. GLOBAL survives config reloads; flat keys because
-- only top-level assignments to it are dependable.
local function pane_profile(pane)
  local name = wezterm.GLOBAL['profile_' .. pane:pane_id()]
  return name and by_name[name]
end

local function remember(pane, profile)
  wezterm.GLOBAL['profile_' .. pane:pane_id()] = profile.name
end

wezterm.on('open-profile', function(window, _, name)
  local profile = by_name[name]
  if profile then
    local tab, pane = window:mux_window():spawn_tab { args = profile.args, cwd = profile.cwd }
    tab:set_title(profile.name)
    remember(pane, profile)
  end
end)

local function show_profiles(window, pane)
  local choices = {}
  for _, p in ipairs(profiles) do
    table.insert(choices, { id = p.name, label = p.name })
  end
  window:perform_action(
    act.InputSelector {
      title = 'Profiles',
      choices = choices,
      fuzzy = true,
      action = wezterm.action_callback(function(win, p, id)
        if id then
          wezterm.emit('open-profile', win, p, id)
        end
      end),
    },
    pane
  )
end

-- Right-click on the + button, like Windows Terminal's drop-down.
wezterm.on('new-tab-button-click', function(window, pane, button)
  if button == 'Right' and #profiles > 0 then
    show_profiles(window, pane)
    return false
  end
end)

-- WezTerm colours whole windows, not tabs, so follow whichever pane is active.
wezterm.on('update-status', function(window, pane)
  local profile = pane_profile(pane)
  local scheme = profile and profile.scheme or nil
  local overrides = window:get_config_overrides() or {}
  if overrides.color_scheme ~= scheme then
    overrides.color_scheme = scheme
    window:set_config_overrides(overrides)
  end
end)

-- Split and run the same profile again, Windows Terminal's splitMode "duplicate". For an
-- ssh profile that reconnects in the same remote folder (scripts/wt-ssh).
local function duplicate(direction)
  return wezterm.action_callback(function(_, pane)
    local where = direction
    if not where then
      local size = pane:get_dimensions()
      where = size.cols > size.viewport_rows * 2 and 'Right' or 'Bottom'
    end
    local profile = pane_profile(pane)
    if profile then
      remember(pane:split { direction = where, args = profile.args, cwd = profile.cwd }, profile)
    else
      pane:split { direction = where }
    end
  end)
end

-- ---------------------------------------------------------------------------
-- Windows
-- ---------------------------------------------------------------------------

if is_windows then
  load_profiles()

  config.default_prog = { 'wsl.exe', '--cd', '~' }
  config.font = wezterm.font 'JetBrainsMono NFM'
  config.font_size = 11.25

  -- WSL only sees the variables WSLENV names; this one announces 24-bit colour.
  local wslenv = os.getenv 'WSLENV'
  config.set_environment_variables = {
    COLORTERM = 'truecolor',
    WSLENV = (wslenv and wslenv ~= '') and ('COLORTERM:' .. wslenv) or 'COLORTERM',
  }

  -- The same keys as wsl/windows-terminal/settings.json. Its quake mode has no equivalent.
  config.keys = {
    { key = 'Space', mods = 'CTRL|SHIFT', action = wezterm.action_callback(show_profiles) },
    { key = 'T', mods = 'CTRL|SHIFT', action = duplicate 'Right' },
    { key = 'D', mods = 'ALT|SHIFT', action = duplicate() },
    { key = 'v', mods = 'CTRL', action = act.PasteFrom 'Clipboard' },
    {
      -- Copy when something is selected, otherwise the usual interrupt.
      key = 'c',
      mods = 'CTRL',
      action = wezterm.action_callback(function(window, pane)
        if window:get_selection_text_for_pane(pane) ~= '' then
          window:perform_action(act.CopyTo 'Clipboard', pane)
          window:perform_action(act.ClearSelection, pane)
        else
          window:perform_action(act.SendKey { key = 'c', mods = 'CTRL' }, pane)
        end
      end),
    },
  }

  wezterm.on('gui-startup', function(cmd)
    local _, _, window = wezterm.mux.spawn_window(cmd or {})
    window:gui_window():maximize()
  end)
end

return config
