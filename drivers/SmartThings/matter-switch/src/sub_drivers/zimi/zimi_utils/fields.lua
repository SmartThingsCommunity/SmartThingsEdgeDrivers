-- Copyright © 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

local ZimiFields = {}

-- Zimi manufacturer-specific clusters on Zimi Smarter Switch and Smarter Power Point devices

-- Device-wide settings, on endpoint 0
ZimiFields.DEVICE_CLUSTER_ID = 0x1522FC00
ZimiFields.DEVICE_ENDPOINT = 0
ZimiFields.device = {
  PROX_ENABLE          = 0x0001, -- bool
  PROX_IDLE_BRIGHTNESS = 0x0002, -- uint8, percent
  LED_MODE             = 0x0010, -- uint8: 0 ambient, 1 fixed
  MIN_BRIGHTNESS       = 0x0012, -- uint8, percent
  MAX_BRIGHTNESS       = 0x0013, -- uint8, percent
  ON_COLOR             = 0x0020, -- uint8, palette index
  ON_SOFT_TONE         = 0x0021, -- uint8, white tone 0-100 (percent of the strongest mix)
  OFF_COLOR            = 0x0022, -- uint8, palette index
  OFF_SOFT_TONE        = 0x0023, -- uint8, white tone 0-100
}

-- Per-endpoint settings, on each output and button endpoint
ZimiFields.SWITCH_CLUSTER_ID = 0x1522FC01
ZimiFields.switch = {
  POWER_LOCK_ENABLE    = 0x0010, -- bool
  AUTO_OFF_ENABLE      = 0x0011, -- bool
  AUTO_OFF_TIME_SECOND = 0x0012, -- uint32
  ON_COLOR             = 0x0020, -- nullable uint8 (null: use the device-wide value)
  ON_SOFT_TONE         = 0x0021, -- nullable uint8, white tone 0-100
  OFF_COLOR            = 0x0022, -- nullable uint8
  OFF_SOFT_TONE        = 0x0023, -- nullable uint8, white tone 0-100
}

-- Preference value that stands for a null attribute value ("Device Default", "Last State")
ZimiFields.PREF_NULL = 255

-- Set (persisted) when this sub-driver configures a device; only such devices use the Zimi layout, see
-- zimi_utils/device_configuration.lua uses_zimi_layout
ZimiFields.ZIMI_LAYOUT = "__zimi_layout"

-- momentary.push: Identify time in seconds; only that endpoint's button LED flashes
ZimiFields.IDENTIFY_TIME_S = 5

ZimiFields.POWER_POINT_PRODUCT_IDS = {
  [0x1011] = true, -- Smarter Power Point
  [0x1012] = true, -- Smarter Power Point, Black
  [0x1111] = true, -- Smarter Power Point Accessibility
  [0x1112] = true, -- Smarter Power Point Accessibility, Black
}

ZimiFields.profiles = {
  switch = { parent = "zimi-switch-parent", child = "zimi-switch-child" },
  outlet = { parent = "zimi-outlet-parent", child = "zimi-outlet-child" },
  button = { parent = "zimi-button-parent", child = "zimi-button-child" },
}

return ZimiFields
