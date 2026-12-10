-- Sensi Lite ST25Z (Copeland 1F76U-22ZB); per Copeland firmware team, the Zigbee Basic
-- cluster may report either the OEM code or the retail code, for either color variant
local SENSI_ST25Z_MODELS = {
  ["1F76U-22Z2W"] = true, -- OEM, white
  ["1F76U-22Z2B"] = true, -- OEM, black
  ["ST25ZW"] = true, -- retail, white
  ["ST25ZB"] = true, -- retail, black
}

local function can_handle_thermostat_sensi_st25z(opts, driver, device, ...)
  if device:get_manufacturer() == "Copeland" and SENSI_ST25Z_MODELS[device:get_model()] then
    return true, require "thermostat-sensi-st25z"
  end
  return false
end

return can_handle_thermostat_sensi_st25z
