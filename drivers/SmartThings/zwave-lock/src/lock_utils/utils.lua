-- Copyright 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

local capabilities = require "st.capabilities"
local consts = require "lock_utils.constants"
local tables = require "lock_utils.tables"
--- @type st.zwave.CommandClass.UserCode
local UserCode = (require "st.zwave.CommandClass.UserCode")({ version = 1 })

local lock_utils = {}

-- [[ PENDING OPERATION MANAGEMENT ]] --

-- At most one operation is pending at a time. Its state is kept in one record to prevent drift.
function lock_utils.pending_operation(device)
  return device:get_field(consts.DRIVER_STATE.PENDING_OPERATION)
end

-- The command of the pending operation, or nil when idle.
function lock_utils.pending_command(device)
  local pending = lock_utils.pending_operation(device)
  return pending and pending.command
end

-- The arguments of the pending operation, or nil when idle.
function lock_utils.pending_args(device)
  local pending = lock_utils.pending_operation(device)
  return pending and pending.args
end

-- Keep the device busy while a follow-up (such as a read-back) is outstanding.
local function extend_operation(device)
  local pending = lock_utils.pending_operation(device)
  if pending == nil then return end
  device:set_field(consts.DRIVER_STATE.PENDING_OPERATION, {
    command = pending.command,
    args = pending.args,
    busy_since = os.time(),
    token = pending.token,
    probe_index = pending.probe_index,
  })
end

-- Report failure for the pending operation and finish it. A sync has no command result, so only it is finished.
function lock_utils.fail_operation(device)
  local command = lock_utils.pending_command(device)
  if command == nil then return end
  if command ~= consts.SYNC.CODES_FROM_LOCK then
    if command == consts.LOCK_USERS.DELETE or command == consts.LOCK_USERS.DELETE_ALL then
      -- a deleteUser or deleteAllUsers also removes users, so both results report the failure
      lock_utils.emit_command_result(device, capabilities.lockUsers, command, consts.COMMAND_RESULT.FAILURE)
    end
    local credential_command = command
    if command == consts.LOCK_USERS.DELETE then
      credential_command = consts.LOCK_CREDENTIALS.DELETE
    elseif command == consts.LOCK_USERS.DELETE_ALL then
      credential_command = consts.LOCK_CREDENTIALS.DELETE_ALL
    end
    lock_utils.emit_command_result(device, capabilities.lockCredentials, credential_command, consts.COMMAND_RESULT.FAILURE)
  end
  lock_utils.finish_operation(device)
end


-- Send a probe if the pending operation has not been confirmed as completed.
local function schedule_probe(device, token, probe_index, attempt)
  local delay = attempt == 1 and consts.BUSY_TIMEOUT or consts.PROBE_TIMEOUT
  device.thread:call_with_delay(delay, function()
    local pending = lock_utils.pending_operation(device)
    if pending == nil or pending.token ~= token then return end
    if attempt > consts.PROBE_ATTEMPTS then
      device.log.warn_with({ hub_logs = true }, string.format(
        "no answer to the probe for %s of slot %s, clearing it", lock_utils.pending_command(device), probe_index))
      lock_utils.finish_operation(device)
      return
    end
    extend_operation(device)
    device:send(UserCode:Get({ user_identifier = probe_index }))
    schedule_probe(device, token, probe_index, attempt + 1)
  end)
end

-- The token identifies one operation, so timers started for an earlier operation never act on a later one.
local next_token = 0

-- Start an operation and return its token. Call before sending the command to the lock.
--- @param command string the command attempted
--- @param probe_index integer the slot to read if the lock does not confirm the operation on its own.
function lock_utils.begin_operation(device, command, args, probe_index)
  next_token = next_token + 1
  local token = next_token
  device:set_field(consts.DRIVER_STATE.PENDING_OPERATION, {
    command = command,
    args = args or {},
    busy_since = os.time(),
    token = token,
    probe_index = probe_index,
  })
  if probe_index ~= nil then
    schedule_probe(device, token, probe_index, 1)
  end
end

-- Finish the pending operation. Every path that ends an operation goes through here.
function lock_utils.finish_operation(device)
  device:set_field(consts.DRIVER_STATE.PENDING_OPERATION, nil)
end

-- Check if an operation is pending, or was started less than BUSY_TIMEOUT seconds ago.
-- A stale operation is cleared without a result.
function lock_utils.is_device_busy(device)
  local pending = lock_utils.pending_operation(device)
  if pending == nil then return false end
  if os.time() - pending.busy_since > consts.BUSY_TIMEOUT then
    device.log.warn_with({ hub_logs = true }, string.format("operation %s is stale, clearing it", pending.command))
    lock_utils.finish_operation(device)
    return false
  end
  return true
end

-- Whether a Get report (returned after a post-command probe) of this slot contradicts the pending operation.
function lock_utils.probe_contradicts_pending_operation(device, credential_index, occupied)
  local pending = lock_utils.pending_operation(device)
  if pending == nil or pending.probe_index ~= credential_index then return false end
  local command = pending.command
  if occupied then
    return command == consts.LOCK_CREDENTIALS.DELETE or command == consts.LOCK_USERS.DELETE or
    command == consts.LOCK_CREDENTIALS.DELETE_ALL or command == consts.LOCK_USERS.DELETE_ALL
  end
  return command == consts.LOCK_CREDENTIALS.ADD or command == consts.LOCK_CREDENTIALS.UPDATE
end

-- [[ DELETE ALL CONFIRMATION ]] --

-- The slot a delete-all reads back to see whether the wildcard clear took effect: the first credential the driver
-- records, other than the programming code (which the lock keeps). Nil if there is none.
function lock_utils.delete_all_probe_index(device)
  for _, entry in ipairs(tables.get_state(device, "credentials") or {}) do
    if not lock_utils.is_programming_user(device, entry.userIndex) then
      return entry.credentialIndex
    end
  end
end

-- Finish a delete-all with success. The programming code is outside the lock's user code slots, so it is kept.
-- credentials_already_cleared is true when there is nothing to clear, so the credentials table is not cleared
-- (and its event not emitted) for no change.
function lock_utils.complete_delete_all(device, credentials_already_cleared)
  local command = lock_utils.pending_command(device)
  if command == consts.LOCK_USERS.DELETE_ALL then
    lock_utils.delete_all_non_programming_entries(device, "users")
    lock_utils.emit_command_result(device, capabilities.lockUsers, consts.LOCK_USERS.DELETE_ALL, consts.COMMAND_RESULT.SUCCESS)
  end
  if not credentials_already_cleared then
    lock_utils.delete_all_non_programming_entries(device, "credentials")
  end
  lock_utils.emit_command_result(device, capabilities.lockCredentials, consts.LOCK_CREDENTIALS.DELETE_ALL, consts.COMMAND_RESULT.SUCCESS)
  lock_utils.finish_operation(device)
end

-- [[ SYNC STATE MANAGEMENT ]] --

function lock_utils.sync_device_state(device)
  -- skip if unsupported, already synced, or busy (including a sync already in progress).
  if not (device:supports_capability(capabilities.lockCredentials) and
    device:get_field(consts.SYNC.CODES_SYNCED) ~= consts.SYNC.CODES_SYNC_VERSION and
    not lock_utils.is_device_busy(device)) then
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
  local code_index = device:get_field(consts.SYNC.CODE_INDEX)
  lock_utils.begin_operation(device, consts.SYNC.CODES_FROM_LOCK, nil, code_index)
  device:send(UserCode:Get({user_identifier = code_index}))
end

-- Emit the spec default PIN length range (4-10) if no min/max has been reported yet.
-- Migrated devices copy theirs from lockCodes, so those are left alone to avoid
-- clobbering/misinterpreting them. Schlage locks report their own length later via a
-- configuration parameter, which overrides these defaults.
function lock_utils.ensure_pin_length_bounds(device)
  if not device:supports_capability(capabilities.lockCredentials) then
    return
  end
  if device:get_latest_state("main", capabilities.lockCredentials.ID, capabilities.lockCredentials.minPinCodeLen.NAME) == nil then
    device:emit_event(capabilities.lockCredentials.minPinCodeLen(consts.DEFAULT_MIN_PIN_LENGTH,
      { visibility = { displayed = false } }))
  end
  if device:get_latest_state("main", capabilities.lockCredentials.ID, capabilities.lockCredentials.maxPinCodeLen.NAME) == nil then
    device:emit_event(capabilities.lockCredentials.maxPinCodeLen(consts.DEFAULT_MAX_PIN_LENGTH,
      { visibility = { displayed = false } }))
  end
end

-- Advance the sync-codes-from-lock flow after a report for the current code index (consts.SYNC.CODE_INDEX).
-- `occupied` is true when the lock reported an occupied slot at that index; `available` is true only when
-- it explicitly reported the slot as available. Any other status (reserved, disabled, unknown) neither
-- resets nor advances the consecutive-unoccupied counter, so it can't end the sync early.
function lock_utils.continue_code_sync(device, occupied, available)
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
    lock_utils.finish_operation(device)
  else
    local next_index = code_index + 1
    device:set_field(consts.SYNC.CODE_INDEX, next_index, { persist = true })
    lock_utils.begin_operation(device, consts.SYNC.CODES_FROM_LOCK, nil, next_index)
    device:send(UserCode:Get({user_identifier = next_index}))
  end
end


-- [[ PROGRAMMING CODE MANAGEMENT ]] --

-- Whether the user at user_index is a programming user.
function lock_utils.is_programming_user(device, user_index)
  local user = tables.find_entry(device, "users", user_index)
  return user ~= nil and user.userType == consts.PROGRAMMING_USER.USER_TYPE
end

-- Clear every entry of the "users" or "credentials" table except the programming code credential and its user.
function lock_utils.delete_all_non_programming_entries(device, table_name)
  tables.delete_all_entries(device, table_name, function(entry)
    return lock_utils.is_programming_user(device, entry.userIndex)
  end)
end


-- [[ COMMAND RESULT STATE MANAGEMENT ]] --

function lock_utils.emit_command_result(device, capability, command_name, status_code, additional_info)
  local info = additional_info or {}
  info.commandName = command_name
  info.statusCode = status_code
  if capability then
    device:emit_event(capability.commandResult(info, {state_change = true, visibility = {displayed = false}}))
  end
end


-- [[ HELPERS ]] --

-- True if a User Code Report shows a code in the slot. A lock that does not report the status of a slot
-- still holds a code if it reports one.
function lock_utils.is_code_occupied(cmd)
  return cmd.args.user_id_status == UserCode.user_id_status.ENABLED_GRANT_ACCESS or
    (cmd.args.user_id_status == UserCode.user_id_status.STATUS_NOT_AVAILABLE and cmd.args.user_code ~= nil)
end

function lock_utils.get_code_id_from_notification_event(event_params, v1_alarm_level)
  local code_id = v1_alarm_level
  if event_params ~= nil and event_params ~= "" then
    event_params = {event_params:byte(1,-1)}
    code_id = (#event_params == 1) and event_params[1] or event_params[3]
  end
  return tostring(code_id)
end


-- [[ CREDENTIAL TABLE MANAGEMENT ]] --

-- Add a credential and, optionally, a new user for it. `args.userIndex` is the credential's user.
-- When `add_user` is true the user is created too, so a user never exists without a credential; when false
-- the credential is attached to the already-existing user `args.userIndex`.
-- The credential is added first; the user is only added if that succeeded, so a failed or
-- colliding credential add leaves no user behind. Returns the result status of the credential add.
function lock_utils.add_credential_and_user(device, args, add_user)
  local name = "Guest " .. args.userIndex
  local credential_status = tables.add_entry(device, "credentials", {
    userIndex       = args.userIndex,
    credentialIndex = args.credentialIndex,
    credentialType  = args.credentialType or consts.CRED_TYPE_PIN,
    credentialName  = args.credentialName or name,
  })
  if add_user and credential_status == consts.COMMAND_RESULT.SUCCESS then
    tables.add_entry(device, "users", {
      userIndex = args.userIndex,
      userName  = args.credentialName or name,
      userType  = "guest",
    })
  end
  return credential_status
end

-- Apply the arguments of an updateCredential command to the credentials table.
-- Returns the command result status and the credential's userIndex.
function lock_utils.update_commanded_credential(device, credential_args)
  local existing = tables.find_entry(device, "credentials", credential_args.credentialIndex)
  if not existing then return consts.COMMAND_RESULT.FAILURE end
  local name = credential_args.credentialName
  if name ~= nil and name ~= existing.credentialName then
    local status = tables.update_entry(device, "credentials", credential_args.credentialIndex, { credentialName = name })
    if status ~= consts.COMMAND_RESULT.SUCCESS then return status end
  end
  return consts.COMMAND_RESULT.SUCCESS, existing.userIndex
end

-- Per command: update the tables after the lock confirmed a set-credential command we sent.
-- Returns the command result status, or nil for any other command, plus the affected userIndex.
-- For addCredential, a userIndex of 0 creates a new user (its index is chosen here); otherwise the credential
-- is attached to the existing user with that index.
function lock_utils.apply_commanded_credential(device, command_in_progress, credential_args)
  if command_in_progress == consts.LOCK_CREDENTIALS.ADD then
    local user_index = credential_args.userIndex
    if user_index == 0 then user_index = tables.next_index(device, "users") end
    -- also covers a requested user that was deleted while the lock was confirming the code
    local user_not_found = not tables.find_entry(device, "users", user_index)
    local status = lock_utils.add_credential_and_user(device, {
      userIndex       = user_index,
      credentialIndex = credential_args.credentialIndex,
      credentialType  = credential_args.credentialType,
      credentialName  = credential_args.credentialName,
    }, user_not_found)
    return status, status == consts.COMMAND_RESULT.SUCCESS and user_index or nil
  elseif command_in_progress == consts.LOCK_CREDENTIALS.UPDATE then
    return lock_utils.update_commanded_credential(device, credential_args)
  end
end

-- Per report: ensure a user and PIN credential exist for a code the lock reports at `credential_index`
-- without any command from us (sync, or a user code event). If a credential already exists there it
-- is left in place.
function lock_utils.add_reported_credential(device, credential_index)
  -- Index 0 means "all users" in Z-Wave, so a report for it is not a credential.
  if credential_index < tables.get_minimum(device, "credentials") then return end
  if tables.find_entry(device, "credentials", credential_index) then return end
  return lock_utils.add_credential_and_user(device, {
    userIndex       = tables.next_index(device, "users"),
    credentialIndex = credential_index,
  }, true)
end

function lock_utils.set_credential_report_helper(device, credential_index)
  -- cached values from capability command
  local pending = lock_utils.pending_operation(device) or {}
  local command_in_progress = pending.command
  local credential_args = pending.args or {}

  local result_status, user_index = lock_utils.apply_commanded_credential(device, command_in_progress, credential_args)
  if result_status then
    local additional_info = result_status == consts.COMMAND_RESULT.SUCCESS and {
      userIndex       = user_index,
      credentialIndex = credential_args.credentialIndex,
    } or nil
    lock_utils.emit_command_result(device, capabilities.lockCredentials, command_in_progress, result_status, additional_info)
    lock_utils.finish_operation(device)
  else
    -- no add/update command in progress, therefore the credential was added out-of-band
    lock_utils.add_reported_credential(device, credential_index)
  end
end

function lock_utils.delete_credential_report_helper(device, credential_index)
  -- cached values from capability command
  local pending = lock_utils.pending_operation(device) or {}
  local command_in_progress = pending.command
  local credential_args_in_use = pending.args or {}

  local user_status, credential_status
  if command_in_progress == consts.LOCK_USERS.DELETE then
    user_status = tables.delete_entry(device, "users", credential_args_in_use.userIndex)
    credential_status = tables.delete_entry(device, "credentials", credential_args_in_use.credentialIndex)
  elseif command_in_progress == consts.LOCK_CREDENTIALS.DELETE then
    credential_status = tables.delete_entry(device, "credentials", credential_args_in_use.credentialIndex)
  elseif command_in_progress == consts.LOCK_CREDENTIALS.DELETE_ALL or command_in_progress == consts.LOCK_USERS.DELETE_ALL then
    -- the sentinel read-back shows the wildcard clear took effect, so every credential is taken to be cleared
    if credential_index == pending.probe_index then
      lock_utils.complete_delete_all(device)
    end
  else
    -- out-of-band deletion, find the credential index and associated user to delete
    local credential = tables.find_entry(device, "credentials", credential_index)
    if credential then
      credential_status = tables.delete_entry(device, "credentials", credential_index)
      local associated_user = tables.find_entry_by(device, "users", "userIndex", credential.userIndex)
      if associated_user then
        tables.delete_entry(device, "users", credential.userIndex)
      end
    end
  end

  -- emit command results
  if command_in_progress == consts.LOCK_USERS.DELETE and user_status and credential_status then
    -- the deleteUser command injects a deleteCredential command, so both command results should be emitted in this case.
    local user_info = user_status == consts.COMMAND_RESULT.SUCCESS and { userIndex = credential_args_in_use.userIndex } or nil
    local cred_info = credential_status == consts.COMMAND_RESULT.SUCCESS and { credentialIndex = credential_args_in_use.credentialIndex, userIndex = credential_args_in_use.userIndex } or nil
    lock_utils.emit_command_result(device, capabilities.lockUsers, consts.LOCK_USERS.DELETE, user_status, user_info)
    lock_utils.emit_command_result(device, capabilities.lockCredentials, consts.LOCK_CREDENTIALS.DELETE, credential_status, cred_info)
    lock_utils.finish_operation(device)
  elseif command_in_progress == consts.LOCK_CREDENTIALS.DELETE and credential_status then
    local cred_info = credential_status == consts.COMMAND_RESULT.SUCCESS and { credentialIndex = credential_args_in_use.credentialIndex, userIndex = credential_args_in_use.userIndex } or nil
    lock_utils.emit_command_result(device, capabilities.lockCredentials, consts.LOCK_CREDENTIALS.DELETE, credential_status, cred_info)
    lock_utils.finish_operation(device)
  end
end


return lock_utils
