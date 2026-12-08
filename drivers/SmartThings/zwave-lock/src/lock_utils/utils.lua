-- Copyright 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

local capabilities = require "st.capabilities"
local consts = require "lock_utils.constants"
local tables = require "lock_utils.tables"
--- @type st.zwave.CommandClass.UserCode
local UserCode = (require "st.zwave.CommandClass.UserCode")({ version = 1 })

local lock_utils = {}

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

-- The first recorded credential that a clear of every user code slot removes: any but the programming code, which
-- the lock keeps. Nil if there is none.
function lock_utils.first_clearable_credential_index(device)
  for _, entry in ipairs(tables.get_state(device, "credentials") or {}) do
    if not lock_utils.is_programming_user(device, entry.userIndex) then
      return entry.credentialIndex
    end
  end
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

-- Apply the arguments of an addCredential command the lock confirmed to the tables.
-- Returns the command result status and, on success, the credential's userIndex.
-- A userIndex of 0 creates a new user (its index is chosen here); otherwise the credential is attached to the
-- existing user with that index.
function lock_utils.add_commanded_credential(device, credential_args)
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
end

-- Apply the arguments of an updateCredential command the lock confirmed to the credentials table.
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

-- Per report: ensure a user and PIN credential exist for a code the lock reports at `credential_index`
-- without any command from us (sync, or a user code event). If a credential already exists there it
-- is left in place.
function lock_utils.add_reported_credential(device, credential_index)
  -- A report that names no slot cannot be recorded. Index 0 means "all users" in Z-Wave, so it is not a credential.
  if credential_index == nil or credential_index < tables.get_minimum(device, "credentials") then return end
  if tables.find_entry(device, "credentials", credential_index) then return end
  return lock_utils.add_credential_and_user(device, {
    userIndex       = tables.next_index(device, "users"),
    credentialIndex = credential_index,
  }, true)
end

-- Per report: remove the credential the lock reports gone from `credential_index` without any command from us,
-- and the user that owned it.
function lock_utils.forget_reported_credential(device, credential_index)
  local credential = tables.find_entry(device, "credentials", credential_index)
  if credential == nil then return end
  tables.delete_entry(device, "credentials", credential_index)
  if tables.find_entry(device, "users", credential.userIndex) then
    tables.delete_entry(device, "users", credential.userIndex)
  end
end

return lock_utils
