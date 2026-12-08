-- Copyright 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

-- Reads every user code slot of the lock in turn, recording the codes it holds. Each read is a
-- consts.SYNC.CODES_FROM_LOCK operation, so the device is busy while it runs and an unanswered read is sent again.

local capabilities = require "st.capabilities"
local consts       = require "lock_utils.constants"
local lock_utils   = require "lock_utils.utils"
local operations   = require "lock_utils.operations"
local tables       = require "lock_utils.tables"
--- @type st.zwave.CommandClass.UserCode
local UserCode     = (require "st.zwave.CommandClass.UserCode")({ version = 1 })

local code_sync = {}

local function read_slot(device, code_index)
  operations.start(device, consts.SYNC.CODES_FROM_LOCK, nil, code_index)
  device:send(UserCode:Get({ user_identifier = code_index }))
end

function code_sync.sync_device_state(device)
  -- skip if unsupported, already synced, or busy (including a sync already in progress).
  if not (device:supports_capability(capabilities.lockCredentials) and
    device:get_field(consts.SYNC.CODES_SYNCED) ~= consts.SYNC.CODES_SYNC_VERSION and
    not operations.is_busy(device)) then
    return
  end

  -- a persisted index from a sync begun under a different sync version is stale; start over.
  if device:get_field(consts.SYNC.CODE_INDEX_VERSION) ~= consts.SYNC.CODES_SYNC_VERSION then
    device:set_field(consts.SYNC.CODE_INDEX, nil, { persist = true })
  end

  -- if consts.SYNC.CODE_INDEX is nil, we haven't started syncing codes from the lock yet, so start the
  -- process from the first valid index. Persist the index so we can resume after a restart as needed.
  if (device:get_field(consts.SYNC.CODE_INDEX) == nil) then
    device:set_field(consts.SYNC.CODE_INDEX, tables.get_minimum(device, "credentials"), { persist = true })
    device:set_field(consts.SYNC.CODE_INDEX_VERSION, consts.SYNC.CODES_SYNC_VERSION, { persist = true })
  end
  read_slot(device, device:get_field(consts.SYNC.CODE_INDEX))
end

-- Advance the sync-codes-from-lock flow after a report for the current code index (consts.SYNC.CODE_INDEX).
-- `occupied` is true when the lock reported an occupied slot at that index; `available` is true only when
-- it explicitly reported the slot as available. Any other status (reserved, disabled, unknown) neither
-- resets nor advances the consecutive-unoccupied counter, so it can't end the sync early.
function code_sync.continue_code_sync(device, occupied, available)
  local code_index = device:get_field(consts.SYNC.CODE_INDEX)
  if code_index == nil then return end

  if occupied then
    lock_utils.add_reported_credential(device, code_index)
    -- reset the consecutive unoccupied codes counter since we found an occupied code
    device:set_field(consts.SYNC.CONSECUTIVE_UNOCCUPIED_CODES, 0)
  elseif available then
    device:set_field(consts.SYNC.CONSECUTIVE_UNOCCUPIED_CODES, (device:get_field(consts.SYNC.CONSECUTIVE_UNOCCUPIED_CODES) or 0) + 1)
  end

  if code_index >= tables.get_max_entries(device, "credentials") or
   (device:get_field(consts.SYNC.CONSECUTIVE_UNOCCUPIED_CODES) or 0) > 5 then
    -- stop if we hit the max number of codes supported by the lock, or if we have received 5 consecutive unoccupied codes.
    device:set_field(consts.SYNC.CODE_INDEX, nil, { persist = true })
    device:set_field(consts.SYNC.CONSECUTIVE_UNOCCUPIED_CODES, nil)
    device:set_field(consts.SYNC.CODES_SYNCED, consts.SYNC.CODES_SYNC_VERSION, { persist = true })
    operations.finish(device)
  else
    local next_index = code_index + 1
    device:set_field(consts.SYNC.CODE_INDEX, next_index, { persist = true })
    read_slot(device, next_index)
  end
end

return code_sync
