-- Copyright 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

return function(opts, driver, device)
  local consts = require "lock_utils.constants"
  -- a device that is not migrated to lockUsers/lockCredentials is handled by the legacy handlers
  if not device:get_field(consts.DRIVER_STATE.SLGA_MIGRATED) then
    return false
  end
  local fingerprints = require("shinasystems.fingerprints")
  for _, fingerprint in ipairs(fingerprints) do
    if device:get_manufacturer() == fingerprint.mfr and device:get_model() == fingerprint.model then
      return true, require("shinasystems")
    end
  end
  return false
end
