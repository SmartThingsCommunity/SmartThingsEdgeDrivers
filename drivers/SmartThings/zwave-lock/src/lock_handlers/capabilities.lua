-- Copyright 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

local capabilities = require "st.capabilities"
local code_sync    = require "lock_utils.code_sync"
local lock_utils   = require "lock_utils.utils"
local operations   = require "lock_utils.operations"
local tables       = require "lock_utils.tables"
local consts       = require "lock_utils.constants"

--- @type st.zwave.CommandClass.DoorLock
local DoorLock     = (require "st.zwave.CommandClass.DoorLock")({ version = 1 })
--- @type st.zwave.CommandClass.Battery
local Battery      = (require "st.zwave.CommandClass.Battery")({ version = 1 })
--- @type st.zwave.CommandClass.UserCode
local UserCode     = (require "st.zwave.CommandClass.UserCode")({ version = 1 })


local CapabilityHandlers = {}


-- [[ COMMANDS TO THE LOCK ]] --

local function set_slot(device, credential_index, code)
  device:send(UserCode:Set({
    user_identifier = credential_index,
    user_code = code,
    user_id_status = UserCode.user_id_status.ENABLED_GRANT_ACCESS
  }))
end

local function clear_slot(device, credential_index)
  device:send(UserCode:Set({
    user_identifier = credential_index,
    user_id_status = UserCode.user_id_status.AVAILABLE
  }))
end

-- Start a clear of every user code slot for `command` (deleteAllUsers or deleteAllCredentials).
local function clear_all_slots(device, command)
  -- one recorded credential is read back to see whether the clear took effect
  local sentinel = lock_utils.first_clearable_credential_index(device)
  operations.start(device, command, {}, sentinel)
  -- User Identifier 0 with status AVAILABLE tells the lock to clear every user code slot.
  clear_slot(device, 0)
  if sentinel == nil then
    -- with no credential to read back there is nothing the lock could contradict, so the clear is taken as done
    operations.resolve_all_cleared(device)
  end
end


-- [[ LOCK USERS CAPABILITY COMMANDS ]] --

function CapabilityHandlers.add_user(driver, device, command)
  if operations.is_busy(device) then
    lock_utils.emit_command_result(device, capabilities.lockUsers, consts.LOCK_USERS.ADD, consts.COMMAND_RESULT.BUSY)
    return
  end

  -- programming users cannot be created through the capability
  if command.args.userType == consts.PROGRAMMING_USER.USER_TYPE then
    lock_utils.emit_command_result(device, capabilities.lockUsers, consts.LOCK_USERS.ADD, consts.COMMAND_RESULT.INVALID_COMMAND)
    return
  end

  -- Find the smallest positive userIndex not already in the table
  local next_available_index = tables.next_index(device, "users")
  local status = tables.add_entry(device, "users", {
    userIndex = next_available_index,
    userName  = command.args.userName,
    userType  = command.args.userType,
  })
  local additional_info = status == consts.COMMAND_RESULT.SUCCESS and { userIndex = next_available_index }
  lock_utils.emit_command_result(device, capabilities.lockUsers, consts.LOCK_USERS.ADD, status, additional_info)
end

function CapabilityHandlers.update_user(driver, device, command)
  if operations.is_busy(device) then
    lock_utils.emit_command_result(device, capabilities.lockUsers, consts.LOCK_USERS.UPDATE, consts.COMMAND_RESULT.BUSY)
    return
  end

  -- a user cannot be made a programming user, and a programming user cannot be changed to another type
  local found_user = tables.find_entry(device, "users", command.args.userIndex)
  local is_programming_user = found_user ~= nil and found_user.userType == consts.PROGRAMMING_USER.USER_TYPE
  if (command.args.userType == consts.PROGRAMMING_USER.USER_TYPE) ~= is_programming_user then
    lock_utils.emit_command_result(device, capabilities.lockUsers, consts.LOCK_USERS.UPDATE, consts.COMMAND_RESULT.INVALID_COMMAND)
    return
  end

  -- a user that does not exist is not created here, so this fails for it
  local result_status = tables.update_entry(device, "users",
    command.args.userIndex,
    { userName = command.args.userName, userType = command.args.userType }
  )

  local additional_info = result_status == consts.COMMAND_RESULT.SUCCESS and { userIndex = command.args.userIndex }
  lock_utils.emit_command_result(device, capabilities.lockUsers, consts.LOCK_USERS.UPDATE, result_status, additional_info)
end

function CapabilityHandlers.delete_user(driver, device, command)
  if operations.is_busy(device) then
    lock_utils.emit_command_result(device, capabilities.lockUsers, consts.LOCK_USERS.DELETE, consts.COMMAND_RESULT.BUSY)
    return
  end

  local user_index = command.args.userIndex
  -- each user has at most one credential
  local credential = tables.find_entry_by(device, "credentials", "userIndex", user_index)
  if credential == nil then
    -- No associated credential: delete the user entry directly and report the result
    local status = tables.delete_entry(device, "users", user_index)
    local additional_info = status == consts.COMMAND_RESULT.SUCCESS and { userIndex = user_index }
    lock_utils.emit_command_result(device, capabilities.lockUsers, consts.LOCK_USERS.DELETE, status, additional_info)
    return
  end

  if lock_utils.is_programming_user(device, user_index) then
    device.log.warn("ignoring deleteUser for the programming user, its code cannot be deleted")
    lock_utils.emit_command_result(device, capabilities.lockUsers, consts.LOCK_USERS.DELETE, consts.COMMAND_RESULT.FAILURE)
    lock_utils.emit_command_result(device, capabilities.lockCredentials, consts.LOCK_CREDENTIALS.DELETE, consts.COMMAND_RESULT.FAILURE)
    return
  end

  -- The operation emits the deleteCredential result as well as the deleteUser one.
  operations.start(device, consts.LOCK_USERS.DELETE, {
    userIndex       = user_index,
    credentialIndex = credential.credentialIndex,
    credentialType  = consts.CRED_TYPE_PIN,
  }, credential.credentialIndex)
  clear_slot(device, credential.credentialIndex)
end

function CapabilityHandlers.delete_all_users(driver, device, command)
  if operations.is_busy(device) then
    lock_utils.emit_command_result(device, capabilities.lockUsers, consts.LOCK_USERS.DELETE_ALL, consts.COMMAND_RESULT.BUSY)
    return
  end
  -- The operation emits the deleteAllCredentials result as well as the deleteAllUsers one.
  clear_all_slots(device, consts.LOCK_USERS.DELETE_ALL)
end


-- [[ LOCK CREDENTIALS CAPABILITY COMMANDS ]] --

function CapabilityHandlers.add_credential(driver, device, command)
  if operations.is_busy(device) then
    lock_utils.emit_command_result(device, capabilities.lockCredentials, consts.LOCK_CREDENTIALS.ADD, consts.COMMAND_RESULT.BUSY)
    return
  end

  -- userIndex 0 means "create a new user for this credential" (its index is chosen when the lock confirms the
  -- code). Any other userIndex must name an existing user that does not already have a credential (for now,
  -- each user may have at most one credential).
  -- A programming user cannot be created or given a credential through the capability.
  local user_index = command.args.userIndex
  if command.args.userType == consts.PROGRAMMING_USER.USER_TYPE
      or user_index ~= 0 and (not tables.find_entry(device, "users", user_index)
      or lock_utils.is_programming_user(device, user_index)
      or tables.find_entry_by(device, "credentials", "userIndex", user_index)) then
    lock_utils.emit_command_result(device, capabilities.lockCredentials, consts.LOCK_CREDENTIALS.ADD, consts.COMMAND_RESULT.INVALID_COMMAND)
    return
  end

  local credentials_full = tables.is_full(device, "credentials")
  -- if we are being asked to create a new user (index 0), this also needs a free user index.
  local users_full = (user_index == 0) and tables.is_full(device, "users")
  if credentials_full or users_full then
    lock_utils.emit_command_result(device, capabilities.lockCredentials, consts.LOCK_CREDENTIALS.ADD, consts.COMMAND_RESULT.RESOURCE_EXHAUSTED)
    return
  end

  -- the credential always takes the next available slot.
  local cred_index = tables.next_index(device, "credentials")

  -- Start the operation and attempt to set the PIN on-device.
  operations.start(device, consts.LOCK_CREDENTIALS.ADD, {
    userIndex       = user_index,
    credentialIndex = cred_index,
    credentialType  = command.args.credentialType,
    credentialName  = command.args.credentialName,
  }, cred_index)
  set_slot(device, cred_index, command.args.credentialData)
end

function CapabilityHandlers.update_credential(driver, device, command)
  -- Index 0 is the Z-Wave "all users" wildcard and is never a valid credential to update.
  if command.args.credentialIndex == 0 then
    lock_utils.emit_command_result(device, capabilities.lockCredentials, consts.LOCK_CREDENTIALS.UPDATE, consts.COMMAND_RESULT.INVALID_COMMAND)
    return
  end

  if operations.is_busy(device) then
    lock_utils.emit_command_result(device, capabilities.lockCredentials, consts.LOCK_CREDENTIALS.UPDATE, consts.COMMAND_RESULT.BUSY)
    return
  end

  local existing = tables.find_entry(device, "credentials", command.args.credentialIndex)
  if not existing then
    lock_utils.emit_command_result(device, capabilities.lockCredentials, consts.LOCK_CREDENTIALS.UPDATE, consts.COMMAND_RESULT.FAILURE)
    return
  end

  -- a credential cannot be moved to another user: the given userIndex must already own this credential
  if existing.userIndex ~= command.args.userIndex then
    lock_utils.emit_command_result(device, capabilities.lockCredentials, consts.LOCK_CREDENTIALS.UPDATE, consts.COMMAND_RESULT.INVALID_COMMAND)
    return
  end

  operations.start(device, consts.LOCK_CREDENTIALS.UPDATE, {
    userIndex       = command.args.userIndex,
    credentialIndex = command.args.credentialIndex,
    credentialType  = command.args.credentialType,
    credentialName  = command.args.credentialName,
  }, command.args.credentialIndex)
  set_slot(device, command.args.credentialIndex, command.args.credentialData)
end

function CapabilityHandlers.delete_credential(driver, device, command)
  local credential_index = command.args.credentialIndex
  -- Index 0 is the Z-Wave "all users" wildcard; clearing everything must go through deleteAllCredentials.
  if credential_index == 0 then
    lock_utils.emit_command_result(device, capabilities.lockCredentials, consts.LOCK_CREDENTIALS.DELETE, consts.COMMAND_RESULT.INVALID_COMMAND)
    return
  end

  if operations.is_busy(device) then
    lock_utils.emit_command_result(device, capabilities.lockCredentials, consts.LOCK_CREDENTIALS.DELETE, consts.COMMAND_RESULT.BUSY)
    return
  end

  -- look up the credential to obtain its associated userIndex
  local found_cred = tables.find_entry(device, "credentials", credential_index)
  if not found_cred then
    lock_utils.emit_command_result(device, capabilities.lockCredentials, consts.LOCK_CREDENTIALS.DELETE, consts.COMMAND_RESULT.FAILURE)
    return
  end
  if lock_utils.is_programming_user(device, found_cred.userIndex) then
    -- the programming code cannot be deleted, so nothing is sent to the lock
    device.log.warn("ignoring deleteCredential for a programming code, it cannot be deleted")
    lock_utils.emit_command_result(device, capabilities.lockCredentials, consts.LOCK_CREDENTIALS.DELETE, consts.COMMAND_RESULT.FAILURE)
    return
  end

  operations.start(device, consts.LOCK_CREDENTIALS.DELETE, {
    credentialIndex = credential_index,
    credentialType  = command.args.credentialType,
    userIndex       = found_cred.userIndex,
  }, credential_index)
  clear_slot(device, credential_index)
end

function CapabilityHandlers.delete_all_credentials(driver, device, command)
  if operations.is_busy(device) then
    lock_utils.emit_command_result(device, capabilities.lockCredentials, consts.LOCK_CREDENTIALS.DELETE_ALL, consts.COMMAND_RESULT.BUSY)
    return
  end
  clear_all_slots(device, consts.LOCK_CREDENTIALS.DELETE_ALL)
end


-- [[ REFRESH CAPABILITY COMMANDS ]] --

function CapabilityHandlers.refresh(driver, device, cmd)
  device:send(DoorLock:OperationGet({}))

  if device:supports_capability(capabilities.battery) then
    device:send(Battery:Get({}))
  end

  if device:supports_capability(capabilities.lockCredentials) then
    -- If we are missing the cached values for these attributes, read them so we can properly manage them locally
    if (device:get_latest_state("main", capabilities.lockCredentials.ID, capabilities.lockCredentials.pinUsersSupported.NAME) == nil) or
       (device:get_latest_state("main", capabilities.lockUsers.ID, capabilities.lockUsers.totalUsersSupported.NAME) == nil) then
      device:send(UserCode:UsersNumberGet({}))
    end

    -- Allow callers to try to sync device state- fails silently if the device is busy or already synced.
    device.thread:call_with_delay(15, function() code_sync.sync_device_state(device) end)
  end
end

return CapabilityHandlers
