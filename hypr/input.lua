-- Keep only your personal input overrides here. Uncommented settings below
-- replace Omarchy's defaults.

-- Keyboard layout and options.
-- See https://wiki.hypr.land/Configuring/Basics/Variables/#input
-- us first so Omarchy Latin keybindings keep working.
-- Alt+Shift is handled only by bindings.lua (hyprctl). No XKB grp:*_toggle —
-- mixed XKB + script switching left the bar on RU while the Mchose stayed US.
hl.config({
  input = {
    kb_layout = "us,ru",
    kb_options = "compose:caps",
  },
})

-- App-specific touchpad scroll speeds.
-- o.window("(Alacritty|kitty|foot)", { scroll_touchpad = 1.5 })
-- o.window("com.mitchellh.ghostty", { scroll_touchpad = 0.2 })

-- Enable touchpad gestures for changing workspaces.
-- See https://wiki.hypr.land/Configuring/Advanced-and-Cool/Gestures/
-- hl.gesture({ fingers = 3, direction = "horizontal", action = "workspace" })

-- Enable touchpad gestures for moving focus (helpful on scrolling layout).
-- hl.gesture({ fingers = 3, direction = "left", action = function() hl.dispatch(hl.dsp.focus({ direction = "l" })) end })
-- hl.gesture({ fingers = 3, direction = "right", action = function() hl.dispatch(hl.dsp.focus({ direction = "r" })) end })

-- Keep Russian layout switch on Alt + Shift (Caps compose kept from stock).
hl.config({ input = { kb_options = "omarchy:shift_caps_compose,grp:alt_shift_toggle" } })
