-- _drift_extended_inputs.lua
-- Extended input drift tests: shift+turn, jump, jump+hold+flip
--
-- Runs via the regression suite harness with custom cases.
-- Usage: dofile("C:\\Users\\user\\git\\cheatengine-mcp-bridge\\tasks\\drift-fix\\_drift_extended_inputs.lua")
--
-- Input bitmask reference:
--   0x01=LEFT, 0x02=RIGHT, 0x04=UP, 0x08=DOWN, 0x10=JUMP, 0x20=SHIFT

local THIS_DIR = (debug.getinfo(1, "S").source:gsub("^@", ""):gsub("/", "\\"):match("^(.*)\\[^\\]+$") or ".")

-- Override regression suite globals before loading it
-- Use mode6 (proven zero-drift pipeline: inject_mode=6, force_direct=2, BB3B10 observer)
_G.FT_REG_MAX_TICKS = 500
_G.FT_REG_REPLAY_REPEATS = 2
_G.FT_REG_BRANCH = "mode6"

_G.FT_REG_CASES = {
  -- 1) Shift + Left: speed boost while turning left
  { name = "shift_left",
    steps = {
      { name = "SHIFT_LEFT", mask = 0x21, ticks = 56 },   -- SHIFT|LEFT
    }
  },

  -- 2) Shift + Right: speed boost while turning right
  { name = "shift_right",
    steps = {
      { name = "SHIFT_RIGHT", mask = 0x22, ticks = 56 },  -- SHIFT|RIGHT
    }
  },

  -- 3) Shift + Left alternating to Shift + Right
  { name = "shift_left_right",
    steps = {
      { name = "SHIFT_LEFT1",  mask = 0x21, ticks = 56 },
      { name = "SHIFT_RIGHT2", mask = 0x22, ticks = 56 },
      { name = "SHIFT_LEFT3",  mask = 0x21, ticks = 56 },
    }
  },

  -- 4) Jump (short tap, then neutral coast)
  { name = "jump_tap",
    steps = {
      { name = "NEUTRAL_LEAD", mask = 0x00, ticks = 30 },  -- straight approach
      { name = "JUMP_PRESS",   mask = 0x10, ticks = 20 },  -- jump tap
      { name = "AIRBORNE",     mask = 0x00, ticks = 80 },  -- coast in air
    }
  },

  -- 5) Jump (hold): longer press for higher jump
  { name = "jump_hold",
    steps = {
      { name = "NEUTRAL_LEAD", mask = 0x00, ticks = 30 },
      { name = "JUMP_HOLD",    mask = 0x10, ticks = 80 },  -- extended hold
      { name = "COAST",        mask = 0x00, ticks = 60 },
    }
  },

  -- 6) Jump + flip: hold jump then add UP (forward flip) while airborne
  { name = "jump_flip_up",
    steps = {
      { name = "NEUTRAL_LEAD",  mask = 0x00, ticks = 30 },
      { name = "JUMP_LAUNCH",   mask = 0x10, ticks = 15 },  -- jump press
      { name = "JUMP_FLIP_UP",  mask = 0x14, ticks = 40 },  -- JUMP|UP (flip)
      { name = "JUMP_HOLD",     mask = 0x10, ticks = 20 },  -- release flip, keep jump
      { name = "COAST",         mask = 0x00, ticks = 60 },  -- release all, land
    }
  },

  -- 7) Jump + flip with DOWN (backflip) for comparison
  { name = "jump_flip_down",
    steps = {
      { name = "NEUTRAL_LEAD",    mask = 0x00, ticks = 30 },
      { name = "JUMP_LAUNCH",     mask = 0x10, ticks = 15 },
      { name = "JUMP_FLIP_DOWN",  mask = 0x18, ticks = 40 },  -- JUMP|DOWN (backflip)
      { name = "JUMP_HOLD",       mask = 0x10, ticks = 20 },
      { name = "COAST",           mask = 0x00, ticks = 60 },
    }
  },

  -- 8) Jump + left turn while airborne (trick grab)
  { name = "jump_turn_left",
    steps = {
      { name = "NEUTRAL_LEAD",   mask = 0x00, ticks = 30 },
      { name = "JUMP_LAUNCH",    mask = 0x10, ticks = 15 },
      { name = "JUMP_LEFT",      mask = 0x11, ticks = 40 },  -- JUMP|LEFT
      { name = "COAST",          mask = 0x00, ticks = 80 },
    }
  },
}

return dofile(THIS_DIR .. "\\_drift_regression_suite.lua")
