-- Copyright 2022 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0


local test = require "integration_test"
local capabilities = require "st.capabilities"
local t_utils = require "integration_test.utils"
local json = require "st.json"
local clusters = require "st.matter.clusters"
local version = require "version"
if version.api < 11 then
  clusters.DoorLock = require "DoorLock"
end
local DoorLock = clusters.DoorLock
local im = require "st.matter.interaction_model"
local types = DoorLock.types

local mock_device_record = {
  profile = t_utils.get_profile_definition("base-lock.yml"),
  manufacturer_info = {vendor_id = 0xcccc, product_id = 0x1},
  endpoints = {
    {
      endpoint_id = 2,
      clusters = {
        {cluster_id = clusters.Basic.ID, cluster_type = "SERVER"},
      },
      device_types = {
        device_type_id = 0x0016, device_type_revision = 1, -- RootNode
      }
    },
    {
      endpoint_id = 10,
      clusters = {
        {
          cluster_id = DoorLock.ID,
          cluster_type = "SERVER",
          feature_map = 0x0101, -- PIN & USR
        },
        {cluster_id = clusters.PowerSource.ID, cluster_type = "SERVER", feature_map = 0},
      },
    },
  },
}
local mock_device = test.mock_device.build_test_matter_device(mock_device_record)

local function test_init()
  test.disable_startup_messages()
  test.mock_device.add_test_device(mock_device)
  test.socket.device_lifecycle:__queue_receive({ mock_device.id, "init" })
  local subscribe_request = DoorLock.attributes.LockState:subscribe(mock_device)
  subscribe_request:merge(clusters.PowerSource.attributes.BatPercentRemaining:subscribe(mock_device))
  subscribe_request:merge(DoorLock.events.LockOperation:subscribe(mock_device))
  test.socket["matter"]:__expect_send({mock_device.id, subscribe_request})
  test.socket.device_lifecycle:__queue_receive({ mock_device.id, "doConfigure" })
  mock_device:expect_metadata_update({ profile = "base-lock-nobattery" })
  mock_device:expect_metadata_update({ provisioning_state = "PROVISIONED" })
end

test.set_test_init_function(test_init)

local expect_reload_all_codes_messages = function(dev)
  test.socket.capability:__expect_send(
    mock_device:generate_test_message(
      "main", capabilities.lockCodes.lockCodes(
        json.encode({}), {visibility = {displayed = false}}
      )
    )
  )
  test.timer.__create_and_queue_test_time_advance_timer(5, "oneshot")
  test.mock_time.advance_time(5)
  local credential = types.CredentialStruct({credential_type = types.CredentialTypeEnum.PIN, credential_index = 1})
  test.socket.capability:__expect_send(
    dev:generate_test_message(
      "main", capabilities.lockCodes.scanCodes("Scanning")
    )
  )
  test.socket.matter:__expect_send(
    {dev.id, DoorLock.server.commands.GetCredentialStatus(dev, 10, credential)}
  )
  test.wait_for_events()

  local next_credential_index = 2
  test.socket.matter:__queue_receive(
    {
      dev.id,
      DoorLock.client.commands.GetCredentialStatusResponse:build_test_command_response(
        dev, 10, -- endpoint
        true, --credential exists
        1,  --user_index
        nil, --creator fabric index
        nil, --last modified fabric index
        next_credential_index
      ),
    }
  )
  test.socket.capability:__expect_send(
    dev:generate_test_message(
      "main", capabilities.lockCodes
        .codeChanged("1 set", {data = {codeName = "Code 1"}, state_change = true})
    )
  )
  test.socket.capability:__expect_send(
    dev:generate_test_message(
      "main", capabilities.lockCodes.lockCodes(
        json.encode({["1"] = "Code 1"}), {visibility = {displayed = false}}
      )
    )
  )
  local credential1 = types.CredentialStruct(
                      {
    credential_type = DoorLock.types.CredentialTypeEnum.PIN,
    credential_index = next_credential_index,
  })
  test.socket.matter:__expect_send(
    {dev.id, DoorLock.server.commands.GetCredentialStatus(dev, 10, credential1)}
  )
  test.wait_for_events()

  test.socket.capability:__expect_send(
    dev:generate_test_message(
      "main", capabilities.lockCodes
        .codeChanged("2 set", {data = {codeName = "Code 2"}, state_change = true})
    )
  )
  test.socket.capability:__expect_send(
    dev:generate_test_message(
      "main", capabilities.lockCodes.lockCodes(
        json.encode({["1"] = "Code 1", ["2"] = "Code 2"}), {visibility = {displayed = false}}
      )
    )
  )

  test.socket.matter:__queue_receive(
    {
      dev.id,
      DoorLock.client.commands.GetCredentialStatusResponse:build_test_command_response(
        dev, 10, -- endpoint
        true, --credential exists
        1,    --user_index
        nil,  --creator fabric index
        nil,  --last modified fabric index
        nil   --next credential index
      ),
    }
  )

  test.socket.capability:__expect_send(
    dev:generate_test_message(
      "main", capabilities.lockCodes.scanCodes("Complete", {visibility = {displayed = false}})
    )
  )
  test.socket.capability:__expect_send(
    dev:generate_test_message(
      "main", capabilities.lockCodes.lockCodes(
        json.encode({["1"] = "Code 1", ["2"] = "Code 2"}),
          {visibility = {displayed = false}}
      )
    )
  )
end

local function init_code_slot(slot_number, name, device)
  test.socket.capability:__queue_receive(
    {
      device.id,
      {
        capability = capabilities.lockCodes.ID,
        command = "setCode",
        args = {slot_number, "1234", name},
      },
    }
  )

  local credential = DoorLock.types.CredentialStruct(
    {
      credential_type = DoorLock.types.CredentialTypeEnum.PIN,
      credential_index = slot_number,
    }
  )
  test.socket.matter:__expect_send(
    {
      device.id,
      DoorLock.server.commands.SetCredential(
        mock_device, 10, -- endpoint
        DoorLock.types.DataOperationTypeEnum.ADD, -- operation_type
        credential, -- credential
        "1234", -- credential_data
        nil, -- user_index
        DoorLock.types.UserStatusEnum.OCCUPIED_ENABLED, -- user_status
        DoorLock.types.UserTypeEnum.UNRESTRICTED_USER -- user_type
      ),
    }
  )

  test.wait_for_events()
  test.socket.matter:__queue_receive(
    {
      mock_device.id,
      DoorLock.client.commands.SetCredentialResponse:build_test_command_response(
        mock_device, 10, -- endpoint_id
        DoorLock.types.DlStatus.SUCCESS, -- status
        slot_number, -- user_index
        slot_number + 1 -- next_credential_index
      ),
    }
  )
  test.socket.capability:__expect_send(
    device:generate_test_message(
      "main", capabilities.lockCodes.codeChanged(
        slot_number .. " set", {data = {codeName = name}, state_change = true}
      )
    )
  )
end

test.register_coroutine_test(
  "Added should configure all necessary attributes and begin reading codes", function()
    test.socket.matter:__set_channel_ordering("relaxed")
    test.socket.device_lifecycle:__queue_receive({ mock_device.id, "added" })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.tamperAlert.tamper.clear())
    )
    local req = DoorLock.attributes.MaxPINCodeLength:read(mock_device, 10)
    req:merge(DoorLock.attributes.MinPINCodeLength:read(mock_device, 10))
    req:merge(DoorLock.attributes.NumberOfPINUsersSupported:read(mock_device, 10))
    test.socket.matter:__expect_send({mock_device.id, req})
    expect_reload_all_codes_messages(mock_device)
  end,
  {
     min_api_version = 15
  }
)

test.register_coroutine_test(
  "Credential status response reporting should be handled", function()
    init_code_slot(1, "initialName", mock_device)
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes.lockCodes(
          json.encode({["1"] = "initialName"}), {visibility = {displayed = false}}
        )
      )
    )
  end,
  {
     min_api_version = 15
  }
)

test.register_message_test(
  "Min lock code length report should be handled", {
    {
      channel = "matter",
      direction = "receive",
      message = {
        mock_device.id,
        DoorLock.attributes.MinPINCodeLength:build_test_report_data(mock_device, 10, 4),
      },
    },
    {
      channel = "capability",
      direction = "send",
      message = mock_device:generate_test_message(
        "main",
        capabilities.lockCodes.minCodeLength(4, {visibility = {displayed = false}})
      ),
    },
  },
  {
     min_api_version = 15
  }
)

test.register_message_test(
  "Max lock code length report should be handled", {
    {
      channel = "matter",
      direction = "receive",
      message = {
        mock_device.id,
        DoorLock.attributes.MaxPINCodeLength:build_test_report_data(mock_device, 10, 4),
      },
    },
    {
      channel = "capability",
      direction = "send",
      message = mock_device:generate_test_message(
        "main",
        capabilities.lockCodes.maxCodeLength(4, {visibility = {displayed = false}})
      ),
    },
  },
  {
     min_api_version = 15
  }
)

test.register_message_test(
  "Max user code number report should be handled", {
    {
      channel = "matter",
      direction = "receive",
      message = {
        mock_device.id,
        DoorLock.attributes.NumberOfPINUsersSupported:build_test_report_data(mock_device, 10, 16),
      },
    },
    {
      channel = "capability",
      direction = "send",
      message = mock_device:generate_test_message(
        "main",
        capabilities.lockCodes.maxCodes(16, {visibility = {displayed = false}})
      ),
    },
  },
  {
     min_api_version = 15
  }
)

test.register_message_test(
  "SetCredential failure does not emit events", {
    {
      channel = "matter",
      direction = "receive",
      message = {
        mock_device.id,
        DoorLock.client.commands.SetCredentialResponse:build_test_command_response(
          mock_device, 10, -- endpoint_id
          DoorLock.types.DlStatus.SUCCESS, -- status
          1, -- user_index
          2, -- next_credential_index
          im.InteractionResponse.Status.FAILURE
        ),
      },
    }
  },
  {
     min_api_version = 15
  }
)

test.register_message_test(
  "GetCredentialStatus failure does not emit events", {
    {
      channel = "matter",
      direction = "receive",
      message = {
        mock_device.id,
        DoorLock.client.commands.GetCredentialStatusResponse:build_test_command_response(
          mock_device, 10, -- endpoint_id
          true, -- credential_exists
          1, -- user_index
          nil, -- creator_fabric_index
          nil, -- last_modified_fabric_index
          20, -- next_credential_index
          nil, -- credential_data
          im.InteractionResponse.Status.FAILURE
        ),
      },
    }
  },
  {
     min_api_version = 15
  }
)

test.register_coroutine_test(
  "Reloading all codes of an unconfigured lock should generate correct attribute checks", function()
    test.socket.capability:__queue_receive(
      {
        mock_device.id,
        {capability = capabilities.lockCodes.ID, command = "reloadAllCodes", args = {}},
      }
    )
    expect_reload_all_codes_messages(mock_device)
  end,
  {
     min_api_version = 15
  }
)

test.register_coroutine_test(
  "Requesting a set user code should be handled", function()
    test.socket.capability:__queue_receive(
      {
        mock_device.id,
        {capability = capabilities.lockCodes.ID, command = "requestCode", args = {1}},
      }
    )
    local credential = {credential_type = types.CredentialTypeEnum.PIN, credential_index = 1}
    test.socket.matter:__expect_send(
      {mock_device.id, DoorLock.server.commands.GetCredentialStatus(mock_device, 10, credential)}
    )
    test.wait_for_events()
    test.socket.matter:__queue_receive(
      {
        mock_device.id,
        DoorLock.client.commands.GetCredentialStatusResponse:build_test_command_response(
          mock_device, 10, -- endpoint
          true, -- credential_exists
          1, -- user_index
          nil, -- creator_fabric_index
          nil, -- last_modified_fabric_index
          20 -- next_credential_index
        ),
      }
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes
          .codeChanged("1 set", {data = {codeName = "Code 1"}, state_change = true})
      )
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes.lockCodes(
          json.encode({["1"] = "Code 1"}), {visibility = {displayed = false}}
        )
      )
    )
  end,
  {
     min_api_version = 15
  }
)

test.register_coroutine_test(
  "Requesting an unset user code should be handled", function()
    test.socket.capability:__queue_receive(
      {
        mock_device.id,
        {capability = capabilities.lockCodes.ID, command = "requestCode", args = {1}},
      }
    )
    local credential = {credential_type = types.CredentialTypeEnum.PIN, credential_index = 1}
    test.socket.matter:__expect_send(
      {mock_device.id, DoorLock.server.commands.GetCredentialStatus(mock_device, 10, credential)}
    )
    test.wait_for_events()
    test.socket.matter:__queue_receive(
      {
        mock_device.id,
        DoorLock.client.commands.GetCredentialStatusResponse:build_test_command_response(
          mock_device, 10, -- endpoint
          false, -- credential_exists
          1, -- user_index
          nil, -- creator_fabric_index
          nil, -- last_modified_fabric_index
          20 -- next_credential_index
        ),
      }
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes
          .codeChanged("1 unset", {data = {codeName = "Code 1"}, state_change = true})
      )
    )
  end,
  {
     min_api_version = 15
  }
)

test.register_coroutine_test(
  "ScanCodes discovers an unset code", function()
    --Populate some existing codes
    test.socket.capability:__queue_receive(
      {
        mock_device.id,
        {capability = capabilities.lockCodes.ID, command = "reloadAllCodes", args = {}},
      }
    )
    expect_reload_all_codes_messages(mock_device)
    test.wait_for_events()
    -- Scan codes again, with first code being discovered as unset
    test.socket.capability:__queue_receive(
      {
        mock_device.id,
        {capability = capabilities.lockCodes.ID, command = "reloadAllCodes", args = {}},
      }
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes.lockCodes(
          json.encode({}), {visibility = {displayed = false}}
        )
      )
    )
    test.timer.__create_and_queue_test_time_advance_timer(5, "oneshot")
    test.mock_time.advance_time(5)
    local credential = types.CredentialStruct({credential_type = types.CredentialTypeEnum.PIN, credential_index = 1})
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes.scanCodes("Scanning")
      )
    )
    test.socket.matter:__expect_send(
      {mock_device.id, DoorLock.server.commands.GetCredentialStatus(mock_device, 10, credential)}
    )
    test.wait_for_events()
    test.socket.matter:__queue_receive(
      {
        mock_device.id,
        DoorLock.client.commands.GetCredentialStatusResponse:build_test_command_response(
          mock_device, 10, -- endpoint
          false, --credential exists
          1,  --user_index
          nil, --creator fabric index
          nil, --last modified fabric index
          2    --next credential index
        ),
      }
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes
          .codeChanged("1 unset", {data = {codeName = "Code 1"}, state_change = true})
      )
    )
    credential = types.CredentialStruct({credential_type = types.CredentialTypeEnum.PIN, credential_index = 2})
    test.socket.matter:__expect_send(
      {mock_device.id, DoorLock.server.commands.GetCredentialStatus(mock_device, 10, credential)}
    )
    test.wait_for_events()
    test.socket.matter:__queue_receive(
      {
        mock_device.id,
        DoorLock.client.commands.GetCredentialStatusResponse:build_test_command_response(
          mock_device, 10, -- endpoint
          true, --credential exists
          2,  --user_index
          nil, --creator fabric index
          nil, --last modified fabric index
          nil  --next credential index
        ),
      }
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes
          .codeChanged("2 set", {data = {codeName = "Code 2"}, state_change = true})
      )
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes.lockCodes(
          json.encode({["2"] = "Code 2"}), {visibility = {displayed = false}}
        )
      )
    )
    -- Scan codes completes
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes.scanCodes("Complete", {visibility = {displayed = false}})
      )
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes.lockCodes(
          json.encode({["2"] = "Code 2"}), {visibility = {displayed = false}}
        )
      )
    )
  end,
  {
     min_api_version = 15
  }
)

test.register_coroutine_test(
  "Deleting a user code should be handled", function()
    init_code_slot(1, "initialName", mock_device)
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes.lockCodes(
          json.encode({["1"] = "initialName"}), {visibility = {displayed = false}}
        )
      )
    )
    test.wait_for_events()
    test.socket.capability:__queue_receive(
      {mock_device.id, {capability = capabilities.lockCodes.ID, command = "deleteCode", args = {1}}}
    )
    test.socket.matter:__expect_send({
      mock_device.id,
      DoorLock.server.commands.ClearCredential(
        mock_device,
        10,
        {credential_type = types.CredentialTypeEnum.PIN, credential_index = 1}
      )
    })

    test.wait_for_events()
    test.socket.matter:__queue_receive(
      {
        mock_device.id,
        DoorLock.server.commands.ClearCredential:build_test_command_response(mock_device, 10),
      }
    )

    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes
          .codeChanged("1 deleted", {data = {codeName = "initialName"}, state_change = true})
      )
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main",
          capabilities.lockCodes.lockCodes(json.encode({}), {visibility = {displayed = false}})
      )
    )
  end,
  {
     min_api_version = 15
  }
)

test.register_coroutine_test(
  "Setting a user code should result in the named code changed event firing", function()
    local code_slot = 1
    test.socket.capability:__queue_receive(
      {
        mock_device.id,
        {
          capability = capabilities.lockCodes.ID,
          command = "setCode",
          args = {code_slot, "1234", "test"},
        },
      }
    )
    test.socket.matter:__expect_send(
      {
        mock_device.id,
        DoorLock.server.commands.SetCredential(
          mock_device, 10, -- endpoint
          DoorLock.types.DataOperationTypeEnum.ADD, -- operation_type
          DoorLock.types.CredentialStruct(
            {credential_type = DoorLock.types.CredentialTypeEnum.PIN, credential_index = code_slot}
          ), -- credential
          "1234", -- credential_data
          nil, -- user_index
          DoorLock.types.UserStatusEnum.OCCUPIED_ENABLED, -- user_status
          DoorLock.types.UserTypeEnum.UNRESTRICTED_USER -- user_type
        ),
      }
    )
    test.wait_for_events()

    test.socket.matter:__queue_receive(
      {
        mock_device.id,
        DoorLock.client.commands.SetCredentialResponse:build_test_command_response(
          mock_device, 10, -- endpoint_id
          DoorLock.types.DlStatus.SUCCESS, -- status
          1, -- user_index
          2 -- next_credential_index
        ),
      }
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes
          .codeChanged("1 set", {data = {codeName = "test"}, state_change = true})
      )
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes
          .lockCodes(json.encode({["1"] = "test"}), {visibility = {displayed = false}})
      )
    )
  end,
  {
     min_api_version = 15
  }
)

test.register_coroutine_test(
  "Setting a user code name should be handled", function()
    init_code_slot(1, "initialName", mock_device)
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes.lockCodes(
          json.encode({["1"] = "initialName"}), {visibility = {displayed = false}}
        )
      )
    )
    test.wait_for_events()

    test.socket.capability:__queue_receive(
      {
        mock_device.id,
        {capability = capabilities.lockCodes.ID, command = "nameSlot", args = {1, "foo"}},
      }
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes.codeChanged("1 renamed", {state_change = true})
      )
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes
          .lockCodes(json.encode({["1"] = "foo"}), {visibility = {displayed = false}})
      )
    )
  end,
  {
     min_api_version = 15
  }
)
test.register_coroutine_test(
  "Setting a user code name via setCode should be handled", function()
    init_code_slot(1, "initialName", mock_device)
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes.lockCodes(
          json.encode({["1"] = "initialName"}), {visibility = {displayed = false}}
        )
      )
    )
    test.wait_for_events()

    test.socket.capability:__queue_receive(
      {
        mock_device.id,
        {capability = capabilities.lockCodes.ID, command = "setCode", args = {1, "", "foo"}},
      }
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes.codeChanged("1 renamed", {state_change = true})
      )
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes
          .lockCodes(json.encode({["1"] = "foo"}), {visibility = {displayed = false}})
      )
    )
  end,
  {
     min_api_version = 15
  }
)

test.register_message_test(
  "The lock reporting a single PIN credential has been added should be handled", {
    {
      channel = "matter",
      direction = "receive",
      message = {
        mock_device.id,
        DoorLock.server.events.LockUserChange:build_test_event_report(
          mock_device, 10, -- endpoint
          {
            lock_data_type = types.LockDataTypeEnum.PIN,
            data_operation_type = types.DataOperationTypeEnum.ADD,
            operation_source = types.OperationSourceEnum.KEYPAD,
            user_index = 0x1,
            data_index = 0x1, -- corresponds to credential_index on the user due to a cred being added
          }
        ),
      },
    },
    {
      channel = "capability",
      direction = "send",
      message = mock_device:generate_test_message(
        "main", capabilities.lockCodes
          .codeChanged("1 set", {data = {codeName = "Code 1"}, state_change = true})
      ),
    },
    {
      channel = "capability",
      direction = "send",
      message = mock_device:generate_test_message(
        "main", capabilities.lockCodes.lockCodes(
          json.encode({["1"] = "Code 1"}), {visibility = {displayed = false}}
        )
      ),
    },
  },
  {
     min_api_version = 15
  }
)

test.register_coroutine_test(
  "The lock reporting a code has been deleted should be handled", function()
    init_code_slot(1, "Code 1", mock_device)
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes.lockCodes(
          json.encode({["1"] = "Code 1"}), {visibility = {displayed = false}}
        )
      )
    )
    test.socket.matter:__queue_receive(
      {
        mock_device.id,
        DoorLock.server.events.LockUserChange:build_test_event_report(
          mock_device, 10, -- endpoint
          {
            lock_data_type = types.LockDataTypeEnum.PIN,
            data_operation_type = types.DataOperationTypeEnum.CLEAR,
            operation_source = types.OperationSourceEnum.KEYPAD,
            user_index = 0x1,
            data_index = 0x1, -- corresponds to credential_index
          }
        ),
      }
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes
          .codeChanged("1 deleted", {data = {codeName = "Code 1"}, state_change = true})
      )
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main",
          capabilities.lockCodes.lockCodes(json.encode({}), {visibility = {displayed = false}})
      )
    )
  end,
  {
     min_api_version = 15
  }
)

test.register_coroutine_test(
  "The lock reporting that all users have been deleted should be handled", function()
    init_code_slot(1, "Code 1", mock_device)
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes.lockCodes(
          json.encode({["1"] = "Code 1"}), {visibility = {displayed = false}}
        )
      )
    )
    test.wait_for_events()
    init_code_slot(2, "Code 2", mock_device)
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes.lockCodes(
          json.encode({["1"] = "Code 1", ["2"] = "Code 2"}), {visibility = {displayed = false}}
        )
      )
    )
    test.wait_for_events()
    init_code_slot(3, "Code 3", mock_device)
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes.lockCodes(
          json.encode({["1"] = "Code 1", ["2"] = "Code 2", ["3"] = "Code 3"}),
            {visibility = {displayed = false}}
        )
      )
    )

    test.socket.matter:__queue_receive(
      {
        mock_device.id,
        DoorLock.server.events.LockUserChange:build_test_event_report(
          mock_device, 10, -- endpoint
          {
            lock_data_type = types.LockDataTypeEnum.USER_INDEX,
            data_operation_type = types.DataOperationTypeEnum.CLEAR,
            operation_source = types.OperationSourceEnum.KEYPAD,
            user_index = 0xFFFE,
          }
        ),
      }
    )

    test.socket.capability:__set_channel_ordering("relaxed")
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes
          .codeChanged("1 deleted", {data = {codeName = "Code 1"}, state_change = true})
      )
    )

    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes
          .codeChanged("2 deleted", {data = {codeName = "Code 2"}, state_change = true})
      )
    )

    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes
          .codeChanged("3 deleted", {data = {codeName = "Code 3"}, state_change = true})
      )
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main",
          capabilities.lockCodes.lockCodes(json.encode({}), {visibility = {displayed = false}})
      )
    )
    test.wait_for_events()
  end,
  {
     min_api_version = 15
  }
)

local enabled_optional_component_capability_pairs = {{
  "main",
  {
    capabilities.lockUsers.ID,
    capabilities.lockCredentials.ID,
    capabilities.battery.ID,
  }
}}

test.register_coroutine_test(
  "Lock codes stored during migration",
  function()
    init_code_slot(1, "Code 1", mock_device)
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes.lockCodes(
          json.encode({["1"] = "Code 1"}), {visibility = {displayed = false}}
        )
      )
    )
    test.wait_for_events()
    init_code_slot(2, "Code 2", mock_device)
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes.lockCodes(
          json.encode({["1"] = "Code 1", ["2"] = "Code 2"}), {visibility = {displayed = false}}
        )
      )
    )
    test.wait_for_events()
    init_code_slot(3, "Code 3", mock_device)
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main", capabilities.lockCodes.lockCodes(
          json.encode({["1"] = "Code 1", ["2"] = "Code 2", ["3"] = "Code 3"}),
            {visibility = {displayed = false}}
        )
      )
    )
    test.wait_for_events()
    test.socket.capability:__queue_receive(
      {
        mock_device.id,
        {
          capability = capabilities.lockCodes.ID,
          command = "migrate",
          args = {}
        },
      }
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.lockCodes.migrated(true))
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.lock.supportedLockValues({"locked", "unlocked", "not fully locked"}, {visibility = {displayed = false}}))
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.lock.supportedLockCommands({"lock", "unlock"}, {visibility = {displayed = false}}))
    )
    mock_device:expect_metadata_update({ profile = "lock-modular", optional_component_capabilities = enabled_optional_component_capability_pairs })

  end,
  {
    min_api_version = 15
  }
)
test.run_registered_tests()
