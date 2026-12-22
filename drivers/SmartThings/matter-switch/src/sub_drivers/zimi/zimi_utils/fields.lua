-- Copyright © 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

local data_types = require "st.matter.data_types"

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

-- Preferences of the main device for the settings above, in the order they are written
ZimiFields.device_preferences = {
  { name = "globalOnColor", attribute = ZimiFields.device.ON_COLOR, data_type = data_types.Uint8 },
  { name = "globalOnSoftTone", attribute = ZimiFields.device.ON_SOFT_TONE, data_type = data_types.Uint8 },
  { name = "globalOffColor", attribute = ZimiFields.device.OFF_COLOR, data_type = data_types.Uint8 },
  { name = "globalOffSoftTone", attribute = ZimiFields.device.OFF_SOFT_TONE, data_type = data_types.Uint8 },
  { name = "ledMode", attribute = ZimiFields.device.LED_MODE, data_type = data_types.Uint8 },
  { name = "minBrightness", attribute = ZimiFields.device.MIN_BRIGHTNESS, data_type = data_types.Uint8 },
  { name = "maxBrightness", attribute = ZimiFields.device.MAX_BRIGHTNESS, data_type = data_types.Uint8 },
  { name = "proxEnable", attribute = ZimiFields.device.PROX_ENABLE, data_type = data_types.Boolean },
  { name = "proxIdleBrightness", attribute = ZimiFields.device.PROX_IDLE_BRIGHTNESS, data_type = data_types.Uint8 },
}

-- Per-endpoint settings, on each output endpoint
ZimiFields.SWITCH_CLUSTER_ID = 0x1522FC01
ZimiFields.switch = {
  POWER_LOCK_ENABLE    = 0x0010, -- bool
  AUTO_OFF_ENABLE      = 0x0011, -- bool
  AUTO_OFF_TIME_SECOND = 0x0012, -- uint32
}

-- Preference value that stands for a null attribute value ("Last State")
ZimiFields.PREF_NULL = 255

-- momentary.push: Identify time in seconds; only that endpoint's button LED flashes
ZimiFields.IDENTIFY_TIME_S = 5

return ZimiFields
