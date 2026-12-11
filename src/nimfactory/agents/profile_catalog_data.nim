## Production catalogue data. Embedded in the binary; no mutable file or SDK discovery.
## Historical F0 fixtures independently protect the exact v1 profile definitions.
const BuiltinAgentCatalogJsonV1* = """
{
  "schema": "nimfactory.agent-catalog/1.0",
  "version": "1.3.0",
  "entries": [
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "direct",
        "version": "1.0.0",
        "execution_mode": "direct",
        "lifecycle": "fresh",
        "result_schema": "nimfactory.agent-result/0.1",
        "required_capabilities": [
          {
            "id": "model.text",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "memory.project.read",
            "version": "1",
            "required": false
          },
          {
            "id": "skill.select",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [
          "ceRead"
        ],
        "limits": {
          "max_inferences": 1,
          "max_tool_calls": 0,
          "max_input_tokens": 8192,
          "max_output_tokens": 4096,
          "max_child_depth": 0,
          "max_children": 0,
          "max_messages": 0,
          "max_reflection_rounds": 0,
          "max_transitions": 0,
          "timeout_ms": 120000
        }
      },
      "state": "route_candidate",
      "route": "direct",
      "blockers": [
        "contract_route_not_enforced",
        "limits_not_qualified",
        "provider_not_qualified"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "planner",
        "version": "1.0.0",
        "execution_mode": "direct",
        "lifecycle": "fresh",
        "result_schema": "nimfactory.plan/target-v1",
        "required_capabilities": [
          {
            "id": "model.structured",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "memory.project.read",
            "version": "1",
            "required": false
          },
          {
            "id": "skill.select",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [
          "ceRead"
        ],
        "limits": {
          "max_inferences": 1,
          "max_tool_calls": 0,
          "max_input_tokens": 8192,
          "max_output_tokens": 4096,
          "max_child_depth": 0,
          "max_children": 0,
          "max_messages": 0,
          "max_reflection_rounds": 0,
          "max_transitions": 0,
          "timeout_ms": 120000
        }
      },
      "state": "route_candidate",
      "route": "planner",
      "blockers": [
        "contract_route_not_enforced",
        "result_schema_target_unbound",
        "limits_not_qualified",
        "provider_not_qualified"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "reviser",
        "version": "1.0.0",
        "execution_mode": "direct",
        "lifecycle": "fresh",
        "result_schema": "nimfactory.plan/target-v1",
        "required_capabilities": [
          {
            "id": "model.structured",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "memory.project.read",
            "version": "1",
            "required": false
          },
          {
            "id": "skill.select",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [
          "ceRead"
        ],
        "limits": {
          "max_inferences": 1,
          "max_tool_calls": 0,
          "max_input_tokens": 8192,
          "max_output_tokens": 4096,
          "max_child_depth": 0,
          "max_children": 0,
          "max_messages": 0,
          "max_reflection_rounds": 0,
          "max_transitions": 0,
          "timeout_ms": 120000
        }
      },
      "state": "route_candidate",
      "route": "reviser",
      "blockers": [
        "contract_route_not_enforced",
        "result_schema_target_unbound",
        "limits_not_qualified",
        "provider_not_qualified"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "coder.edit",
        "version": "1.0.0",
        "execution_mode": "react",
        "lifecycle": "fresh",
        "result_schema": "nimfactory.agent-result/0.1",
        "required_capabilities": [
          {
            "id": "model.text",
            "version": "1",
            "required": true
          },
          {
            "id": "file.search",
            "version": "1",
            "required": true
          },
          {
            "id": "file.read",
            "version": "1",
            "required": true
          },
          {
            "id": "file.edit",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "memory.project.read",
            "version": "1",
            "required": false
          },
          {
            "id": "skill.select",
            "version": "1",
            "required": false
          },
          {
            "id": "evidence.report",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [
          "ceRead",
          "ceWrite"
        ],
        "limits": {
          "max_inferences": 8,
          "max_tool_calls": 16,
          "max_input_tokens": 8192,
          "max_output_tokens": 4096,
          "max_child_depth": 0,
          "max_children": 0,
          "max_messages": 0,
          "max_reflection_rounds": 0,
          "max_transitions": 0,
          "timeout_ms": 120000
        }
      },
      "state": "route_candidate",
      "route": "coder.edit",
      "blockers": [
        "contract_route_not_enforced",
        "physical_call_and_tool_limits_not_qualified",
        "output_and_context_limits_need_reconciliation"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "coder.create",
        "version": "1.0.0",
        "execution_mode": "react",
        "lifecycle": "fresh",
        "result_schema": "nimfactory.agent-result/0.1",
        "required_capabilities": [
          {
            "id": "model.text",
            "version": "1",
            "required": true
          },
          {
            "id": "file.search",
            "version": "1",
            "required": true
          },
          {
            "id": "file.read",
            "version": "1",
            "required": true
          },
          {
            "id": "file.edit",
            "version": "1",
            "required": true
          },
          {
            "id": "file.create",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "memory.project.read",
            "version": "1",
            "required": false
          },
          {
            "id": "skill.select",
            "version": "1",
            "required": false
          },
          {
            "id": "evidence.report",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [
          "ceRead",
          "ceWrite"
        ],
        "limits": {
          "max_inferences": 8,
          "max_tool_calls": 16,
          "max_input_tokens": 8192,
          "max_output_tokens": 4096,
          "max_child_depth": 0,
          "max_children": 0,
          "max_messages": 0,
          "max_reflection_rounds": 0,
          "max_transitions": 0,
          "timeout_ms": 120000
        }
      },
      "state": "route_candidate",
      "route": "coder.create",
      "blockers": [
        "contract_route_not_enforced",
        "physical_call_and_tool_limits_not_qualified",
        "output_and_context_limits_need_reconciliation",
        "creation_command_unavailable"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "coder.verify",
        "version": "1.0.0",
        "execution_mode": "react",
        "lifecycle": "fresh",
        "result_schema": "nimfactory.agent-result/0.1",
        "required_capabilities": [
          {
            "id": "model.text",
            "version": "1",
            "required": true
          },
          {
            "id": "file.search",
            "version": "1",
            "required": true
          },
          {
            "id": "file.read",
            "version": "1",
            "required": true
          },
          {
            "id": "file.edit",
            "version": "1",
            "required": true
          },
          {
            "id": "machine.command",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "memory.project.read",
            "version": "1",
            "required": false
          },
          {
            "id": "skill.select",
            "version": "1",
            "required": false
          },
          {
            "id": "evidence.report",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [
          "ceRead",
          "ceWrite",
          "ceExecute"
        ],
        "limits": {
          "max_inferences": 8,
          "max_tool_calls": 16,
          "max_input_tokens": 8192,
          "max_output_tokens": 4096,
          "max_child_depth": 0,
          "max_children": 0,
          "max_messages": 0,
          "max_reflection_rounds": 0,
          "max_transitions": 0,
          "timeout_ms": 120000
        }
      },
      "state": "route_candidate",
      "route": "coder.verify",
      "blockers": [
        "contract_route_not_enforced",
        "physical_call_and_tool_limits_not_qualified",
        "approved_command_scope_not_qualified"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "specialist.ro",
        "version": "1.0.0",
        "execution_mode": "react",
        "lifecycle": "fresh",
        "result_schema": "nimfactory.agent-result/0.1",
        "required_capabilities": [
          {
            "id": "model.text",
            "version": "1",
            "required": true
          },
          {
            "id": "file.read",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "file.search",
            "version": "1",
            "required": false
          },
          {
            "id": "memory.project.read",
            "version": "1",
            "required": false
          },
          {
            "id": "skill.select",
            "version": "1",
            "required": false
          },
          {
            "id": "evidence.report",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [
          "ceRead"
        ],
        "limits": {
          "max_inferences": 8,
          "max_tool_calls": 16,
          "max_input_tokens": 8192,
          "max_output_tokens": 4096,
          "max_child_depth": 0,
          "max_children": 0,
          "max_messages": 0,
          "max_reflection_rounds": 0,
          "max_transitions": 0,
          "timeout_ms": 120000
        }
      },
      "state": "route_candidate",
      "route": "specialist.ro",
      "blockers": [
        "contract_route_not_enforced",
        "search_only_legacy_request_needs_explicit_resolution",
        "limits_not_qualified"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "reviewer",
        "version": "1.0.0",
        "execution_mode": "react",
        "lifecycle": "fresh",
        "result_schema": "nimfactory.agent-result/0.1",
        "required_capabilities": [
          {
            "id": "model.text",
            "version": "1",
            "required": true
          },
          {
            "id": "file.read",
            "version": "1",
            "required": true
          },
          {
            "id": "reflection.critique",
            "version": "1",
            "required": true
          },
          {
            "id": "evidence.report",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "file.search",
            "version": "1",
            "required": false
          },
          {
            "id": "reflection.compare",
            "version": "1",
            "required": false
          },
          {
            "id": "git.inspect",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [
          "ceRead"
        ],
        "limits": {
          "max_inferences": 8,
          "max_tool_calls": 16,
          "max_input_tokens": 8192,
          "max_output_tokens": 4096,
          "max_child_depth": 0,
          "max_children": 0,
          "max_messages": 0,
          "max_reflection_rounds": 3,
          "max_transitions": 0,
          "timeout_ms": 120000
        }
      },
      "state": "planned",
      "route": "",
      "blockers": [
        "reflection_protocol_not_bound"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "repair",
        "version": "1.0.0",
        "execution_mode": "react",
        "lifecycle": "fresh",
        "result_schema": "nimfactory.agent-result/0.1",
        "required_capabilities": [
          {
            "id": "model.text",
            "version": "1",
            "required": true
          },
          {
            "id": "file.read",
            "version": "1",
            "required": true
          },
          {
            "id": "file.edit",
            "version": "1",
            "required": true
          },
          {
            "id": "reflection.repair",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "machine.command",
            "version": "1",
            "required": false
          },
          {
            "id": "reflection.compare",
            "version": "1",
            "required": false
          },
          {
            "id": "evidence.report",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [
          "ceRead",
          "ceWrite",
          "ceExecute"
        ],
        "limits": {
          "max_inferences": 8,
          "max_tool_calls": 16,
          "max_input_tokens": 8192,
          "max_output_tokens": 4096,
          "max_child_depth": 0,
          "max_children": 0,
          "max_messages": 0,
          "max_reflection_rounds": 3,
          "max_transitions": 0,
          "timeout_ms": 120000
        }
      },
      "state": "planned",
      "route": "",
      "blockers": [
        "reflection_protocol_not_bound",
        "recovery_effects_not_qualified"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "researcher",
        "version": "1.0.0",
        "execution_mode": "react",
        "lifecycle": "fresh",
        "result_schema": "nimfactory.agent-result/0.1",
        "required_capabilities": [
          {
            "id": "model.text",
            "version": "1",
            "required": true
          },
          {
            "id": "research.search",
            "version": "1",
            "required": true
          },
          {
            "id": "research.evidence",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "browser.read",
            "version": "1",
            "required": false
          },
          {
            "id": "network.fetch",
            "version": "1",
            "required": false
          },
          {
            "id": "document.read",
            "version": "1",
            "required": false
          },
          {
            "id": "memory.semantic.retrieve",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [
          "ceRead",
          "ceNetwork"
        ],
        "limits": {
          "max_inferences": 16,
          "max_tool_calls": 32,
          "max_input_tokens": 8192,
          "max_output_tokens": 4096,
          "max_child_depth": 0,
          "max_children": 0,
          "max_messages": 0,
          "max_reflection_rounds": 0,
          "max_transitions": 0,
          "timeout_ms": 120000
        }
      },
      "state": "planned",
      "route": "",
      "blockers": [
        "research_evidence_and_network_bindings_not_qualified"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "documentalist",
        "version": "1.0.0",
        "execution_mode": "react",
        "lifecycle": "fresh",
        "result_schema": "nimfactory.agent-result/0.1",
        "required_capabilities": [
          {
            "id": "model.text",
            "version": "1",
            "required": true
          },
          {
            "id": "document.read",
            "version": "1",
            "required": true
          },
          {
            "id": "document.extract",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "document.create",
            "version": "1",
            "required": false
          },
          {
            "id": "memory.candidate.propose",
            "version": "1",
            "required": false
          },
          {
            "id": "evidence.report",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [
          "ceRead",
          "ceWrite"
        ],
        "limits": {
          "max_inferences": 8,
          "max_tool_calls": 16,
          "max_input_tokens": 8192,
          "max_output_tokens": 4096,
          "max_child_depth": 0,
          "max_children": 0,
          "max_messages": 0,
          "max_reflection_rounds": 0,
          "max_transitions": 0,
          "timeout_ms": 120000
        }
      },
      "state": "planned",
      "route": "",
      "blockers": [
        "document_bindings_not_qualified"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "browser.qa",
        "version": "1.0.0",
        "execution_mode": "react",
        "lifecycle": "fresh",
        "result_schema": "nimfactory.agent-result/0.1",
        "required_capabilities": [
          {
            "id": "model.text",
            "version": "1",
            "required": true
          },
          {
            "id": "browser.read",
            "version": "1",
            "required": true
          },
          {
            "id": "browser.act",
            "version": "1",
            "required": true
          },
          {
            "id": "evidence.report",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "browser.download",
            "version": "1",
            "required": false
          },
          {
            "id": "model.vision",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [
          "ceRead",
          "ceNetwork",
          "ceDangerous",
          "ceWrite"
        ],
        "limits": {
          "max_inferences": 8,
          "max_tool_calls": 16,
          "max_input_tokens": 8192,
          "max_output_tokens": 4096,
          "max_child_depth": 0,
          "max_children": 0,
          "max_messages": 0,
          "max_reflection_rounds": 0,
          "max_transitions": 0,
          "timeout_ms": 120000
        }
      },
      "state": "planned",
      "route": "",
      "blockers": [
        "browser_session_and_effect_bindings_not_qualified"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "machine.qa",
        "version": "1.0.0",
        "execution_mode": "react",
        "lifecycle": "fresh",
        "result_schema": "nimfactory.agent-result/0.1",
        "required_capabilities": [
          {
            "id": "model.text",
            "version": "1",
            "required": true
          },
          {
            "id": "machine.desktop.observe",
            "version": "1",
            "required": true
          },
          {
            "id": "machine.desktop.act",
            "version": "1",
            "required": true
          },
          {
            "id": "evidence.report",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "machine.command",
            "version": "1",
            "required": false
          },
          {
            "id": "model.vision",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [
          "ceRead",
          "ceExecute",
          "ceDangerous"
        ],
        "limits": {
          "max_inferences": 8,
          "max_tool_calls": 16,
          "max_input_tokens": 8192,
          "max_output_tokens": 4096,
          "max_child_depth": 0,
          "max_children": 0,
          "max_messages": 0,
          "max_reflection_rounds": 0,
          "max_transitions": 0,
          "timeout_ms": 120000
        }
      },
      "state": "planned",
      "route": "",
      "blockers": [
        "isolated_machine_bindings_not_qualified"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "coordinator",
        "version": "1.0.0",
        "execution_mode": "react",
        "lifecycle": "fresh",
        "result_schema": "nimfactory.agent-result/0.1",
        "required_capabilities": [
          {
            "id": "model.structured",
            "version": "1",
            "required": true
          },
          {
            "id": "agent.delegate",
            "version": "1",
            "required": true
          },
          {
            "id": "agent.collect",
            "version": "1",
            "required": true
          },
          {
            "id": "agent.message",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "reflection.plan",
            "version": "1",
            "required": false
          },
          {
            "id": "human.request",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [],
        "limits": {
          "max_inferences": 8,
          "max_tool_calls": 16,
          "max_input_tokens": 8192,
          "max_output_tokens": 4096,
          "max_child_depth": 2,
          "max_children": 8,
          "max_messages": 32,
          "max_reflection_rounds": 3,
          "max_transitions": 0,
          "timeout_ms": 120000
        }
      },
      "state": "planned",
      "route": "",
      "blockers": [
        "delegation_and_message_protocol_not_bound",
        "global_descendant_budget_not_qualified"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "procedure",
        "version": "1.0.0",
        "execution_mode": "state_machine",
        "lifecycle": "checkpoint",
        "result_schema": "nimfactory.agent-result/0.1",
        "required_capabilities": [
          {
            "id": "model.structured",
            "version": "1",
            "required": true
          },
          {
            "id": "state.transition",
            "version": "1",
            "required": true
          },
          {
            "id": "state.checkpoint",
            "version": "1",
            "required": true
          },
          {
            "id": "state.resume",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "human.request",
            "version": "1",
            "required": false
          },
          {
            "id": "agent.delegate",
            "version": "1",
            "required": false
          },
          {
            "id": "agent.collect",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [],
        "limits": {
          "max_inferences": 8,
          "max_tool_calls": 16,
          "max_input_tokens": 8192,
          "max_output_tokens": 4096,
          "max_child_depth": 1,
          "max_children": 4,
          "max_messages": 16,
          "max_reflection_rounds": 0,
          "max_transitions": 32,
          "timeout_ms": 120000
        }
      },
      "state": "planned",
      "route": "",
      "blockers": [
        "state_transition_checkpoint_protocol_not_bound"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "longrun",
        "version": "1.0.0",
        "execution_mode": "react",
        "lifecycle": "durable_session",
        "result_schema": "nimfactory.agent-result/0.1",
        "required_capabilities": [
          {
            "id": "model.text",
            "version": "1",
            "required": true
          },
          {
            "id": "memory.session.checkpoint",
            "version": "1",
            "required": true
          },
          {
            "id": "memory.session.read",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "memory.project.read",
            "version": "1",
            "required": false
          },
          {
            "id": "skill.select",
            "version": "1",
            "required": false
          },
          {
            "id": "human.request",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [
          "ceRead"
        ],
        "limits": {
          "max_inferences": 8,
          "max_tool_calls": 16,
          "max_input_tokens": 8192,
          "max_output_tokens": 4096,
          "max_child_depth": 0,
          "max_children": 0,
          "max_messages": 0,
          "max_reflection_rounds": 0,
          "max_transitions": 0,
          "timeout_ms": 120000
        }
      },
      "state": "planned",
      "route": "",
      "blockers": [
        "durable_session_restore_not_qualified"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "coder.edit",
        "version": "1.1.0",
        "execution_mode": "react",
        "lifecycle": "fresh",
        "result_schema": "nimfactory.agent-result/0.1",
        "required_capabilities": [
          {
            "id": "model.text",
            "version": "1",
            "required": true
          },
          {
            "id": "file.search",
            "version": "1",
            "required": true
          },
          {
            "id": "file.read",
            "version": "1",
            "required": true
          },
          {
            "id": "file.edit",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "memory.project.read",
            "version": "1",
            "required": false
          },
          {
            "id": "skill.select",
            "version": "1",
            "required": false
          },
          {
            "id": "evidence.report",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [
          "ceRead",
          "ceWrite"
        ],
        "limits": {
          "max_inferences": 16,
          "max_tool_calls": 128,
          "max_input_tokens": 8192,
          "max_output_tokens": 32768,
          "max_child_depth": 0,
          "max_children": 0,
          "max_messages": 0,
          "max_reflection_rounds": 0,
          "max_transitions": 0,
          "timeout_ms": 120000
        }
      },
      "state": "route_candidate",
      "route": "coder.edit",
      "blockers": [
        "physical_call_and_tool_limits_not_qualified",
        "output_and_context_limits_need_reconciliation",
        "runtime_limits_and_binding_qualification_required"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "coder.create",
        "version": "1.1.0",
        "execution_mode": "react",
        "lifecycle": "fresh",
        "result_schema": "nimfactory.agent-result/0.1",
        "required_capabilities": [
          {
            "id": "model.text",
            "version": "1",
            "required": true
          },
          {
            "id": "file.search",
            "version": "1",
            "required": true
          },
          {
            "id": "file.read",
            "version": "1",
            "required": true
          },
          {
            "id": "file.edit",
            "version": "1",
            "required": true
          },
          {
            "id": "file.create",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "memory.project.read",
            "version": "1",
            "required": false
          },
          {
            "id": "skill.select",
            "version": "1",
            "required": false
          },
          {
            "id": "evidence.report",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [
          "ceRead",
          "ceWrite"
        ],
        "limits": {
          "max_inferences": 16,
          "max_tool_calls": 128,
          "max_input_tokens": 8192,
          "max_output_tokens": 32768,
          "max_child_depth": 0,
          "max_children": 0,
          "max_messages": 0,
          "max_reflection_rounds": 0,
          "max_transitions": 0,
          "timeout_ms": 120000
        }
      },
      "state": "route_candidate",
      "route": "coder.create",
      "blockers": [
        "physical_call_and_tool_limits_not_qualified",
        "output_and_context_limits_need_reconciliation",
        "creation_command_unavailable",
        "runtime_limits_and_binding_qualification_required"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "coder.verify",
        "version": "1.1.0",
        "execution_mode": "react",
        "lifecycle": "fresh",
        "result_schema": "nimfactory.agent-result/0.1",
        "required_capabilities": [
          {
            "id": "model.text",
            "version": "1",
            "required": true
          },
          {
            "id": "file.search",
            "version": "1",
            "required": true
          },
          {
            "id": "file.read",
            "version": "1",
            "required": true
          },
          {
            "id": "file.edit",
            "version": "1",
            "required": true
          },
          {
            "id": "machine.command",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "memory.project.read",
            "version": "1",
            "required": false
          },
          {
            "id": "skill.select",
            "version": "1",
            "required": false
          },
          {
            "id": "evidence.report",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [
          "ceRead",
          "ceWrite",
          "ceExecute"
        ],
        "limits": {
          "max_inferences": 16,
          "max_tool_calls": 128,
          "max_input_tokens": 8192,
          "max_output_tokens": 32768,
          "max_child_depth": 0,
          "max_children": 0,
          "max_messages": 0,
          "max_reflection_rounds": 0,
          "max_transitions": 0,
          "timeout_ms": 120000
        }
      },
      "state": "route_candidate",
      "route": "coder.verify",
      "blockers": [
        "physical_call_and_tool_limits_not_qualified",
        "approved_command_scope_not_qualified",
        "runtime_limits_and_binding_qualification_required"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "specialist.ro",
        "version": "1.1.0",
        "execution_mode": "react",
        "lifecycle": "fresh",
        "result_schema": "nimfactory.agent-result/0.1",
        "required_capabilities": [
          {
            "id": "model.text",
            "version": "1",
            "required": true
          },
          {
            "id": "file.search",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "file.read",
            "version": "1",
            "required": false
          },
          {
            "id": "memory.project.read",
            "version": "1",
            "required": false
          },
          {
            "id": "skill.select",
            "version": "1",
            "required": false
          },
          {
            "id": "evidence.report",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [
          "ceRead"
        ],
        "limits": {
          "max_inferences": 8,
          "max_tool_calls": 16,
          "max_input_tokens": 8192,
          "max_output_tokens": 4096,
          "max_child_depth": 0,
          "max_children": 0,
          "max_messages": 0,
          "max_reflection_rounds": 0,
          "max_transitions": 0,
          "timeout_ms": 120000
        }
      },
      "state": "route_candidate",
      "route": "specialist.ro",
      "blockers": [
        "limits_not_qualified",
        "search_only_runtime_qualification_required"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "direct",
        "version": "1.1.0",
        "execution_mode": "direct",
        "lifecycle": "fresh",
        "result_schema": "nimfactory.agent-result/0.1",
        "required_capabilities": [
          {
            "id": "model.text",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "memory.project.read",
            "version": "1",
            "required": false
          },
          {
            "id": "skill.select",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [
          "ceRead"
        ],
        "limits": {
          "max_inferences": 1,
          "max_tool_calls": 0,
          "max_input_tokens": 128000,
          "max_output_tokens": 32768,
          "max_child_depth": 0,
          "max_children": 0,
          "max_messages": 0,
          "max_reflection_rounds": 0,
          "max_transitions": 0,
          "timeout_ms": 120000
        }
      },
      "state": "route_candidate",
      "route": "direct",
      "blockers": [
        "provider_and_result_qualification_required",
        "input_token_estimate_not_provider_guarantee"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "planner",
        "version": "1.1.0",
        "execution_mode": "direct",
        "lifecycle": "fresh",
        "result_schema": "nimfactory.plan/target-v1",
        "required_capabilities": [
          {
            "id": "model.structured",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "memory.project.read",
            "version": "1",
            "required": false
          },
          {
            "id": "skill.select",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [
          "ceRead"
        ],
        "limits": {
          "max_inferences": 1,
          "max_tool_calls": 0,
          "max_input_tokens": 128000,
          "max_output_tokens": 32768,
          "max_child_depth": 0,
          "max_children": 0,
          "max_messages": 0,
          "max_reflection_rounds": 0,
          "max_transitions": 0,
          "timeout_ms": 120000
        }
      },
      "state": "route_candidate",
      "route": "planner",
      "blockers": [
        "provider_and_result_qualification_required",
        "input_token_estimate_not_provider_guarantee"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "reviser",
        "version": "1.1.0",
        "execution_mode": "direct",
        "lifecycle": "fresh",
        "result_schema": "nimfactory.plan/target-v1",
        "required_capabilities": [
          {
            "id": "model.structured",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "memory.project.read",
            "version": "1",
            "required": false
          },
          {
            "id": "skill.select",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [
          "ceRead"
        ],
        "limits": {
          "max_inferences": 1,
          "max_tool_calls": 0,
          "max_input_tokens": 128000,
          "max_output_tokens": 32768,
          "max_child_depth": 0,
          "max_children": 0,
          "max_messages": 0,
          "max_reflection_rounds": 0,
          "max_transitions": 0,
          "timeout_ms": 120000
        }
      },
      "state": "route_candidate",
      "route": "reviser",
      "blockers": [
        "provider_and_result_qualification_required",
        "input_token_estimate_not_provider_guarantee"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "direct",
        "version": "1.2.0",
        "execution_mode": "direct",
        "lifecycle": "fresh",
        "result_schema": "nimfactory.agent-result/0.1",
        "required_capabilities": [
          {
            "id": "model.text",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "memory.project.read",
            "version": "1",
            "required": false
          },
          {
            "id": "skill.select",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [
          "ceRead"
        ],
        "limits": {
          "max_inferences": 1,
          "max_tool_calls": 0,
          "max_input_tokens": 128000,
          "max_output_tokens": 32768,
          "max_child_depth": 0,
          "max_children": 0,
          "max_messages": 0,
          "max_reflection_rounds": 0,
          "max_transitions": 0,
          "timeout_ms": 300000
        }
      },
      "state": "route_candidate",
      "route": "direct",
      "blockers": [
        "provider_and_result_qualification_required",
        "input_token_estimate_not_provider_guarantee",
        "extended_loopback_timeout_requires_qualification"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "planner",
        "version": "1.2.0",
        "execution_mode": "direct",
        "lifecycle": "fresh",
        "result_schema": "nimfactory.plan/target-v1",
        "required_capabilities": [
          {
            "id": "model.structured",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "memory.project.read",
            "version": "1",
            "required": false
          },
          {
            "id": "skill.select",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [
          "ceRead"
        ],
        "limits": {
          "max_inferences": 1,
          "max_tool_calls": 0,
          "max_input_tokens": 128000,
          "max_output_tokens": 32768,
          "max_child_depth": 0,
          "max_children": 0,
          "max_messages": 0,
          "max_reflection_rounds": 0,
          "max_transitions": 0,
          "timeout_ms": 300000
        }
      },
      "state": "route_candidate",
      "route": "planner",
      "blockers": [
        "provider_and_result_qualification_required",
        "input_token_estimate_not_provider_guarantee",
        "extended_loopback_timeout_requires_qualification"
      ]
    },
    {
      "profile": {
        "schema": "nimfactory.agent-profile/1.0",
        "contract": "1.0",
        "id": "reviser",
        "version": "1.2.0",
        "execution_mode": "direct",
        "lifecycle": "fresh",
        "result_schema": "nimfactory.plan/target-v1",
        "required_capabilities": [
          {
            "id": "model.structured",
            "version": "1",
            "required": true
          }
        ],
        "optional_capabilities": [
          {
            "id": "memory.project.read",
            "version": "1",
            "required": false
          },
          {
            "id": "skill.select",
            "version": "1",
            "required": false
          }
        ],
        "allowed_effects": [
          "ceRead"
        ],
        "limits": {
          "max_inferences": 1,
          "max_tool_calls": 0,
          "max_input_tokens": 128000,
          "max_output_tokens": 32768,
          "max_child_depth": 0,
          "max_children": 0,
          "max_messages": 0,
          "max_reflection_rounds": 0,
          "max_transitions": 0,
          "timeout_ms": 300000
        }
      },
      "state": "route_candidate",
      "route": "reviser",
      "blockers": [
        "provider_and_result_qualification_required",
        "input_token_estimate_not_provider_guarantee",
        "extended_loopback_timeout_requires_qualification"
      ]
    }
  ]
}
"""
