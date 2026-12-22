-- Copyright © 2025 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

local clusters = require "st.matter.clusters"

local SwitchFields = {}

SwitchFields.LATEST_REQUESTED_KELVIN = "mostRecentTemp"
SwitchFields.RECEIVED_X = "receivedX"
SwitchFields.RECEIVED_Y = "receivedY"
SwitchFields.HUESAT_SUPPORT = "huesatSupport"

SwitchFields.MIRED_KELVIN_CONVERSION_CONSTANT = 1000000

-- These values are a "sanity check" to check that values we are getting are reasonable
SwitchFields.COLOR_TEMPERATURE_MIRED_MIN = 67   -- 15000 Kelvin
SwitchFields.COLOR_TEMPERATURE_MIRED_MAX = 1000 --  1000 Kelvin

-- These values are the config bounds in the default Matter profiles (e.g. light-level-colorTemperature, light-color-level)
SwitchFields.DEFAULT_MIRED_MIN = 154 -- 6500 Kelvin
SwitchFields.DEFAULT_MIRED_MAX = 455 -- 2200 Kelvin

SwitchFields.SWITCH_LEVEL_LIGHTING_MIN = 1
SwitchFields.CURRENT_HUESAT_ATTR_MIN = 0
SwitchFields.CURRENT_HUESAT_ATTR_MAX = 254

SwitchFields.DEVICE_TYPE_ID = {
  AGGREGATOR = 0x000E,
  BRIDGED_NODE = 0x0013,
  CAMERA = 0x0142,
  CHIME = 0x0146,
  DIMMABLE_PLUG_IN_UNIT = 0x010B,
  DOORBELL = 0x0143,
  ELECTRICAL_SENSOR = 0x0510,
  FAN = 0x002B,
  GENERIC_SWITCH = 0x000F,
  LIGHT_SENSOR = 0x0106,
  IRRIGATION_SYSTEM = 0x0040,
  OCCUPANCY_SENSOR = 0x0107,
  MOUNTED_ON_OFF_CONTROL = 0x010F,
  MOUNTED_DIMMABLE_LOAD_CONTROL = 0x0110,
  ON_OFF_PLUG_IN_UNIT = 0x010A,
  LIGHT = {
    ON_OFF = 0x0100,
    DIMMABLE = 0x0101,
    COLOR_TEMPERATURE = 0x010C,
    EXTENDED_COLOR = 0x010D,
  },
  SWITCH = {
    ON_OFF_LIGHT = 0x0103,
    DIMMER = 0x0104,
    COLOR_DIMMER = 0x0105,
  },
  WATER_VALVE = 0x0042,
  WINDOW_COVERING = 0x0202
}

SwitchFields.device_type_profile_map = {
  [SwitchFields.DEVICE_TYPE_ID.LIGHT.ON_OFF] = "light-binary",
  [SwitchFields.DEVICE_TYPE_ID.LIGHT.DIMMABLE] = "light-level",
  [SwitchFields.DEVICE_TYPE_ID.LIGHT.COLOR_TEMPERATURE] = "light-level-colorTemperature",
  [SwitchFields.DEVICE_TYPE_ID.LIGHT.EXTENDED_COLOR] = "light-color-level",
  [SwitchFields.DEVICE_TYPE_ID.SWITCH.ON_OFF_LIGHT] = "switch-binary",
  [SwitchFields.DEVICE_TYPE_ID.SWITCH.DIMMER] = "switch-level",
  [SwitchFields.DEVICE_TYPE_ID.SWITCH.COLOR_DIMMER] = "switch-color-level",
  [SwitchFields.DEVICE_TYPE_ID.ON_OFF_PLUG_IN_UNIT] = "plug-binary",
  [SwitchFields.DEVICE_TYPE_ID.DIMMABLE_PLUG_IN_UNIT] = "plug-level",
  [SwitchFields.DEVICE_TYPE_ID.MOUNTED_ON_OFF_CONTROL] = "switch-binary",
  [SwitchFields.DEVICE_TYPE_ID.MOUNTED_DIMMABLE_LOAD_CONTROL] = "switch-level",
  [SwitchFields.DEVICE_TYPE_ID.WINDOW_COVERING] = "window-covering"
}

-- COMPONENT_TO_ENDPOINT_MAP is here to preserve the endpoint mapping for
-- devices that were joined to this driver as MCD devices before the transition
-- to join switch devices as parent-child. This value will exist in the device
-- table for devices that joined prior to this transition, and is also used for
-- button devices that require component mapping.
SwitchFields.COMPONENT_TO_ENDPOINT_MAP = "__component_to_endpoint_map"
SwitchFields.IS_PARENT_CHILD_DEVICE = "__is_parent_child_device"

--- If the ASSIGNED_CHILD_KEY field is populated for an endpoint, it should be
--- used as the key in the get_child_by_parent_assigned_key() function. This allows
--- multiple endpoints to associate with the same child device, though right now child
--- devices are keyed using only one endpoint id.
SwitchFields.ASSIGNED_CHILD_KEY = "__assigned_child_key"

SwitchFields.COLOR_TEMP_BOUND_RECEIVED_KELVIN = "__colorTemp_bound_received_kelvin"
SwitchFields.COLOR_TEMP_BOUND_RECEIVED_MIRED = "__colorTemp_bound_received_mired"
SwitchFields.COLOR_TEMP_MIN = "__color_temp_min"
SwitchFields.COLOR_TEMP_MAX = "__color_temp_max"
SwitchFields.LEVEL_BOUND_RECEIVED = "__level_bound_received"
SwitchFields.LEVEL_MIN = "__level_min"
SwitchFields.LEVEL_MAX = "__level_max"
SwitchFields.COLOR_MODE = "__color_mode"
SwitchFields.FLOW_BOUND_RECEIVED = "__flow_bound_received"
SwitchFields.FLOW_MIN = "__flow_min"
SwitchFields.FLOW_MAX = "__flow_max"

SwitchFields.SUBSCRIBED_ATTRIBUTES_KEY = "__subscribed_attributes"

SwitchFields.updated_fields = {
  { current_field_name = "__component_to_endpoint_map_button", updated_field_name = SwitchFields.COMPONENT_TO_ENDPOINT_MAP },
  { current_field_name = "__switch_intialized", updated_field_name = nil },
  { current_field_name = "__energy_management_endpoint", updated_field_name = nil },
  { current_field_name = "__total_imported_energy", updated_field_name = nil },
  { current_field_name = "__last_imported_report_timestamp", updated_field_name = nil },
  { current_field_name = "mostRecentTemp", updated_field_name = nil },
}

SwitchFields.vendor_overrides = {
  [0x115F] = { -- AQARA_MANUFACTURER_ID
    [0x1006] = { ignore_combo_switch_button = true }, -- 3 Buttons(Generic Switch), 1 Channel (Dimmable Light)
    [0x100A] = { ignore_combo_switch_button = true }, -- 1 Buttons(Generic Switch), 1 Channel (Dimmable Light)
    [0x2004] = { is_climate_sensor_w100 = true }, -- Climate Sensor W100, requires unique profile
  },
  [0x117C] = { -- IKEA_MANUFACTURER_ID
    [0x8000] = { is_ikea_scroll = true }, -- BILRESA scroll wheel
    [0x8001] = { is_ikea_dual_button = true}, -- BILRESA dual button
  },
  [0x1189] = { -- LEDVANCE_MANUFACTURER_ID
    [0x0891] = { target_profile = "switch-binary", initial_profile = "light-binary" },
  },
  [0x1285] = { -- HAGER_MANUFACTURER_ID
    [0x0005] = { needs_hager_subdriver = true }, -- Hager HBnet 1g switch
    [0x0006] = { needs_hager_subdriver = true }, -- Hager HBnet 2g switch
    [0x0007] = { needs_hager_subdriver = true }, -- Hager HBnet PIR 1.1M
    [0x000A] = { needs_hager_subdriver = true }, -- Hager HBnet PIR 2.2M
    [0x000C] = { needs_hager_subdriver = true, is_non_bridge_type = true }, -- Hager Rotary Dimmer
  },
  [0x130A] = { -- EVE_MANUFACTURER_ID
    [0x0050] = { needs_eve_energy_subdriver = true }, -- Eve Energy EU
    [0x0053] = { needs_eve_energy_subdriver = true }, -- Eve Energy US
    [0x0054] = { needs_eve_energy_subdriver = true }, -- Eve Energy UK
    [0x005E] = { needs_eve_energy_subdriver = true }, -- Eve Energy AU
    [0x0069] = { needs_eve_energy_subdriver = true }, -- Eve Energy Outlet US
    [0x006A] = { needs_eve_energy_subdriver = true }, -- Eve Energy CH
    [0x006B] = { needs_eve_energy_subdriver = true }, -- Eve Energy Outlet EU
  },
  [0x1321] = { -- SONOFF_MANUFACTURER_ID
    [0x000C] = { target_profile = "switch-binary", initial_profile = "plug-binary" },
    [0x000D] = { target_profile = "switch-binary", initial_profile = "plug-binary" },
  },
  [0x1209] = { -- BOSCH_MANUFACTURER_ID
    [0x3013] = {target_profile = "light-level-battery-illuminance-motion-temperature"},
  },
  [0x1407] = { -- THIRD_REALITY_MANUFACTURER_ID
    [0x1098] = { is_third_reality_garage_door = true },
    [0x1388] = { is_third_reality_mk1 = true},
  },
  [0x1522] = { -- ZIMI_MANUFACTURER_ID
    [0x1011] = { needs_zimi_subdriver = true, metered_output_profile = "zimi-outlet" }, -- Smarter Power Point
    [0x1012] = { needs_zimi_subdriver = true, metered_output_profile = "zimi-outlet" }, -- Smarter Power Point, Black
    [0x1041] = { needs_zimi_subdriver = true, metered_output_profile = "zimi-switch" }, -- Smarter Switch 1 Button
    [0x1042] = { needs_zimi_subdriver = true, metered_output_profile = "zimi-switch" }, -- Smarter Switch 2 Button
    [0x1044] = { needs_zimi_subdriver = true, metered_output_profile = "zimi-switch" }, -- Smarter Switch 4 Button
    [0x1046] = { needs_zimi_subdriver = true, metered_output_profile = "zimi-switch" }, -- Smarter Switch 6 Button
    [0x1111] = { needs_zimi_subdriver = true, metered_output_profile = "zimi-outlet" }, -- Smarter Power Point Accessibility
    [0x1112] = { needs_zimi_subdriver = true, metered_output_profile = "zimi-outlet" }, -- Smarter Power Point Accessibility, Black
    [0x1143] = { needs_zimi_subdriver = true, metered_output_profile = "zimi-switch" }, -- Smarter Switch 3 Button Accessibility
  },
}

--- A one-to-many table of VID + PIDs, indicating devices that require the "Switch"
--- category  when that is otherwise non-default. These overrides are applied during
--- device profiling to ensure an accurate display in the SmartThings app.
SwitchFields.switch_category_vendor_overrides = {
  [0x1432] = -- Elko
    {0x1000},
  [0x130A] = -- Eve
    {0x005D, 0x0043},
  [0x1339] = -- GE
    {0x007D, 0x0074, 0x0075},
  [0x1372] = -- Innovation Matters
    {0x0002},
  [0x1189] = -- Ledvance
    {0x0891, 0x0892},
  [0x1021] = -- Legrand
    {0x0005},
  [0x109B] = -- Leviton
    {0x1001, 0x1000, 0x100B, 0x100E, 0x100C, 0x100D, 0x1009, 0x1003, 0x1004, 0x1002},
  [0x142B] = -- LeTianPai
    {0x1004, 0x1003, 0x1002},
  [0x1509] = -- SmartSetup
    {0x0004, 0x0001},
  [0x1321] = -- SONOFF
    {0x000B, 0x000C, 0x000D},
  [0x147F] = -- U-Tec
    {0x0004},
  [0x139C] = -- Zemismart
    {0xEEE2, 0xAB08, 0xAB31, 0xAB04, 0xAB01, 0xAB43, 0xAB02, 0xAB03, 0xAB05}
}

--- A one-to-many table of VID + PIDs, indicating devices that were WWST certified
--- using profiles that store various embedded color temp ranges. These profile are deprecated,
--- as devices must report this information directly via Min/MaxMireds attributes instead
--- of relying on a unique profiles. But to ensure continued compatibility with already certified
--- devices, we forcibly ensure these fingerprint contracts are maintained.
SwitchFields.deprecated_color_temperature_profile_vendor_overrides = {
  [0x115a] = -- Nanoleaf
    {0x0035, 0x0036, 0x0041, 0x0043, 0x0044, 0x0711, 0x0047, 0x0048, 0x0049, 0x004B},
  [0x1160] = -- Sengled
    {0x9002},
  [0x147F] = -- U-Tec
    {0x0002},
  [0x1339] = -- GE
    {0x00B1, 0x0083, 0x00B6, 0x00B5, 0x00AF, 0x00B4, 0x00AE, 0x002C, 0x0029, 0x002A,
     0x002B, 0x0089, 0x002E, 0x0062, 0x00AB, 0x0061, 0x0068, 0x006E, 0x007B, 0x006D,
     0x006B, 0x00AD, 0x0069, 0x0065, 0x0015, 0x006C, 0x0016},
  [0x1168] = -- AiDot
    {0x03F4, 0x03F3, 0x03F2, 0x0405, 0x03ec, 0x03eb, 0x03ea, 0x03e8, 0x03f8, 0x03F5,
     0x1000, 0x03EE, 0x03ED, 0x03EF, 0x03f9, 0x03FB, 0x03FC},
  [0x115F] = -- Aqara
    {0x1802, 0x1806},
  [0x1423] = -- Lifx
    {0x00A1, 0x00A2, 0x00A8, 0x00A9, 0x00AB, 0x00AD, 0x00AE, 0x00AF, 0x00B0, 0x00B2,
     0x00B3, 0x00B4, 0x00B9, 0x00C9, 0x00DB, 0x00DC, 0x00D5, 0x00D7, 0x00D9, 0x0077},
  [0x1312] = -- Yeelight
    {0x0001},
  [0x1407] = -- ThirdReality
    {0x1088},
  [0x1396] = -- Linkind
    {0x1000}
}

--- A one-to-many table of VID + PIDs, indicating color light devices that should be profiled with
--- "light-color-level-illuminance-motion" when they expose an OccupancySensing endpoint. Devices
--- in deprecated_color_temperature_profile_vendor_overrides take precedence and are never re-profiled.
SwitchFields.color_motion_profile_vendor_overrides = {
  [0x1407] = -- ThirdReality
    {0x1401}
}

SwitchFields.operational_state_command_map = {
  [clusters.OperationalState.commands.Pause.ID] = "pause",
  [clusters.OperationalState.commands.Resume.ID] = "resume"
}

--- stores a table of endpoints that support the Electrical Sensor device type, used during profiling
--- in AvailableEndpoints and PartsList handlers for SET and TREE PowerTopology features, respectively
SwitchFields.ELECTRICAL_SENSOR_EPS = "__electrical_sensor_eps"

--- used in tandem with an EP ID. Stores the required electrical tags "-power", "-energy-powerConsumption", etc.
--- for an Electrical Sensor EP with a "primary" endpoint, used during device profiling.
SwitchFields.ELECTRICAL_TAGS = "__electrical_tags"

SwitchFields.profiling_data = {
  POWER_TOPOLOGY = "__power_topology",
  BATTERY_SUPPORT = "__battery_support",
}

SwitchFields.battery_support = {
  NO_BATTERY = "NO_BATTERY",
  BATTERY_LEVEL = "BATTERY_LEVEL",
  BATTERY_PERCENTAGE = "BATTERY_PERCENTAGE",
}

SwitchFields.ENERGY_METER_OFFSET = "__energy_meter_offset"
SwitchFields.CUMULATIVE_REPORTS_SUPPORTED = "__cumulative_reports_supported"
SwitchFields.LAST_IMPORTED_REPORT_TIMESTAMP = "__last_imported_report_timestamp"
SwitchFields.MINIMUM_ST_ENERGY_REPORT_INTERVAL = (15 * 60) -- 15 minutes, reported in seconds

SwitchFields.START_BUTTON_PRESS = "__start_button_press"
SwitchFields.TIMEOUT_THRESHOLD = 10 --arbitrary timeout
SwitchFields.HELD_THRESHOLD = 1

-- this is the number of buttons for which we have a static profile already made
SwitchFields.STATIC_BUTTON_PROFILE_SUPPORTED = {1, 2, 3, 4, 5, 6, 7, 8, 9}

-- Some switches will send a MultiPressComplete event as part of a long press sequence. Normally the driver will create a
-- button capability event on receipt of MultiPressComplete, but in this case that would result in an extra event because
-- the "held" capability event is generated when the LongPress event is received. The IGNORE_NEXT_MPC flag is used
-- to tell the driver to ignore MultiPressComplete if it is received after a long press to avoid this extra event.
SwitchFields.IGNORE_NEXT_MPC = "__ignore_next_mpc"

-- These are essentially storing the supported features of a given endpoint
-- TODO: add an is_feature_supported_for_endpoint function to matter.device that takes an endpoint
SwitchFields.EMULATE_HELD = "__emulate_held" -- for non-MSR (MomentarySwitchRelease) devices we can emulate this on the software side
SwitchFields.SUPPORTS_MULTI_PRESS = "__multi_button" -- for MSM devices (MomentarySwitchMultiPress), create an event on receipt of MultiPressComplete
SwitchFields.INITIAL_PRESS_ONLY = "__initial_press_only" -- for devices that support MS (MomentarySwitch), but not MSR (MomentarySwitchRelease)

SwitchFields.TEMP_BOUND_RECEIVED = "__temp_bound_received"
SwitchFields.TEMP_MIN = "__temp_min"
SwitchFields.TEMP_MAX = "__temp_max"

SwitchFields.ZERO_TRANSITION_TIME = 0 -- 0.0 seconds
SwitchFields.DEFAULT_STEP_TRANSITION_TIME = 3 -- 0.3 seconds, measured in tenths of a second as per the Matter spec

SwitchFields.TRANSITION_TIME = {
  SWITCH_LEVEL_STEP = "__switch_level_step_transition_time",
  COLOR_TEMP_STEP = "__color_temp_step_transition_time",
}

-- For Level/Color Control cluster commands, this field indicates which bits in the OptionsOverride field are valid. In this case, we specify that the ExecuteIfOff option (bit 1) may be overridden.
SwitchFields.OPTIONS_MASK = 0x01
-- the OptionsOverride field's first bit overrides the ExecuteIfOff option, defining whether the command should take effect when the device is off.
SwitchFields.HANDLE_COMMAND_IF_OFF = 0x01
SwitchFields.IGNORE_COMMAND_IF_OFF = 0x00

return SwitchFields
