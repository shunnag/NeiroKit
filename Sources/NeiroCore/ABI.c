// SPDX-License-Identifier: MIT
#include "NeiroCore.h"

// Keep the C target linkable on its own in SwiftPM. Its public record
// layouts are shared by the Swift implementation and existing binary hosts.
_Static_assert(sizeof(NeiroPresetAddress) == 4, "Preset address layout changed");
_Static_assert(sizeof(NeiroMappingRule) == 10, "Mapping rule layout changed");
_Static_assert(sizeof(NeiroSelection) == 12, "Selection layout changed");
_Static_assert(offsetof(NeiroErrorInfo, rule_index) == 8, "Diagnostic index layout changed");
_Static_assert(offsetof(NeiroErrorInfo, message) == 16, "Diagnostic string layout changed");
_Static_assert(sizeof(NeiroErrorInfo) == 272, "Diagnostic layout changed");
